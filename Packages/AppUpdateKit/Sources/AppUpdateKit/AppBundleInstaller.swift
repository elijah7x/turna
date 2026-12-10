import Foundation
import Security
import Synchronization
import os

/// Extension of `AppBundleInstalling` for installers capable of spawning a detached
/// out-of-process live-handoff swapper before the host application terminates.
public protocol DetachedAppBundleInstalling: AppBundleInstalling {
    func launchDetached(_ request: AppBundleInstallRequest) throws
}

/// Clean-room out-of-process macOS application bundle installer implementing pre-flight validation,
/// code-signature and Info.plist verification, same-volume staging via `ditto`, atomic backup and
/// swap with mandatory rollback, quarantine stripping, completion markers, and relaunch modes.
public struct AppBundleInstaller: AppBundleInstalling, DetachedAppBundleInstalling, Sendable {
    /// Controls the code-signing requirement enforced during bundle verification.
    public enum SigningRequirementPolicy: Equatable, Sendable {
        /// Production policy pinning Apple generic trust anchor, designated bundle identifier,
        /// Developer ID Application intermediate/leaf OIDs, and leaf `subject.OU == teamIdentifier`.
        case developerID
        /// Designated-identifier-only requirement (`identifier "<bundleIdentifier>"`), intended
        /// for ad-hoc codesigned test bundles in temporary directories.
        case designatedIdentifierOnly
        /// Explicit `codesign` / `SecRequirement` requirement string.
        case custom(String)
    }

    /// Fault-injection hooks used to verify atomic rollback behavior in automated tests.
    public enum FaultInjection: String, Equatable, Sendable {
        /// Injects a failure during the final atomic rename into the destination bundle path,
        /// verifying mandatory rollback of the backed-up original bundle.
        case failSwapMove
    }

    public let signingPolicy: SigningRequirementPolicy
    public let faultInjection: FaultInjection?
    public let waitForParentTimeoutSeconds: Int
    public let executionTimeout: Duration

    public init(
        signingPolicy: SigningRequirementPolicy = .developerID,
        faultInjection: FaultInjection? = nil,
        waitForParentTimeoutSeconds: Int = 60,
        executionTimeout: Duration = .seconds(300)
    ) {
        self.signingPolicy = signingPolicy
        self.faultInjection = faultInjection
        self.waitForParentTimeoutSeconds = max(1, waitForParentTimeoutSeconds)
        self.executionTimeout = executionTimeout
    }

    // MARK: - AppBundleInstalling

    public func install(_ request: AppBundleInstallRequest) async throws -> AppBundleInstallResult {
        let destinationParent = request.destinationAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: destinationParent.path) else {
            throw UpdateError.destinationNotWritable(path: destinationParent.path)
        }

        let requirement = try Self.signingRequirementString(
            bundleIdentifier: request.bundleIdentifier,
            teamIdentifier: request.teamIdentifier,
            policy: signingPolicy
        )

