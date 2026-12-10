# TurnaCore

Pure Swift 6 domain package for Turna with zero external dependencies.

## Module Overview (M1–M3)

- `Sources/TurnaCore/Models.swift`: Strictly `Sendable`, `Codable`, and `Equatable` domain types (`ProviderID`/`ProviderKind`, `AccountID`, `AccountProfile`, `QuotaWindow`, `ModelQuotaBucket`, `QuotaSnapshot`, `AutoSwitchPolicy`, `SwitchReason`, `SwitchOutcome`, `SubscriptionTier`, `AccountHealth`, `QuarantineInfo`, `AntigravityDeviceProfile`, `ResetCreditsInfo`, `ExtraUsageInfo`, `NoReturnRecord`, `FileFingerprint`).
- `Sources/TurnaCore/ProviderAdapter.swift`: `ProviderAdapter` and `LegacyAccountImporter` protocol contracts plus the pure value-type `AutoSwitchEvaluator` decision engine.
- `Sources/TurnaCore/Storage/`:
  - `AtomicFileStore.swift`: `AtomicFileStore` (same-directory `0600`/`0700` temp file → `fsync` → atomic `rename`) and `AtomicFileTransaction` (multi-file snapshot & reverse rollback).
  - `TurnaPaths.swift`: Canonical `~/Library/Application Support/Turna`, `~/Library/Caches/Turna/probe-codex`, and `~/Library/Logs/Turna` paths plus sandbox test paths.
  - `TurnaStateStore.swift`: `AccountsDocument` and `StateDocument` JSON persistence (`accounts.json`, `state.json`) with plaintext-secret write rejection.
- `Sources/TurnaCore/Locking/`:
  - `CrossProcessLock.swift`: `CrossProcessLockManager` (directory locks with `owner.json` PID liveness check + stale takeover, and POSIX `flock`), `HeldLock`/`HeldLockSet`, and `ProviderLockHierarchy` (deadlock-free Claude 3-lock order, Codex and Antigravity switch locks).
- `Sources/TurnaCore/Credentials/`:
  - `KeychainStore.swift`: Typed redacted credential models (`ClaudeOAuthCredentials`, `CodexAuthCredentials`, `AntigravityOAuthCredentials`, `AccountCredentials`), `KeychainStoring`, `SystemKeychainStore` (`io.github.elijah7x.Turna`), `InMemoryKeychainStore`, and `SharedKeychainBridge` (single `/usr/bin/security -i` stdin pipe using `-X "<HEX>"`, never passing secrets in argv).
- `Sources/TurnaCore/Subprocess/`:
  - `SubprocessRunner.swift`: `SubprocessRunning` / `SubprocessRunner` via `posix_spawn` with isolated process groups (`POSIX_SPAWN_SETPGROUP`), default 8s hard timeout (`SIGTERM` → 2s → `SIGKILL`), guaranteed `waitpid` reaping, pipe FD closure, output byte limits, and `terminateAllActive()`.
- `Sources/TurnaCore/Diagnostics/`:
  - `LogRedactor.swift`: Token, JWT, credential payload, email, and personal home-path redaction (`LogRedactor.redact(_:)`).
  - `TurnaLogger.swift`: `OSLog` bridge, bounded in-memory ring buffer, and `1MB × 2` hard-capped rotating file logger (`~/Library/Logs/Turna/turna.log`, `0600`/`0700`).
- `Sources/TurnaCore/Providers/`:
  - `ProviderContracts.swift`: `HTTPTransport` / `URLSessionHTTPTransport`, `ProviderAdapterError`, `ManagedProviderAdapter`, `ProviderSwitchResult`, `ExternalLiveStateObservation`, `RichLegacyAccountImporter`, `LegacyImportMerger`, and `FileFingerprintHelper`.
  - `ClaudeAdapter.swift`: Rate-budgeted `/api/oauth/usage` polling, 6h profile cache, race-safe OAuth refresh, and 3-lock ordered hot-switch preserving 5 machine-shared Keychain keys.
  - `CodexAdapter.swift`: `codex app-server` stdio JSON-RPC quota/login/reset-credit probe with `probe-codex/` cleanup, 6h subscription cache, atomic `~/.codex/auth.json` switch, and configurable `Codex.app` restart strategy.
  - `AntigravityAdapter.swift`: Google OAuth loopback/refresh bound strictly to `oauth_client_key`, Cloud Code 3-stage quota fallback, and coordinated 4-location credential + `storage.json` 5-field `device_profile` atomic switch without killing active `agy acp` sessions.
