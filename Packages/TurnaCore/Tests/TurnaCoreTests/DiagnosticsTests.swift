import Darwin
import Foundation
import Testing
import TurnaCore

@Suite("LogRedactor")
struct LogRedactorTests {
    @Test("Scrubs Anthropic, OpenAI/Codex, Google OAuth tokens, and JWT strings")
    func scrubsProviderTokensAndJWTs() {
        let syntheticAnthropic = "sk-ant-api03-" + "SYNTHETIC_ANTHROPIC_TOKEN_999001"
        let syntheticOpenAI = "sk-proj-" + "SYNTHETIC_OPENAI_KEY_1234567890"
        let syntheticSession = "sess-" + "SYNTHETIC_CODEX_SESSION_0042"
        let syntheticGoogleAccess = "ya29." + "SYNTHETIC_GOOGLE_ACCESS_TOKEN_7788"
        let syntheticGoogleRefresh = "1//0g" + "SYNTHETIC_GOOGLE_REFRESH_TOKEN_1122"
        let syntheticGoogleSecret = "GOCSPX-" + "SYNTHETIC_GOOGLE_CLIENT_SECRET_55"
        let syntheticJWT = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9." + "eyJzdWIiOiJzeW50aGV0aWMtdXNlciJ9." + "SYNTHETIC_SIG_ABCDEF1234"

        let raw = """
        claude=\(syntheticAnthropic)
        openai=\(syntheticOpenAI)
        session=\(syntheticSession)
        google_access=\(syntheticGoogleAccess)
        google_refresh=\(syntheticGoogleRefresh)
        google_secret=\(syntheticGoogleSecret)
        jwt=\(syntheticJWT)
        """

        let redacted = LogRedactor.redact(raw)

        for secret in [
            syntheticAnthropic,
            syntheticOpenAI,
            syntheticSession,
            syntheticGoogleAccess,
            syntheticGoogleRefresh,
            syntheticGoogleSecret,
            syntheticJWT,
        ] {
            #expect(!redacted.contains(secret))
        }
        #expect(redacted.contains("<redacted-token>"))
        #expect(redacted.contains("<redacted-jwt>"))
    }

    @Test("Scrubs Authorization headers, JSON/KV secrets, and security -X hex payloads")
    func scrubsHeadersJsonKeyValuesAndSecurityHex() {
        let raw = """
        Authorization: Bearer SYNTHETIC_HEADER_BEARER_001
        Fallback Bearer SYNTHETIC_RAW_BEARER_002
        Cookie: sid=SYNTHETIC_COOKIE_003; theme=dark
        {"access_token": "SYNTHETIC_AT_1", "accessToken": "SYNTHETIC_AT_2", "refresh_token": "SYNTHETIC_RT_1", "refreshToken": "SYNTHETIC_RT_2", "id_token": "SYNTHETIC_IT_1", "idToken": "SYNTHETIC_IT_2", "client_secret": "SYNTHETIC_CS_1", "clientSecret": "SYNTHETIC_CS_2", "api_key": "SYNTHETIC_AK_1", "apiKey": "SYNTHETIC_AK_2", "primaryApiKey": "SYNTHETIC_PAK_1", "cookie": "SYNTHETIC_CK_1", "password": "SYNTHETIC_PW_1"}
        query access_token=SYNTHETIC_KV_AT&refresh_token=SYNTHETIC_KV_RT&password=SYNTHETIC_KV_PW
        security add-generic-password -a acct -s svc -X "73796e7468657469635f736563726574"
        """

        let redacted = LogRedactor.redact(raw)

        for secret in [
            "SYNTHETIC_HEADER_BEARER_001",
            "SYNTHETIC_RAW_BEARER_002",
            "SYNTHETIC_COOKIE_003",
            "SYNTHETIC_AT_1",
            "SYNTHETIC_AT_2",
            "SYNTHETIC_RT_1",
            "SYNTHETIC_RT_2",
            "SYNTHETIC_IT_1",
            "SYNTHETIC_IT_2",
            "SYNTHETIC_CS_1",
            "SYNTHETIC_CS_2",
            "SYNTHETIC_AK_1",
            "SYNTHETIC_AK_2",
            "SYNTHETIC_PAK_1",
            "SYNTHETIC_CK_1",
            "SYNTHETIC_PW_1",
            "SYNTHETIC_KV_AT",
            "SYNTHETIC_KV_RT",
            "SYNTHETIC_KV_PW",
            "73796e7468657469635f736563726574",
        ] {
            #expect(!redacted.contains(secret))
        }
        #expect(redacted.contains("<redacted-hex>"))
        #expect(redacted.contains("<redacted>"))
    }

