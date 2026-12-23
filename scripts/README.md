# Turna Build, Versioning & Packaging Scripts

Versioning, changelog validation, update feed generation, local packaging, and Apple notarization scripts for Turna. See [docs/packaging.md](../docs/packaging.md) and [Packages/AppUpdateKit/README.md](../Packages/AppUpdateKit/README.md) for full policy details.

---

## AppUpdateKit Thin Wrappers

All three Python scripts below delegate to `Packages/AppUpdateKit/CLI/update_kit.py` using the root `update-kit.json` configuration (Python 3.9+ stdlib only):

### `bump_version.py`

Read or bump `MARKETING_VERSION` (strict 3-part `X.Y.Z`) and `CURRENT_PROJECT_VERSION` (monotonic positive integer) in `project.yml`, verifying `TURNA_RELEASE_VERSION` remains `$(MARKETING_VERSION)` and checking Git release tag monotonicity.

```bash
python3 scripts/bump_version.py --show
python3 scripts/bump_version.py patch
python3 scripts/bump_version.py minor --dry-run
python3 scripts/bump_version.py 0.2.0 --build 10
python3 scripts/bump_version.py build
```

### `build_changelog.py`

Validate bilingual (`### English` + `### 简体中文` with `####` category headings) sections in `CHANGELOG.md` or extract promoted Markdown release notes for GitHub Releases and `updates.json`.

```bash
python3 scripts/build_changelog.py --check 0.1.0
python3 scripts/build_changelog.py --section 0.1.0
python3 scripts/build_changelog.py --section 0.2.0-preview.1
```

### `make_update_feed.py`

Generate a `schema_version: 1` (`flat-v1`) `updates.json` feed from a notarized **Stable** Turna DMG (`Preview` and `Beta` ship via GitHub Prereleases only).

```bash
python3 scripts/make_update_feed.py \
  --dmg ../private-artifacts/releases/Turna-0.1.0-2.dmg \
  --version 0.1.0 \
  --build 2 \
  --base-url https://elijah.ac.cn/turna/releases/v0.1.0-2 \
  --notes-file /tmp/turna-0.1.0-notes.md \
  --output ../private-artifacts/releases/updates.json
```

---

## `package_local.sh`

Fast local `Release` build signed with Developer ID Application and installed directly into `/Applications/Turna.app` (no Apple notarization or DMG).

### Usage

```zsh
./scripts/package_local.sh
./scripts/package_local.sh --release-version 0.1.0-preview.1
TURNA_RELEASE_VERSION=0.1.0-beta.1 ./scripts/package_local.sh
```

### What It Does

1. Aborts if `Turna` is currently running (never force-quits the app).
2. Validates `MARKETING_VERSION` (`X.Y.Z`), `CURRENT_PROJECT_VERSION` (positive integer), and `TURNA_RELEASE_VERSION` (`X.Y.Z`, `X.Y.Z-preview.N`, or `X.Y.Z-beta.N`).
3. Runs `python3 scripts/build_changelog.py --check` before building (checks `release_version` if present in `CHANGELOG.md`, otherwise falls back to `marketing_version`).
4. Runs `xcodegen generate --quiet` to refresh `Turna.xcodeproj` from `project.yml`.
5. Builds the `Turna` scheme (`Release`) into `build.noindex/release` with `TURNA_RELEASE_VERSION`, `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`, and `OTHER_CODE_SIGN_FLAGS="--timestamp"` (using `Turna/Resources/Turna.release.entitlements`).
6. Verifies `CFBundleShortVersionString`, `TurnaReleaseVersion`, and `CFBundleVersion` in the built `Info.plist` via `PlistBuddy`.
7. Runs `codesign --verify --strict --deep`, checks `codesign -dv --verbose=4` for a `Developer ID Application` authority, Hardened Runtime (`flags=.*runtime`), and a secure TSA timestamp (`Timestamp=`), and checks `codesign -d --entitlements -` to assert `get-task-allow` is absent.
8. If `/Applications/Turna.app` already exists, backs it up to `../private-artifacts/install-backups/<YYYYMMDD-HHMMSS>/Turna.app`.
9. Stages with `ditto` to `/Applications/Turna.app.installing`, replaces `/Applications/Turna.app` via `mv`, refreshes Launch Services with `lsregister -f`, and re-verifies the installed signature and version metadata.

### Deliberate Non-Goals

- Never launches Turna automatically after installation.
- Never builds a `.dmg` or submits for notarization.
- Never falls back to ad-hoc signing (`CODE_SIGN_STYLE: Manual`, Team `5WF7HRPLRX`).