        let arguments = buildSwapperArguments(request: request, signingRequirement: requirement)
        let output = try await SubprocessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: arguments,
            timeout: executionTimeout
        )

        if output.exitCode == 0 {
            return AppBundleInstallResult(
                installedAppURL: request.destinationAppURL,
                installedVersion: request.expectedVersion,
                relaunchMode: request.relaunchMode
            )
        }

        throw Self.mapSwapperError(
            exitCode: output.exitCode,
            stderr: output.stderr,
            request: request
        )
    }

    // MARK: - Detached Live-Handoff Mode

    public func launchDetached(_ request: AppBundleInstallRequest) throws {
        let destinationParent = request.destinationAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: destinationParent.path) else {
            throw UpdateError.destinationNotWritable(path: destinationParent.path)
        }

        try Self.verifyStagedBundleInfo(
            stagedAppURL: request.stagedAppURL,
            expectedBundleIdentifier: request.bundleIdentifier,
            expectedVersion: request.expectedVersion,
            releaseVersionInfoKey: request.releaseVersionInfoKey
        )

        try Self.verifyStagedBundleStaticCode(
            stagedAppURL: request.stagedAppURL,
            bundleIdentifier: request.bundleIdentifier,
            teamIdentifier: request.teamIdentifier,
            policy: signingPolicy
        )

        let requirement = try Self.signingRequirementString(
            bundleIdentifier: request.bundleIdentifier,
            teamIdentifier: request.teamIdentifier,
            policy: signingPolicy
        )

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = buildSwapperArguments(request: request, signingRequirement: requirement)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw UpdateError.ioFailure("Failed to launch installer process: \(error.localizedDescription)")
        }
    }

    // MARK: - Shared Validation Helpers (Spec Section 5)

    public static func signingRequirementString(
        bundleIdentifier: String,
        teamIdentifier: String,
        policy: SigningRequirementPolicy = .developerID
    ) throws -> String {
        switch policy {
        case .developerID:
            guard isSafeRequirementLiteral(bundleIdentifier),
                  isValidTeamIdentifier(teamIdentifier) else {
                throw UpdateError.invalidSigningRequirement
            }
            return """
            anchor apple generic and identifier "\(bundleIdentifier)" \
            and certificate 1[field.1.2.840.113635.100.6.2.6] \
            and certificate leaf[field.1.2.840.113635.100.6.1.13] \
            and certificate leaf[subject.OU] = "\(teamIdentifier)"
            """

        case .designatedIdentifierOnly:
            guard isSafeRequirementLiteral(bundleIdentifier) else {
                throw UpdateError.invalidSigningRequirement
            }
            return #"identifier "\#(bundleIdentifier)""#

        case .custom(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw UpdateError.invalidSigningRequirement
            }
            return trimmed
        }
    }

    public static func verifyStagedBundleStaticCode(
        stagedAppURL: URL,
        bundleIdentifier: String,
        teamIdentifier: String,
        policy: SigningRequirementPolicy = .developerID
    ) throws {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(stagedAppURL as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let staticCode else {
            throw UpdateError.unsignedBundle
        }

        let requirementText = try signingRequirementString(
            bundleIdentifier: bundleIdentifier,
            teamIdentifier: teamIdentifier,
            policy: policy
        )

        var requirement: SecRequirement?
        let reqStatus = SecRequirementCreateWithString(requirementText as CFString, [], &requirement)
        guard reqStatus == errSecSuccess, let requirement else {
            throw UpdateError.invalidSigningRequirement
        }

        let flags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures
                | kSecCSCheckNestedCode
                | kSecCSStrictValidate
        )
        let validityStatus = SecStaticCodeCheckValidityWithErrors(staticCode, flags, requirement, nil)
        guard validityStatus == errSecSuccess else {
            throw UpdateError.invalidCodeSignature(status: validityStatus)
        }
    }

    public static func verifyStagedBundleInfo(
        stagedAppURL: URL,
        expectedBundleIdentifier: String,
        expectedVersion: AppVersion,
        releaseVersionInfoKey: String?
    ) throws {
        let infoPlistURL = stagedAppURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist")

        let plistDict: [String: Any]
        do {
            let data = try Data(contentsOf: infoPlistURL)
            guard let parsed = try PropertyListSerialization.propertyList(
                from: data,
                format: nil
            ) as? [String: Any] else {
                throw UpdateError.bundleIdentifierMismatch(expected: expectedBundleIdentifier, actual: nil)
            }
            plistDict = parsed
        } catch let error as UpdateError {
            throw error
        } catch {
            throw UpdateError.bundleIdentifierMismatch(expected: expectedBundleIdentifier, actual: nil)
        }

        let actualBundleID = plistDict["CFBundleIdentifier"] as? String
        guard actualBundleID == expectedBundleIdentifier else {
            throw UpdateError.bundleIdentifierMismatch(
                expected: expectedBundleIdentifier,
                actual: actualBundleID
            )
        }

        let shortVersion = plistDict["CFBundleShortVersionString"] as? String
        let build = plistDict["CFBundleVersion"] as? String
        let releaseVersion = releaseVersionInfoKey.flatMap { plistDict[$0] as? String }
        let actualVersion = AppVersion.fromBundleInfo(
            shortVersion: shortVersion,
            releaseVersion: releaseVersion,
            build: build
        )
        guard actualVersion == expectedVersion else {
            throw UpdateError.bundleVersionMismatch(
                expected: expectedVersion,
                actual: actualVersion
            )
        }
    }

    static func isValidTeamIdentifier(_ teamID: String) -> Bool {
        !teamID.isEmpty && teamID.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }
    }

    private static func isSafeRequirementLiteral(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        return !value.contains("\"")
            && !value.contains("\\")
            && !value.contains("\n")
            && !value.contains("\r")
    }

    // MARK: - Swapper Invocation & Error Mapping

    private func buildSwapperArguments(
        request: AppBundleInstallRequest,
        signingRequirement: String
    ) -> [String] {
        [
            "-c",
            Self.swapperScript,
            "--staged", request.stagedAppURL.path,
            "--destination", request.destinationAppURL.path,
            "--bundle-id", request.bundleIdentifier,
            "--expected-short-version", request.expectedVersion.numericVersionString,
            "--expected-release-version", request.expectedVersion.releaseVersionString,
            "--expected-build", String(request.expectedVersion.build),
            "--release-version-key", request.releaseVersionInfoKey ?? "",
            "--signing-requirement", signingRequirement,
            "--relaunch-mode", request.relaunchMode.rawValue,
            "--wait-pid", String(request.waitForProcessID ?? 0),
            "--wait-timeout", String(waitForParentTimeoutSeconds),
            "--fault-inject", faultInjection?.rawValue ?? "",
        ]
    }

    private struct SwapperErrorPayload: Decodable {
        let code: String
        let detail: String?
        let actualBundleID: String?
        let actualShortVersion: String?
        let actualReleaseVersion: String?
        let actualBuild: String?
        let codesignStatus: Int32?
    }

    private static func mapSwapperError(
        exitCode: Int32,
        stderr: Data,
        request: AppBundleInstallRequest
    ) -> UpdateError {
        let stderrText = String(decoding: stderr, as: UTF8.self)
        let prefix = "APPUPDATEKIT_ERROR_JSON:"

        for line in stderrText.split(whereSeparator: \.isNewline).reversed() {
            if let range = line.range(of: prefix) {
                let jsonString = String(line[range.upperBound...])
                if let payload = try? JSONDecoder().decode(
                    SwapperErrorPayload.self,
                    from: Data(jsonString.utf8)
                ) {
                    let detail = payload.detail ?? ""
                    switch payload.code {
                    case "destination_not_writable":
                        let path = detail.isEmpty
                            ? request.destinationAppURL.deletingLastPathComponent().path
                            : detail
                        return .destinationNotWritable(path: path)

                    case "bundle_id_mismatch":
                        return .bundleIdentifierMismatch(
                            expected: request.bundleIdentifier,
                            actual: payload.actualBundleID
                        )

                    case "bundle_version_mismatch":
                        let actualVersion = AppVersion.fromBundleInfo(
                            shortVersion: payload.actualShortVersion,
                            releaseVersion: payload.actualReleaseVersion,
                            build: payload.actualBuild
                        )
                        return .bundleVersionMismatch(
                            expected: request.expectedVersion,
                            actual: actualVersion
                        )

                    case "invalid_code_signature":
                        return .invalidCodeSignature(status: payload.codesignStatus ?? exitCode)

                    case "staging_failed":
                        return .stagingFailed(detail)

                    case "backup_failed":
                        return .backupFailed(detail)

                    case "swap_failed":
                        return .swapFailed(detail)

                    case "rollback_failed":
                        return .rollbackFailed(detail)

                    case "wait_timeout":
                        return .relaunchTimedOut

                    default:
                        return .installHelperFailed(exitCode: exitCode)
                    }
                }
            }
        }

        return .installHelperFailed(exitCode: exitCode)
    }

    // MARK: - Clean-Room Python 3 Out-of-Process Swapper

    /// Clean-room out-of-process swapper executed via `/usr/bin/python3 -c <script> <argv...>`.
    /// All paths and parameters are received strictly through `argparse` `argv` (zero shell interpolation).
    private static let swapperScript = #"""
