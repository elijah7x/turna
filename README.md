# Turna

English | [简体中文](README.zh-CN.md)

Lightweight menu bar account switcher for multi-model providers — native macOS quota monitoring and manual/automatic switching for **Claude** (Claude Code), **Codex** (Codex CLI & `Codex.app`), and **Antigravity** (`agy` CLI), **100% local direct, zero proxy/gateway, zero traffic interception**.

> **System Requirements:** **macOS 15.0+ (Sequoia or later) · Apple Silicon (`arm64`) only.** macOS 14 and earlier and Intel Macs are not supported.

![Turna — Native macOS quota visibility and atomic account switching across Claude, Codex, and Antigravity](docs/assets/turna-hero.png)

## Overview

**Turna** comes from **turn** — taking turns on shift. When one account approaches its quota ceiling, Turna hands the shift to the next healthy account cleanly and deterministically by updating local CLI credentials in place.

- **100% local & direct**: Your coding tools continue talking directly to Anthropic, OpenAI, and Google endpoints. Turna never runs a local reverse proxy, never rewrites base URLs, and never intercepts model traffic.
- **Focused scope**: Real-time quota visibility, one-click manual switching, policy-driven auto-switching, and read-only account discovery. Turna intentionally omits API proxy/gateway routing, historical token or billing ledgers, and (in V1) Antigravity Classic IDE `state.vscdb` database mutation.

## Key Capabilities

- **`<16 ms` Prewarmed Pure-AppKit Menu Bar Inspector**: Built with `NSStatusItem`, a prewarmed borderless `NSPanel`, and hardware-composited `NSVisualEffectView` vibrancy — zero resident SwiftUI view hierarchy in the menu bar (`~25–35 MB` steady-state memory, `0.0%` idle CPU). The status bar readout follows the active provider across icon-only, 5-hour window, and weekly usage modes, while the SwiftUI main window loads on demand and tears down completely on close.
- **`<1 ms` Optimistic Switching & Atomic Transactions**: Clicking an account updates the UI immediately in memory while `SwitchActor` commits serially in the background using cross-process file locks, `0600` temporary files + `fsync` + POSIX `rename`, and `/usr/bin/security -i` Keychain transactions — rolling back automatically on write failure and **never killing active `claude`, `codex`, or `agy acp` sessions** (with non-disruptive notifications or optional graceful restart when `Codex.app` is running).
- **Gemini-First Antigravity Quota Tracking with Full 1P/3P Pool Visibility**: Pairs 5-hour and weekly headroom across providers and separates Antigravity quotas into **1P Gemini** and **3P Third-Party** pools alongside per-model remaining chips and reset countdowns. Compact readouts and auto-switch checks anchor to Gemini first so third-party pool exhaustion never causes false failovers.
- **Policy-Driven Auto-Switching & Anti-Ping-Pong Protection**: Independent per-provider state machines combine automatic 10-minute pre-expiry token refresh (plus a pre-switch freshness gate), dual-threshold hysteresis with consecutive breach confirmation, minimum headroom gain, post-switch cooldown, and a **No-Return Bar** that prevents `A → B → A` oscillation until quota genuinely resets or recovers.
- **500-Hour Steady-State Discipline, Redacted Diagnostics & Signed Updates**: Every subprocess runs inside an isolated process group with hard timeouts and `waitpid` reclamation; Codex probes run in disposable directories so `logs_2.sqlite` never bloats your disk. Local diagnostics are strictly bounded to `1 MB × 2` rotated files and automatically redact tokens, credentials, email addresses, and personal home paths. Built-in software updates (`AppUpdateKit`) deliver verified, fail-closed updates across `Stable`, `Preview`, and `Beta` channels under a single Bundle ID (`io.github.elijah7x.Turna`) with bilingual release notes.

## Getting Started

### 1. Discover Existing Local CLI Logins & Legacy Switchers