    @Test("Scrubs full email addresses and personal macOS home paths while preserving safe diagnostics")
    func scrubsEmailsAndHomePaths() {
        let raw = "Account alice.synthetic+dev@example.com loaded config from /Users/synthetic-dev/Library/Application Support/Turna/state.json (remaining 42%)"
        let redacted = LogRedactor.redact(raw)

        #expect(!redacted.contains("alice.synthetic+dev@example.com"))
        #expect(!redacted.contains("/Users/synthetic-dev"))
        #expect(redacted.contains("<redacted-email>"))
        #expect(redacted.contains("~/Library/Application Support/Turna/state.json"))
        #expect(redacted.contains("(remaining 42%)"))

        // Redaction must be idempotent.
        #expect(LogRedactor.redact(redacted) == redacted)
    }

    @Test("Scrubs /private/Users home paths, OAuth ?code= query params, and PKCE/session keys idempotently")
    func scrubsPrivateUsersOAuthCodeAndSessionKeys() {
        let raw = """
        Resolved /private/Users/synthetic-dev/Library/Logs/Turna/turna.log
        Callback http://127.0.0.1:4312/oauth/callback?code=SYNTHETIC_OAUTH_CODE_1&state=ok#done
        Redirect https://example.test/auth?state=keep&CODE=SYNTHETIC_OAUTH_CODE_2&scope=openid
        {"code_verifier": "SYNTHETIC_CV_1", "code-verifier": "SYNTHETIC_CV_2", "codeVerifier": "SYNTHETIC_CV_3", "session_key": "SYNTHETIC_SK_1", "session-key": "SYNTHETIC_SK_2", "sessionKey": "SYNTHETIC_SK_3"}
        """

        let redacted = LogRedactor.redact(raw)

        for secret in [
            "/private/Users/synthetic-dev",
            "synthetic-dev",
            "SYNTHETIC_OAUTH_CODE_1",
            "SYNTHETIC_OAUTH_CODE_2",
            "SYNTHETIC_CV_1",
            "SYNTHETIC_CV_2",
            "SYNTHETIC_CV_3",
            "SYNTHETIC_SK_1",
            "SYNTHETIC_SK_2",
            "SYNTHETIC_SK_3",
        ] {
            #expect(!redacted.contains(secret))
        }
        #expect(!redacted.contains("/private~"))
        #expect(redacted.contains("Resolved ~/Library/Logs/Turna/turna.log"))
        #expect(redacted.contains("?code=<redacted>&state=ok#done"))
        #expect(redacted.contains("&CODE=<redacted>&scope=openid"))
        #expect(LogRedactor.redact(redacted) == redacted)
    }
}

@Suite("TurnaLogger")
struct TurnaLoggerTests {
    @Test("Exposes expected subsystem, disk level, and 1MBx2 default constants")
    func exposesExpectedDefaults() {
        #expect(TurnaLogger.defaultSubsystem == "io.github.elijah7x.Turna")
        #expect(TurnaLogger.defaultMaxBytesPerFile == 1_048_576)
        #expect(TurnaLogger.defaultMaxEntries == 256)
        #expect(TurnaLogger.defaultMinimumDiskLevel == .info)
    }

    @Test("Orders LogLevel monotonically from debug to error")
    func ordersLogLevelComparable() {
        #expect(LogLevel.debug < .info)
        #expect(LogLevel.info < .notice)
        #expect(LogLevel.notice < .warning)
        #expect(LogLevel.warning < .error)
        #expect(!(LogLevel.error < .debug))
        let reversed: [LogLevel] = [.error, .warning, .notice, .info, .debug]
        #expect(reversed.sorted() == [.debug, .info, .notice, .warning, .error])
    }