import argparse
import json
import os
import plistlib
import shutil
import signal
import subprocess
import sys
import time
import uuid


def is_ascii_digits(text):
    return bool(text) and all("0" <= ch <= "9" for ch in text)


def is_prerelease_ident(part):
    if not part:
        return False
    for ch in part:
        if not (("0" <= ch <= "9") or ("A" <= ch <= "Z") or ("a" <= ch <= "z") or ch == "-"):
            return False
    if is_ascii_digits(part) and len(part) > 1 and part[0] == "0":
        return False
    return True


def parse_app_version(version_str, build_str):
    if not isinstance(version_str, str) or not isinstance(build_str, str):
        return None
    trimmed = version_str.strip()
    if trimmed.startswith(("v", "V")):
        trimmed = trimmed[1:]
    if not trimmed:
        return None

    sections = trimmed.split("-", 1)
    numeric_parts = sections[0].split(".")
    marketing = []
    for part in numeric_parts:
        if not is_ascii_digits(part):
            return None
        if len(part) > 1 and part[0] == "0":
            return None
        marketing.append(int(part))

    prerelease = []
    if len(sections) == 2:
        for part in sections[1].split("."):
            if not is_prerelease_ident(part):
                return None
            prerelease.append(part)

    trimmed_build = build_str.strip()
    if not is_ascii_digits(trimmed_build):
        return None
    build = int(trimmed_build)

    normalized = list(marketing)
    while normalized and normalized[-1] == 0:
        normalized.pop()
    return (normalized, prerelease, build)