---

## `release_notarize.sh`

Official Developer ID `Release` archive, Apple notarization, stapling, Gatekeeper verification, compressed ULMO DMG packaging, and optional local installation.

### Usage

```bash
# Build, notarize, staple Turna.app + ULMO DMG into ../private-artifacts/releases/
./scripts/release_notarize.sh

# Build and notarize a prerelease channel build
./scripts/release_notarize.sh --release-version 0.2.0-preview.1

# Same, plus back up and install notarized+stapled Turna.app to /Applications/Turna.app
./scripts/release_notarize.sh --install

# Skip DMG creation (still outputs notarized+stapled Turna-<releaseVersion>-<build>.zip)
./scripts/release_notarize.sh --no-dmg
```

### Environment Variables

- `TURNA_RELEASE_VERSION`: Release version override when `--release-version` is omitted (`X.Y.Z`, `X.Y.Z-preview.N`, or `X.Y.Z-beta.N`).
- `TEAM_ID`: Apple Developer Team ID (default: `5WF7HRPLRX`).
- `NOTARY_PROFILE`: `xcrun notarytool` keychain profile name (default: `Notarize`).
- `TURNA_ARTIFACTS_ROOT`: Outer artifact directory outside the Git repository (default: `<repo>/../private-artifacts`).

### What It Does

1. **Preflight**: Verifies required tools, validates `project.yml` version settings and `TURNA_RELEASE_VERSION`, runs `python3 scripts/build_changelog.py --check "$RELEASE_VERSION"`, resolves the single 40-char SHA-1 `Developer ID Application` identity for `TEAM_ID` via `security find-identity -v -p codesigning`, verifies `xcrun notarytool history --keychain-profile "$NOTARY_PROFILE"` succeeds, and verifies `TURNA_ARTIFACTS_ROOT` is outside the Git repo root.
2. **Archive & Export**: Uses a temporary `mktemp` work directory under `/tmp`, runs `xcodegen generate`, archives `Turna` (`Release`, `arm64`, `CODE_SIGN_STYLE=Manual`, `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`, `OTHER_CODE_SIGN_FLAGS="--timestamp"`, `TURNA_RELEASE_VERSION="$RELEASE_VERSION"`), and exports via `xcodebuild -exportArchive` (`method=developer-id`).
3. **Pre-Submission Verification**: Verifies `CFBundleShortVersionString`, `TurnaReleaseVersion`, and `CFBundleVersion` in the exported `Info.plist`, runs `codesign --verify --deep --strict --verbose=2`, asserts `Authority=Developer ID Application:`, `TeamIdentifier=$TEAM_ID`, `flags=.*runtime`, and `Timestamp=` via `codesign -dv --verbose=4`, and asserts `get-task-allow` is absent via `codesign -d --entitlements -`.
4. **App Notarization & Stapling**: Zips `Turna.app` with `ditto -c -k --keepParent`, submits via `xcrun notarytool submit --wait --output-format json` (saving the receipt JSON and fetching `xcrun notarytool log` loudly on failure), staples and validates with `xcrun stapler`, verifies Gatekeeper with `spctl --assess --type execute --verbose=4 --ignore-cache --no-cache`, and archives the notarized+stapled app to `$ARTIFACTS_ROOT/releases/Turna-<releaseVersion>-<build>.zip`.
5. **DMG Packaging (unless `--no-dmg`)**: Runs `package_dmg.sh`, which lays out `Turna.app` and an Applications alias in the styled installer window (assets in [`dmg/`](dmg/README.md)) and writes a compressed `ULMO` image, then signs with `--timestamp`, notarizes, staples, validates, verifies with `spctl --assess --type open --context context:primary-signature --verbose=4 --ignore-cache --no-cache`, and copies the final image to `$ARTIFACTS_ROOT/releases/Turna-<releaseVersion>-<build>.dmg` (AppUpdateKit standard asset naming without a `b` prefix) alongside its notary JSON receipt.
6. **Optional Install (`--install`)**: Aborts if Turna is running, backs up any existing `/Applications/Turna.app` to `$ARTIFACTS_ROOT/install-backups/<YYYYMMDD-HHMMSS>/Turna.app`, installs the notarized+stapled bundle with `ditto`, verifies with `xcrun stapler validate` and `spctl --assess`, and refreshes Launch Services via `lsregister -f`.

### Deliberate Non-Goals

- Never writes release artifacts, archives, or notarization logs inside the Git repository root.
- Never launches or force-quits Turna automatically.