    @Test("Redacts secrets in memory ring buffer, disk file, and exported diagnostic log")
    func redactsInMemoryAndOnDisk() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-logger-redact-\(UUID().uuidString)", isDirectory: true)
        let logURL = tempDir.appendingPathComponent("turna.log", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logger = TurnaLogger(logFileURL: logURL, maxBytesPerFile: 4096, maxEntries: 32)
        logger.info(
            category: "Auth",
            "Refreshing bob.synthetic@example.com at /Users/synthetic-bob/.codex/auth.json token=sk-ant-SYNTHETIC_SECRET_42"
        )

        let exported = await logger.exportDiagnosticLog()
        await logger.flushAndClose()

        let entries = await logger.recentEntries()
        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(entry.level == .info)
        #expect(entry.category == "Auth")
        #expect(!entry.message.contains("bob.synthetic@example.com"))
        #expect(!entry.message.contains("/Users/synthetic-bob"))
        #expect(!entry.message.contains("SYNTHETIC_SECRET_42"))
        #expect(entry.message.contains("<redacted-email>"))
        #expect(entry.message.contains("~/.codex/auth.json"))

        let diskText = try String(contentsOf: logURL, encoding: .utf8)
        for text in [exported, diskText] {
            #expect(!text.contains("bob.synthetic@example.com"))
            #expect(!text.contains("/Users/synthetic-bob"))
            #expect(!text.contains("SYNTHETIC_SECRET_42"))
            #expect(text.contains("<redacted-email>"))
            #expect(text.contains("~/.codex/auth.json"))
        }
    }

    @Test("Bounds in-memory ring buffer to maxEntries in chronological order")
    func boundsRingBuffer() async {
        let logger = TurnaLogger(logFileURL: nil, maxEntries: 10)
        for index in 0..<25 {
            logger.debug(category: "Ring", "entry-\(index)")
        }

        let entries = await logger.recentEntries()
        #expect(entries.count == 10)
        #expect(entries.map(\.message) == (15..<25).map { "entry-\($0)" })
    }

    @Test("Enforces strict maxBytesPerFile x 2 rotation cap and 0600/0700 permissions")
    func enforcesStrictRotationCapAndPermissions() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-logger-rotate-\(UUID().uuidString)", isDirectory: true)
        let logURL = tempDir.appendingPathComponent("turna.log", isDirectory: false)
        let backupURL = tempDir.appendingPathComponent("turna.log.1", isDirectory: false)
        let disallowedBackup2 = tempDir.appendingPathComponent("turna.log.2", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cap = 1024
        let logger = TurnaLogger(logFileURL: logURL, maxBytesPerFile: cap, maxEntries: 64)

        let payload = String(repeating: "x", count: 48)
        for index in 0..<80 {
            logger.notice(category: "Rotate", "seq=\(index) \(payload)")
        }

        let exported = await logger.exportDiagnosticLog()
        await logger.flushAndClose()

        #expect(FileManager.default.fileExists(atPath: logURL.path))
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
        #expect(!FileManager.default.fileExists(atPath: disallowedBackup2.path))

        let primarySize = try fileSize(at: logURL)
        let backupSize = try fileSize(at: backupURL)
        #expect(primarySize > 0)
        #expect(primarySize <= cap)
        #expect(backupSize > 0)
        #expect(backupSize <= cap)
        #expect(primarySize + backupSize <= cap * 2)

        #expect(try fileMode(at: tempDir) == 0o700)
        #expect(try fileMode(at: logURL) == 0o600)
        #expect(try fileMode(at: backupURL) == 0o600)

        #expect(exported.contains("seq=79"))
    }

    @Test("Truncates a single oversized entry cleanly to stay within maxBytesPerFile")
    func truncatesOversizedSingleEntry() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-logger-truncate-\(UUID().uuidString)", isDirectory: true)
        let logURL = tempDir.appendingPathComponent("turna.log", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cap = 256
        let logger = TurnaLogger(logFileURL: logURL, maxBytesPerFile: cap, maxEntries: 8)
        let hugeMessage = String(repeating: "日志测试A", count: 120)
        logger.warning(category: "Truncate", hugeMessage)

        await logger.flushAndClose()

        let primarySize = try fileSize(at: logURL)
        #expect(primarySize > 0)
        #expect(primarySize <= cap)

        let data = try Data(contentsOf: logURL)
        let decoded = String(data: data, encoding: .utf8)
        #expect(decoded != nil)
        #expect(decoded?.hasSuffix("\n") == true)
    }