def version_from_bundle_info(short_ver, release_ver, build_ver):
    short_parsed = parse_app_version(short_ver, build_ver)
    if short_parsed is None or short_parsed[1]:
        return None
    trimmed_rel = release_ver.strip() if isinstance(release_ver, str) else ""
    if not trimmed_rel or trimmed_rel.startswith("$("):
        return short_parsed
    rel_parsed = parse_app_version(trimmed_rel, build_ver)
    if rel_parsed is None or rel_parsed[0] != short_parsed[0]:
        return None
    return rel_parsed


def pid_is_alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def remove_path(path):
    if not path or not os.path.lexists(path):
        return
    try:
        if os.path.isdir(path) and not os.path.islink(path):
            shutil.rmtree(path, ignore_errors=True)
        else:
            os.unlink(path)
    except OSError:
        pass


def write_complete_marker(staged_parent):
    if not staged_parent or not os.path.isdir(staged_parent):
        return
    marker = os.path.join(staged_parent, "install.complete")
    try:
        with open(marker, "wb"):
            pass
    except OSError:
        pass


def relaunch_bundle(mode, dest_path):
    if mode == "none" or not os.path.exists(dest_path):
        return
    cmd = ["/usr/bin/open", dest_path] if mode == "foreground" else ["/usr/bin/open", "-g", dest_path]
    try:
        subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        pass