- `Sources/TurnaCore/Importers/`:
  - `ClaudeSwapImporter.swift`: Strictly read-only import from `~/.claude-swap-backup/` (`sequence.json`, `claude-swap` Keychain, `.creds-*.enc`) and live Claude Code state.
  - `CodexSwitcherImporter.swift`: Strictly read-only import from `Codex Account Switcher` and live `~/.codex/auth.json`.
  - `AntigravityToolsImporter.swift`: Strictly read-only import from `~/.antigravity_tools/` and live `agy` CLI state.
- `Sources/TurnaCore/AutoSwitch/`:
  - `AutoSwitchEngine.swift`: Unified auto-switch state machine (consecutive breach confirmation, hysteresis, cooldown, no-return bar, 10-minute pre-expiry freshen gate, deterministic quarantine, and external write split-brain detection).
  - `SwitchActor.swift`: `@MainActor` `<1ms` optimistic switching with generation coalescing, serialized background disk persistence, and automatic rollback notifications.
- `Sources/TurnaCore/Scheduler/`:
  - `SingleFlightCoordinator.swift`: Concurrent in-flight deduplication and single trailing-run coalescing actor.
  - `RefreshScheduler.swift`: Single coalesced timer (`SystemSchedulerClock` with `>= max(0.25s, delay * 20%)` leeway for 0.0% idle CPU), sleep/wake pause & debounce, `NWPathMonitor` offline suspension & reconnect single-flight merge, and exponential backoff.

## Test Suites

All suites live under `Tests/TurnaCoreTests/` and run fully offline using Swift Testing with synthetic fixtures and deterministic virtual clocks:

- `TurnaCoreTests.swift`: `QuotaWindow`, `QuotaSnapshot`, `SwitchOutcome`, and `AutoSwitchEvaluator` core tests.
- `CrossProcessLockTests.swift`: Directory lock / `flock` mutual exclusion, stale PID takeover, ordered acquisition, and reverse-order release (`ProviderLockHierarchy`).
- `AtomicFileStoreTests.swift`: `AtomicFileStore` `0600`/`0700` permissions, fault injection before `rename`, `AtomicFileTransaction` rollback, `TurnaStateStore` round-trip & plaintext-secret rejection, and model helpers.
- `KeychainStoreTests.swift`: `InMemoryKeychainStore` typed credentials and `SharedKeychainBridge` `/usr/bin/security -i` stdin/hex/ACL rollback invariants.
- `SubprocessRunnerTests.swift`: stdin/stdout/stderr piping, output truncation, hard timeout `SIGTERM` → `SIGKILL` escalation, cancellation, and zombie-free reaping.
- `DiagnosticsTests.swift`: `LogRedactor` secret/PII scrubbing and `TurnaLogger` ring-buffer bounds, `1MB × 2` rotation cap, and file permissions.
- `ClaudeAdapterTests.swift`: Claude usage/profile/refresh protocol, 3-lock hot-switch merge, and read-only `ClaudeSwapImporter` fixtures.
- `CodexAdapterTests.swift`: Codex JSON-RPC probe, `probe-codex/` cleanup, atomic `auth.json` switch, and read-only `CodexSwitcherImporter` fixtures.
- `AntigravityAdapterTests.swift`: Antigravity OAuth client-key isolation, 3-stage Cloud Code fallback, 4-location + `storage.json` switch, and read-only `AntigravityToolsImporter` fixtures.
- `AutoSwitchEngineTests.swift`: Deterministic virtual-clock tests for breach confirmation, hysteresis, cooldown, no-return bar, pre-freshen gate, quarantine, and split-brain handling.
- `SwitchActorTests.swift`: Optimistic `<1ms` switching, generation coalescing, serialized commit, and rollback under concurrency.
- `RefreshSchedulerTests.swift`: Single-timer coalescing, sleep/wake debounce, network reconnect single-flight deduplication, exponential backoff, and post-switch verification debounce.

## Constraints

- `swift-tools-version: 6.0`, `platforms: [.macOS(.v15)]`.
- Zero external package dependencies; no AppKit or SwiftUI coupling.
- All decision logic must remain pure, deterministic, and testable without live network or filesystem state.

## Running Tests

```zsh
swift test --package-path Packages/TurnaCore
```