    @Test("Filters disk writes by minimumDiskLevel while keeping all levels in ring buffer")
    func filtersDiskWritesByMinimumDiskLevel() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-logger-level-\(UUID().uuidString)", isDirectory: true)
        let defaultLogURL = tempDir.appendingPathComponent("default.log", isDirectory: false)
        let warningLogURL = tempDir.appendingPathComponent("warning.log", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let defaultLogger = TurnaLogger(logFileURL: defaultLogURL, maxBytesPerFile: 4096, maxEntries: 32)
        #expect(defaultLogger.minimumDiskLevel == .info)
        #expect(defaultLogger.logsDirectoryURL?.standardizedFileURL == tempDir.standardizedFileURL)
        #expect(TurnaLogger(logFileURL: nil).logsDirectoryURL == nil)

        defaultLogger.debug(category: "Filter", "debug-only-in-memory")
        #expect(await defaultLogger.currentDiskBytes() == 0)
        #expect(!FileManager.default.fileExists(atPath: defaultLogURL.path))

        defaultLogger.info(category: "Filter", "info-hits-disk")
        await defaultLogger.flushAndClose()

        let defaultEntries = await defaultLogger.recentEntries()
        #expect(defaultEntries.map(\.message) == ["debug-only-in-memory", "info-hits-disk"])

        let defaultDiskText = try String(contentsOf: defaultLogURL, encoding: .utf8)
        #expect(!defaultDiskText.contains("debug-only-in-memory"))
        #expect(defaultDiskText.contains("info-hits-disk"))

        let warningLogger = TurnaLogger(
            logFileURL: warningLogURL,
            maxBytesPerFile: 4096,
            maxEntries: 32,
            minimumDiskLevel: .warning
        )
        warningLogger.debug(category: "Filter", "lvl-debug")
        warningLogger.info(category: "Filter", "lvl-info")
        warningLogger.notice(category: "Filter", "lvl-notice")
        warningLogger.warning(category: "Filter", "lvl-warning")
        warningLogger.error(category: "Filter", "lvl-error")
        await warningLogger.flushAndClose()

        let warningEntries = await warningLogger.recentEntries()
        #expect(warningEntries.count == 5)

        let warningDiskText = try String(contentsOf: warningLogURL, encoding: .utf8)
        #expect(!warningDiskText.contains("lvl-debug"))
        #expect(!warningDiskText.contains("lvl-info"))
        #expect(!warningDiskText.contains("lvl-notice"))
        #expect(warningDiskText.contains("lvl-warning"))
        #expect(warningDiskText.contains("lvl-error"))
    }

    @Test("Reports currentDiskBytes across primary and backup files and clears logs cleanly")
    func tracksDiskBytesAndClearsLogs() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-logger-clear-\(UUID().uuidString)", isDirectory: true)
        let logURL = tempDir.appendingPathComponent("turna.log", isDirectory: false)
        let backupURL = tempDir.appendingPathComponent("turna.log.1", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logger = TurnaLogger(logFileURL: logURL, maxBytesPerFile: 512, maxEntries: 16)
        #expect(await logger.currentDiskBytes() == 0)

        let payload = String(repeating: "a", count: 40)
        for index in 0..<24 {
            logger.info(category: "Clear", "seq=\(index) \(payload)")
        }

        let totalBytes = await logger.currentDiskBytes()
        #expect(FileManager.default.fileExists(atPath: logURL.path))
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
        let expectedBytes = try fileSize(at: logURL) + fileSize(at: backupURL)
        #expect(totalBytes == expectedBytes)
        #expect(totalBytes > 0)

        await logger.clearLogs()
        #expect(await logger.recentEntries().isEmpty)
        #expect(await logger.currentDiskBytes() == 0)
        #expect(!FileManager.default.fileExists(atPath: logURL.path))
        #expect(!FileManager.default.fileExists(atPath: backupURL.path))

        // Clearing again when no files exist should be a no-op.
        await logger.clearLogs()
        #expect(await logger.currentDiskBytes() == 0)

        // Subsequent logging recreates the primary log cleanly.
        logger.info(category: "Clear", "post-clear-entry")
        let bytesAfterRelog = await logger.currentDiskBytes()
        #expect(bytesAfterRelog > 0)
        let entriesAfterRelog = await logger.recentEntries()
        #expect(entriesAfterRelog.map(\.message) == ["post-clear-entry"])
        await logger.flushAndClose()
    }

    private func fileSize(at url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let number = try #require(attrs[.size] as? NSNumber)
        return number.intValue
    }

    private func fileMode(at url: URL) throws -> Int {
        var st: stat = .init()
        let rc = stat(url.path, &st)
        #expect(rc == 0)
        return Int(st.st_mode & 0o777)
    }
}