def emit_error_and_exit(
    exit_code,
    code,
    detail="",
    *,
    staged_path,
    staged_parent,
    dest_path,
    relaunch_mode,
    cleanup_staged=False,
    relaunch_existing=False,
    write_marker=True,
    extra=None,
):
    if cleanup_staged:
        remove_path(staged_path)
    if relaunch_existing:
        relaunch_bundle(relaunch_mode, dest_path)
    if write_marker:
        write_complete_marker(staged_parent)
    payload = {"code": code, "detail": detail}
    if extra:
        payload.update(extra)
    sys.stderr.write("APPUPDATEKIT_ERROR_JSON:" + json.dumps(payload) + "\n")
    sys.stderr.flush()
    sys.exit(exit_code)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--staged", required=True)
    parser.add_argument("--destination", required=True)
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--expected-short-version", required=True)
    parser.add_argument("--expected-release-version", required=True)
    parser.add_argument("--expected-build", required=True)
    parser.add_argument("--release-version-key", default="")
    parser.add_argument("--signing-requirement", required=True)
    parser.add_argument("--relaunch-mode", choices=["none", "foreground", "background"], default="none")
    parser.add_argument("--wait-pid", type=int, default=0)
    parser.add_argument("--wait-timeout", type=int, default=60)
    parser.add_argument("--fault-inject", default="")
    args = parser.parse_args()

    staged_path = os.path.normpath(os.path.abspath(args.staged))
    dest_path = os.path.normpath(os.path.abspath(args.destination))
    staged_parent = os.path.dirname(staged_path)
    dest_parent = os.path.dirname(dest_path)
    dest_name = os.path.basename(dest_path)

    if args.wait_pid > 0:
        signal.signal(signal.SIGHUP, signal.SIG_IGN)
        try:
            os.setsid()
        except OSError:
            pass

        max_iterations = max(1, args.wait_timeout * 4)
        for _ in range(max_iterations):
            if not pid_is_alive(args.wait_pid):
                break
            time.sleep(0.25)
        else:
            emit_error_and_exit(
                10,
                "wait_timeout",
                f"Parent process {args.wait_pid} did not exit within {args.wait_timeout}s",
                staged_path=staged_path,
                staged_parent=staged_parent,
                dest_path=dest_path,
                relaunch_mode=args.relaunch_mode,
                cleanup_staged=True,
                relaunch_existing=False,
                write_marker=True,
            )

    if not os.path.isdir(dest_parent) or not os.access(dest_parent, os.W_OK | os.X_OK):
        emit_error_and_exit(
            11,
            "destination_not_writable",
            dest_parent,
            staged_path=staged_path,
            staged_parent=staged_parent,
            dest_path=dest_path,
            relaunch_mode=args.relaunch_mode,
            cleanup_staged=False,
            relaunch_existing=True,
            write_marker=True,
        )

    info_plist_path = os.path.join(staged_path, "Contents", "Info.plist")
    try:
        with open(info_plist_path, "rb") as fp:
            plist = plistlib.load(fp)
    except Exception as exc:
        emit_error_and_exit(
            12,
            "bundle_id_mismatch",
            str(exc),
            staged_path=staged_path,
            staged_parent=staged_parent,
            dest_path=dest_path,
            relaunch_mode=args.relaunch_mode,
            cleanup_staged=True,
            relaunch_existing=True,
            write_marker=True,
            extra={"actualBundleID": None},
        )

    actual_bundle_id = plist.get("CFBundleIdentifier") if isinstance(plist, dict) else None
    if not isinstance(actual_bundle_id, str) or actual_bundle_id != args.bundle_id:
        emit_error_and_exit(
            12,
            "bundle_id_mismatch",
            f"Expected {args.bundle_id}, got {actual_bundle_id}",
            staged_path=staged_path,
            staged_parent=staged_parent,
            dest_path=dest_path,
            relaunch_mode=args.relaunch_mode,
            cleanup_staged=True,
            relaunch_existing=True,
            write_marker=True,
            extra={"actualBundleID": actual_bundle_id if isinstance(actual_bundle_id, str) else None},
        )

    actual_short = plist.get("CFBundleShortVersionString")
    actual_build = plist.get("CFBundleVersion")
    actual_release = plist.get(args.release_version_key) if args.release_version_key else None
    actual_parsed = version_from_bundle_info(actual_short, actual_release, actual_build)
    expected_parsed = parse_app_version(args.expected_release_version, args.expected_build)
    if actual_parsed is None or expected_parsed is None or actual_parsed != expected_parsed:
        emit_error_and_exit(
            13,
            "bundle_version_mismatch",
            "Staged bundle version does not match expected version",
            staged_path=staged_path,
            staged_parent=staged_parent,
            dest_path=dest_path,
            relaunch_mode=args.relaunch_mode,
            cleanup_staged=True,
            relaunch_existing=True,
            write_marker=True,
            extra={
                "actualShortVersion": actual_short if isinstance(actual_short, str) else None,
                "actualReleaseVersion": actual_release if isinstance(actual_release, str) else None,
                "actualBuild": actual_build if isinstance(actual_build, str) else None,
            },
        )

    codesign_proc = subprocess.run(
        [
            "/usr/bin/codesign",
            "--verify",
            "--deep",
            "--strict",
            f"-R={args.signing_requirement}",
            staged_path,
        ],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
    )
    if codesign_proc.returncode != 0:
        emit_error_and_exit(
            14,
            "invalid_code_signature",
            codesign_proc.stderr.strip(),
            staged_path=staged_path,
            staged_parent=staged_parent,
            dest_path=dest_path,
            relaunch_mode=args.relaunch_mode,
            cleanup_staged=True,
            relaunch_existing=True,
            write_marker=True,
            extra={"codesignStatus": codesign_proc.returncode},
        )

    nonce = uuid.uuid4().hex
    temp_dir = os.path.join(dest_parent, f".appupdatekit-stage-{nonce}")
    backup_dir = os.path.join(dest_parent, f".appupdatekit-backup-{nonce}")

    try:
        os.mkdir(temp_dir, 0o700)
    except OSError as exc:
        emit_error_and_exit(
            20,
            "staging_failed",
            str(exc),
            staged_path=staged_path,
            staged_parent=staged_parent,
            dest_path=dest_path,
            relaunch_mode=args.relaunch_mode,
            cleanup_staged=True,
            relaunch_existing=True,
            write_marker=True,
        )

    temp_app = os.path.join(temp_dir, dest_name)
    ditto_proc = subprocess.run(
        ["/usr/bin/ditto", staged_path, temp_app],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
    )
    if ditto_proc.returncode != 0:
        remove_path(temp_dir)
        emit_error_and_exit(
            21,
            "staging_failed",
            ditto_proc.stderr.strip() or f"ditto exited with {ditto_proc.returncode}",
            staged_path=staged_path,
            staged_parent=staged_parent,
            dest_path=dest_path,
            relaunch_mode=args.relaunch_mode,
            cleanup_staged=True,
            relaunch_existing=True,
            write_marker=True,
        )

    try:
        os.mkdir(backup_dir, 0o700)
    except OSError as exc:
        remove_path(temp_dir)
        emit_error_and_exit(
            22,
            "backup_failed",
            str(exc),
            staged_path=staged_path,
            staged_parent=staged_parent,
            dest_path=dest_path,
            relaunch_mode=args.relaunch_mode,
            cleanup_staged=True,
            relaunch_existing=True,
            write_marker=True,
        )

    backup_app = os.path.join(backup_dir, dest_name)
    had_existing = os.path.lexists(dest_path)
    if had_existing:
        try:
            os.rename(dest_path, backup_app)
        except OSError as exc:
            remove_path(temp_dir)
            remove_path(backup_dir)
            emit_error_and_exit(
                23,
                "backup_failed",
                str(exc),
                staged_path=staged_path,
                staged_parent=staged_parent,
                dest_path=dest_path,
                relaunch_mode=args.relaunch_mode,
                cleanup_staged=True,
                relaunch_existing=True,
                write_marker=True,
            )

    try:
        if args.fault_inject == "failSwapMove":
            raise OSError("Injected mid-swap move failure")
        os.rename(temp_app, dest_path)
    except Exception as swap_exc:
        remove_path(dest_path)
        rollback_exc = None
        if had_existing and os.path.lexists(backup_app):
            try:
                os.rename(backup_app, dest_path)
            except Exception as rb_exc:
                rollback_exc = rb_exc

        if rollback_exc is None:
            remove_path(backup_dir)
        remove_path(temp_dir)

        if rollback_exc is not None:
            emit_error_and_exit(
                25,
                "rollback_failed",
                f"Swap failed ({swap_exc}); rollback failed ({rollback_exc})",
                staged_path=staged_path,
                staged_parent=staged_parent,
                dest_path=dest_path,
                relaunch_mode=args.relaunch_mode,
                cleanup_staged=True,
                relaunch_existing=False,
                write_marker=True,
            )

        emit_error_and_exit(
            24,
            "swap_failed",
            str(swap_exc),
            staged_path=staged_path,
            staged_parent=staged_parent,
            dest_path=dest_path,
            relaunch_mode=args.relaunch_mode,
            cleanup_staged=True,
            relaunch_existing=True,
            write_marker=True,
        )

    remove_path(backup_dir)
    remove_path(temp_dir)
    remove_path(staged_path)

    subprocess.run(
        ["/usr/bin/xattr", "-dr", "com.apple.quarantine", dest_path],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )

    write_complete_marker(staged_parent)
    relaunch_bundle(args.relaunch_mode, dest_path)
    sys.exit(0)