On first launch (or anytime via the import wizard in the main window), Turna performs **strictly read-only** discovery without modifying or deleting your existing tool files:

- **Local CLI logins**:
  - **Claude Code (`claude`)**: macOS Keychain (`Claude Code-credentials`), `~/.claude.json`, and optional `~/.claude/.credentials.json` (preserving machine-shared MCP and plugin fields on switch).
  - **Codex (`codex` CLI & `Codex.app`)**: `~/.codex/auth.json`.
  - **Antigravity (`agy` CLI)**: `~/.gemini/*` token and account files, per-account `storage.json` device profile fields, and Keychain (`gemini/antigravity`).
- **Legacy account switchers**:
  - **`claude-swap`**: `~/.claude-swap-backup/sequence.json` and `claude-swap` Keychain / backup slots.
  - **`Codex Account Switcher`**: `~/Library/Application Support/Codex Account Switcher/accounts.json` and per-account `auth.json` snapshots.
  - **`Antigravity Tools`**: `~/.antigravity_tools/accounts.json` and per-account JSON records (preserving OAuth channel bindings and device profiles while discarding proxy/gateway settings).

> **Single Active Switcher Rule:** Once you cut over to Turna, quit legacy switchers and disable their LaunchAgents or background polling/auto-switching hooks. Running multiple switchers against the same live credential files can trigger OAuth `refresh_token` rotation races; if Turna detects an external account switch, it adopts the live state safely instead of blindly overwriting it.

### 2. Note on Antigravity Sign-In

- **Out of the box (`agy` CLI sync)**: Signing in with `agy` in Terminal and syncing/importing that local login into Turna works immediately with **no extra OAuth configuration required**.
- **Optional direct browser OAuth**: Signing in to a new Google account directly from Turna's browser OAuth flow is optional and intended for users who configure or import their own Antigravity OAuth client configuration JSON in Turna's Antigravity settings.

## Build from Source

### Prerequisites

- **macOS 15.0+ (Sequoia or later)** on **Apple Silicon (`arm64`)**
- **Xcode** with the **Swift 6.0** toolchain
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`) — `project.yml` is the single source of truth; do not hand-edit `Turna.xcodeproj`

### Commands

```bash
# 1. Generate Turna.xcodeproj from project.yml
xcodegen generate

# 2. Run TurnaCore unit tests (zero external dependencies)
swift test --package-path Packages/TurnaCore

# 3. Offline Debug build check (no signing certificate required)
xcodebuild \
  -project Turna.xcodeproj \
  -scheme Turna \
  -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  CODE_SIGNING_ALLOWED=NO \
  build

# 4. Build Release and install locally to /Applications/Turna.app
#    (requires a local Developer ID Application certificate to keep Keychain ACLs stable)
./scripts/package_local.sh
```

## Documentation

- Engineering rules & boundaries: [AGENTS.md](AGENTS.md)
- 500-hour steady-state architecture: [docs/architecture.md](docs/architecture.md)
- Provider protocols, lock hierarchy & legacy importers: [docs/providers.md](docs/providers.md)
- Menu-bar & main-window visual/interaction contract: [docs/design-contract.md](docs/design-contract.md)
- Code signing, channels & packaging policy: [docs/packaging.md](docs/packaging.md)
- Milestones & acceptance gates (M1–M5): [docs/roadmap.md](docs/roadmap.md)
- Core domain package (`TurnaCore`): [Packages/TurnaCore/README.md](Packages/TurnaCore/README.md)
- Self-update foundation (`AppUpdateKit`): [Packages/AppUpdateKit/README.md](Packages/AppUpdateKit/README.md)
- Build, versioning & packaging scripts: [scripts/README.md](scripts/README.md)
- Bilingual release notes: [CHANGELOG.md](CHANGELOG.md)

## License

Released under the [MITNC-1.0 License](LICENSE) ([https://github.com/the-shop/mitnc](https://github.com/the-shop/mitnc)). Copyright © 2026 elijah7x.