if __name__ == "__main__":
    main()
"""#
}

// MARK: - Supervised Subprocess Runner (Spec Section 4.10)

struct SubprocessOutput: Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

private struct SubprocessBox<Value>: @unchecked Sendable {
    let value: Value
}

enum SubprocessRunner {
    static func run(
        executableURL: URL,
        arguments: [String],
        timeout: Duration
    ) async throws -> SubprocessOutput {
        try Task.checkCancellation()

        let controller = SupervisedProcessController(
            executableURL: executableURL,
            arguments: arguments,
            timeout: timeout
        )

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                controller.start(continuation: continuation)
            }
        } onCancel: {
            controller.cancel()
        }
    }
}

private final class SupervisedProcessController: @unchecked Sendable {
    private struct State {
        var continuation: CheckedContinuation<SubprocessOutput, any Error>?
        var process: SubprocessBox<Process>?
        var timeoutTask: Task<Void, Never>?
        var finished = false
        var cancelled = false
    }

    private let executableURL: URL
    private let arguments: [String]
    private let timeout: Duration
    private let state = Mutex(State())
    private let stdoutBuffer = Mutex(Data())
    private let stderrBuffer = Mutex(Data())

    init(executableURL: URL, arguments: [String], timeout: Duration) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.timeout = timeout
    }

    func start(continuation: CheckedContinuation<SubprocessOutput, any Error>) {
        let shouldStart = state.withLock { current -> Bool in
            if current.cancelled || current.finished || Task.isCancelled {
                current.cancelled = true
                current.finished = true
                return false
            }
            current.continuation = continuation
            return true
        }

        guard shouldStart else {
            continuation.resume(throwing: CancellationError())
            return
        }

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                self?.stdoutBuffer.withLock { $0.append(chunk) }
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                self?.stderrBuffer.withLock { $0.append(chunk) }
            }
        }

        let stdoutPipeBox = SubprocessBox(value: stdoutPipe)
        let stderrPipeBox = SubprocessBox(value: stderrPipe)

        process.terminationHandler = { [weak self] terminated in
            guard let self else { return }
            stdoutPipeBox.value.fileHandleForReading.readabilityHandler = nil
            stderrPipeBox.value.fileHandleForReading.readabilityHandler = nil

            if let remainingOut = try? stdoutPipeBox.value.fileHandleForReading.readToEnd(), !remainingOut.isEmpty {
                self.stdoutBuffer.withLock { $0.append(remainingOut) }
            }
            if let remainingErr = try? stderrPipeBox.value.fileHandleForReading.readToEnd(), !remainingErr.isEmpty {
                self.stderrBuffer.withLock { $0.append(remainingErr) }
            }

            try? stdoutPipeBox.value.fileHandleForReading.close()
            try? stderrPipeBox.value.fileHandleForReading.close()

            let output = SubprocessOutput(
                exitCode: terminated.terminationStatus,
                stdout: self.stdoutBuffer.withLock { $0 },
                stderr: self.stderrBuffer.withLock { $0 }
            )
            self.finish(with: .success(output))
        }

        let processBox = SubprocessBox(value: process)
        let attached = state.withLock { current -> Bool in
            if current.cancelled || current.finished {
                return false
            }
            current.process = processBox
            return true
        }

        guard attached else {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
            return
        }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
            finish(with: .failure(UpdateError.ioFailure(error.localizedDescription)))
            return
        }

        let timeoutDuration = timeout
        let timeoutTask = Task.detached(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(for: timeoutDuration)
            } catch {
                return
            }
            self?.handleTimeout()
        }

        let keepTimeout = state.withLock { current -> Bool in
            if current.finished || current.cancelled {
                return false
            }
            current.timeoutTask = timeoutTask
            return true
        }
        if !keepTimeout {
            timeoutTask.cancel()
        }
    }

    func cancel() {
        let extracted: (
            continuation: CheckedContinuation<SubprocessOutput, any Error>?,
            process: SubprocessBox<Process>?,
            timeoutTask: Task<Void, Never>?
        ) = state.withLock { current in
            current.cancelled = true
            guard !current.finished else {
                return (nil, nil, nil)
            }
            current.finished = true
            let cont = current.continuation
            let proc = current.process
            let timer = current.timeoutTask
            current.continuation = nil
            current.process = nil
            current.timeoutTask = nil
            return (cont, proc, timer)
        }

        extracted.timeoutTask?.cancel()
        if let proc = extracted.process?.value, proc.isRunning {
            proc.terminate()
        }
        extracted.continuation?.resume(throwing: CancellationError())
    }

    private func handleTimeout() {
        let extracted: (
            continuation: CheckedContinuation<SubprocessOutput, any Error>?,
            process: SubprocessBox<Process>?
        ) = state.withLock { current in
            guard !current.finished else {
                return (nil, nil)
            }
            current.finished = true
            let cont = current.continuation
            let proc = current.process
            current.continuation = nil
            current.process = nil
            current.timeoutTask = nil
            return (cont, proc)
        }

        if let proc = extracted.process?.value, proc.isRunning {
            proc.terminate()
        }
        extracted.continuation?.resume(throwing: UpdateError.verificationTimedOut)
    }

    private func finish(with result: Result<SubprocessOutput, any Error>) {
        let extracted: (
            continuation: CheckedContinuation<SubprocessOutput, any Error>?,
            timeoutTask: Task<Void, Never>?
        ) = state.withLock { current in
            guard !current.finished else {
                return (nil, nil)
            }
            current.finished = true
            let cont = current.continuation
            let timer = current.timeoutTask
            current.continuation = nil
            current.process = nil
            current.timeoutTask = nil
            return (cont, timer)
        }

        extracted.timeoutTask?.cancel()
        switch result {
        case .success(let output):
            extracted.continuation?.resume(returning: output)
        case .failure(let error):
            extracted.continuation?.resume(throwing: error)
        }
    }
}
