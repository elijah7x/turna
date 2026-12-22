#!/usr/bin/env bash
# Official Turna Release signing, Apple notarization, stapling, DMG packaging, and optional install.
# Never writes release artifacts or logs inside the Git repo root, and never launches or quits Turna.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/release_notarize.sh [--release-version <ver>] [--install] [--no-dmg] [-h|--help]

Builds a clean Release archive of Turna (arm64, Developer ID Application, Hardened Runtime,
secure TSA timestamp, minimal release entitlements without get-task-allow), validates
CHANGELOG.md and version metadata, notarizes and staples Turna.app via Apple notarytool,
optionally packages a signed/notarized/stapled ULMO DMG named Turna-<releaseVersion>-<build>.dmg,
and writes final artifacts and notary receipts outside the Git repository.

Flags:
  --release-version <ver>  Override TURNA_RELEASE_VERSION (X.Y.Z, X.Y.Z-preview.N, or X.Y.Z-beta.N).
  --install                Back up existing /Applications/Turna.app and install the notarized+stapled
                           Turna.app without launching it.
  --no-dmg                 Skip DMG creation (still outputs notarized+stapled Turna-<ver>-<build>.zip).
  -h, --help               Show this help message.

Environment overrides:
  TURNA_RELEASE_VERSION    Release version override when --release-version is not passed.
                           Defaults to project.yml's MARKETING_VERSION.
  TEAM_ID                  Apple Developer Team ID (default: 5WF7HRPLRX)
  NOTARY_PROFILE           Keychain profile for xcrun notarytool (default: Notarize)
  TURNA_ARTIFACTS_ROOT     Outer artifact root outside repo (default: <repo>/../private-artifacts)
EOF
}

DO_INSTALL=0
NO_DMG=0
CLI_RELEASE_VERSION=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release-version)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: --release-version requires a non-empty value." >&2
        usage >&2
        exit 2
      fi
      CLI_RELEASE_VERSION="$2"
      shift 2
      ;;
    --release-version=*)
      CLI_RELEASE_VERSION="${1#--release-version=}"
      if [[ -z "$CLI_RELEASE_VERSION" ]]; then
        echo "ERROR: --release-version requires a non-empty value." >&2
        usage >&2
        exit 2
      fi
      shift
      ;;
    --install)
      DO_INSTALL=1
      shift
      ;;
    --no-dmg)
      NO_DMG=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"

TEAM_ID="${TEAM_ID:-5WF7HRPLRX}"
NOTARY_PROFILE="${NOTARY_PROFILE:-Notarize}"
ARTIFACTS_ROOT_RAW="${TURNA_ARTIFACTS_ROOT:-$REPO_ROOT/../private-artifacts}"
ARTIFACTS_ROOT="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$ARTIFACTS_ROOT_RAW")"
RELEASES_DIR="$ARTIFACTS_ROOT/releases"

case "$RELEASES_DIR/" in
  "$REPO_ROOT/"*)
    echo "ERROR: ARTIFACTS_ROOT must be outside the Git repository root ($REPO_ROOT); got: $ARTIFACTS_ROOT" >&2
    exit 1
    ;;
esac

WORK_DIR="$(mktemp -d /tmp/turna-release.XXXXXX)"
cleanup() {
  local rc=$?
  if [[ -n "${WORK_DIR:-}" && -d "$WORK_DIR" ]]; then
    rm -rf "$WORK_DIR"
  fi
  exit "$rc"
}
trap cleanup EXIT INT TERM

require_tool() {
  local tool="$1"
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "ERROR: Required tool not found in PATH: $tool" >&2
    exit 1
  fi
}

check_turna_not_running() {
  if pgrep -f "/Turna.app/Contents/MacOS/Turna$" >/dev/null 2>&1; then
    echo "ERROR: Turna is currently running. Quit Turna before installing (this script never force-quits)." >&2
    exit 1
  fi
}

resolve_developer_id_identity() {
  local team_id="$1"
  local identities_raw matches count identity

  identities_raw="$(security find-identity -v -p codesigning 2>&1)" || {
    echo "ERROR: security find-identity failed." >&2
    return 1
  }

  matches="$(printf '%s\n' "$identities_raw" \
    | grep -F '"Developer ID Application:' \
    | grep -F "($team_id)" \
    | awk '{print $2}' \
    | sort -u || true)"

  if [[ -z "$matches" ]]; then
    echo "ERROR: No valid Developer ID Application identity found for team $team_id." >&2
    return 1
  fi

  count="$(printf '%s\n' "$matches" | wc -l | tr -d ' ')"
  if [[ "$count" -ne 1 ]]; then
    echo "ERROR: Expected exactly 1 Developer ID Application identity for team $team_id, found $count." >&2
    return 1
  fi

  identity="$(printf '%s\n' "$matches" | head -n 1)"
  if [[ "${#identity}" -ne 40 ]] || [[ ! "$identity" =~ ^[0-9A-Fa-f]+$ ]]; then
    echo "ERROR: Resolved signing identity is not a valid 40-char SHA-1 hash." >&2
    return 1
  fi

  printf '%s\n' "$identity"
}

notarize_file() {
  local target_file="$1"
  local receipt_path="$2"
  local log_path="$3"
  local label="$4"
  local submit_err="$WORK_DIR/${label}-notary-stderr.txt"
  local submit_rc=0
  local submission_id=""
  local status=""

  echo "==> xcrun notarytool submit ($label)"
  set +e
  xcrun notarytool submit "$target_file" \
    --keychain-profile "$NOTARY_PROFILE" \
    --wait \
    --output-format json > "$receipt_path" 2> "$submit_err"
  submit_rc=$?
  set -e

  if [[ -s "$receipt_path" ]]; then
    submission_id="$(python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); print(d.get("id", ""))' "$receipt_path" 2>/dev/null || true)"
    status="$(python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); print(d.get("status", ""))' "$receipt_path" 2>/dev/null || true)"
  fi

  if [[ "$submit_rc" -ne 0 || "$status" != "Accepted" ]]; then
    echo "ERROR: Notarization failed for $label (exit=$submit_rc, status=${status:-<unknown>}, id=${submission_id:-<none>})." >&2
    if [[ -s "$submit_err" ]]; then
      cat "$submit_err" >&2
    fi
    if [[ -s "$receipt_path" ]]; then
      echo "Receipt saved at: $receipt_path" >&2
      cat "$receipt_path" >&2
    fi
    if [[ -n "$submission_id" ]]; then
      echo "==> fetching xcrun notarytool log for submission $submission_id" >&2
      xcrun notarytool log "$submission_id" \
        --keychain-profile "$NOTARY_PROFILE" > "$log_path" 2>&1 || true
      if [[ -s "$log_path" ]]; then
        echo "Notary log saved at: $log_path" >&2
        cat "$log_path" >&2
      fi
    fi
    exit 1
  fi

  echo "Notarization Accepted ($label, id=$submission_id); receipt: $receipt_path"
}

echo "==> preflight: verify required tools"
for tool in xcodegen xcodebuild codesign security xcrun ditto hdiutil spctl python3; do
  require_tool "$tool"
done
if [[ ! -x /usr/libexec/PlistBuddy ]]; then
  echo "ERROR: /usr/libexec/PlistBuddy not found." >&2
  exit 1
fi

if [[ "$DO_INSTALL" -eq 1 ]]; then
  check_turna_not_running
fi

echo "==> preflight: validate project.yml version metadata"
RESOLVED_OVERRIDE="${CLI_RELEASE_VERSION:-${TURNA_RELEASE_VERSION:-}}"
VERSION_META="$(python3 - "$REPO_ROOT/project.yml" "$RESOLVED_OVERRIDE" <<'PY'
import re
import sys
from pathlib import Path

project_path = Path(sys.argv[1])
if not project_path.is_file():
    sys.stderr.write(f"ERROR: project.yml not found: {project_path}\n")
    sys.exit(1)

project_text = project_path.read_text(encoding="utf-8")
override = sys.argv[2].strip()

SEMVER_CORE_RE = re.compile(
    r"\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\Z"
)
POSITIVE_INT_RE = re.compile(r"\A[1-9][0-9]*\Z")
EXPECTED_RELEASE_SETTING = "$(MARKETING_VERSION)"

def read_setting(key):
    matches = re.findall(
        r"^[ \t]+" + re.escape(key) + r':[ \t]*"?([^"\n#]+?)"?[ \t]*(?:#.*)?$',
        project_text,
        re.MULTILINE,
    )
    if len(matches) == 0:
        sys.stderr.write(f"ERROR: Could not find {key} in project.yml\n")
        sys.exit(1)
    if len(matches) > 1:
        sys.stderr.write(f"ERROR: Found multiple {key} entries in project.yml\n")
        sys.exit(1)
    return matches[0].strip()

marketing = read_setting("MARKETING_VERSION")
project_release = read_setting("TURNA_RELEASE_VERSION")
build = read_setting("CURRENT_PROJECT_VERSION")

if not SEMVER_CORE_RE.fullmatch(marketing):
    sys.stderr.write(
        f"ERROR: MARKETING_VERSION must be strict 3-part SemVer X.Y.Z without leading zeros: {marketing!r}\n"
    )
    sys.exit(1)

if not POSITIVE_INT_RE.fullmatch(build):
    sys.stderr.write(
        f"ERROR: CURRENT_PROJECT_VERSION must be a positive integer without leading zeros: {build!r}\n"
    )
    sys.exit(1)

if project_release != EXPECTED_RELEASE_SETTING:
    sys.stderr.write(
        f"ERROR: TURNA_RELEASE_VERSION in project.yml must remain '{EXPECTED_RELEASE_SETTING}' "
        f"(got '{project_release}'); pass --release-version or TURNA_RELEASE_VERSION at release time\n"
    )
    sys.exit(1)

release_version = override if override else marketing

if release_version == marketing:
    channel = "stable"
else:
    prerelease = re.fullmatch(
        r"\A" + re.escape(marketing) + r"-(preview|beta)\.([1-9][0-9]*)\Z",
        release_version,
    )
    if not prerelease:
        sys.stderr.write(
            f"ERROR: TURNA_RELEASE_VERSION ({release_version}) must be '{marketing}', "
            f"'{marketing}-preview.<N>', or '{marketing}-beta.<N>' (N >= 1, no leading zero)\n"
        )
        sys.exit(1)
    channel = prerelease.group(1)

print(f"{marketing}\t{release_version}\t{build}\t{channel}")
PY
)"
IFS=$'\t' read -r EXPECTED_VERSION EXPECTED_RELEASE_VERSION EXPECTED_BUILD CHANNEL <<< "$VERSION_META"

released_commit="$(git -C "$REPO_ROOT" rev-parse --verify --quiet "refs/tags/v$EXPECTED_RELEASE_VERSION^{commit}" || true)"
if [[ -n "$released_commit" && "$released_commit" != "$(git -C "$REPO_ROOT" rev-parse HEAD)" ]]; then
  echo "ERROR: v$EXPECTED_RELEASE_VERSION is already released from another commit; step the version with scripts/bump_version.py patch." >&2
  exit 1
fi

echo "==> preflight: verify CHANGELOG.md ($EXPECTED_RELEASE_VERSION)"
python3 "$REPO_ROOT/scripts/build_changelog.py" --check "$EXPECTED_RELEASE_VERSION"

echo "==> preflight: resolve Developer ID Application identity for team $TEAM_ID"
IDENTITY="$(resolve_developer_id_identity "$TEAM_ID")"
echo "Resolved Developer ID Application SHA-1: $IDENTITY"

echo "==> preflight: verify notarytool keychain profile ($NOTARY_PROFILE)"
if ! notary_preflight_out="$(xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" 2>&1)"; then
  echo "ERROR: xcrun notarytool history failed for keychain profile '$NOTARY_PROFILE':" >&2
  printf '%s\n' "$notary_preflight_out" >&2
  exit 1
fi

mkdir -p "$RELEASES_DIR"

ARCHIVE_PATH="$WORK_DIR/Turna.xcarchive"
EXPORT_DIR="$WORK_DIR/export"
EXPORT_OPTIONS="$WORK_DIR/ExportOptions.plist"

echo "==> xcodegen generate"
(cd "$REPO_ROOT" && xcodegen generate --quiet)

echo "==> xcodebuild archive (Release, arm64, $EXPECTED_RELEASE_VERSION, build $EXPECTED_BUILD, channel $CHANNEL)"
xcodebuild archive \
  -project "$REPO_ROOT/Turna.xcodeproj" \
  -scheme Turna \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$WORK_DIR/DerivedData" \
  -archivePath "$ARCHIVE_PATH" \
  ARCHS=arm64 \
  EXCLUDED_ARCHS=x86_64 \
  ONLY_ACTIVE_ARCH=NO \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$IDENTITY" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  OTHER_CODE_SIGN_FLAGS="--timestamp" \
  TURNA_RELEASE_VERSION="$EXPECTED_RELEASE_VERSION"

cat > "$EXPORT_OPTIONS" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>developer-id</string>
  <key>signingStyle</key>
  <string>manual</string>
  <key>teamID</key>
  <string>${TEAM_ID}</string>
  <key>signingCertificate</key>
  <string>Developer ID Application</string>
</dict>
</plist>
EOF

echo "==> xcodebuild -exportArchive"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$EXPORT_OPTIONS"

APP="$EXPORT_DIR/Turna.app"
if [[ ! -d "$APP" ]]; then
  echo "ERROR: Exported app not found at $APP" >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
RELEASE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :TurnaReleaseVersion' "$APP/Contents/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"

if [[ "$VERSION" != "$EXPECTED_VERSION" ]]; then
  echo "ERROR: Exported CFBundleShortVersionString ($VERSION) differs from expected ($EXPECTED_VERSION)." >&2
  exit 1
fi
if [[ "$RELEASE_VERSION" != "$EXPECTED_RELEASE_VERSION" ]]; then
  echo "ERROR: Exported TurnaReleaseVersion ($RELEASE_VERSION) differs from expected ($EXPECTED_RELEASE_VERSION)." >&2
  exit 1
fi
if [[ "$BUILD" != "$EXPECTED_BUILD" ]]; then
  echo "ERROR: Exported CFBundleVersion ($BUILD) differs from expected ($EXPECTED_BUILD)." >&2
  exit 1
fi

RELEASE_BASENAME="Turna-${RELEASE_VERSION}-${BUILD}"

echo "==> verify exported Turna.app signature & entitlements ($RELEASE_BASENAME)"
codesign --verify --deep --strict --verbose=2 "$APP"

cs_details="$(codesign -dv --verbose=4 "$APP" 2>&1)"
grep -q '^Authority=Developer ID Application:' <<< "$cs_details" || {
  echo "ERROR: Exported app is not signed with a Developer ID Application authority." >&2
  exit 1
}
grep -q "^TeamIdentifier=${TEAM_ID}$" <<< "$cs_details" || {
  echo "ERROR: Exported app TeamIdentifier does not match $TEAM_ID." >&2
  exit 1
}
grep -q 'flags=.*runtime' <<< "$cs_details" || {
  echo "ERROR: Exported app does not have Hardened Runtime enabled." >&2
  exit 1
}
grep -Eq '^Timestamp=.+' <<< "$cs_details" || {
  echo "ERROR: Exported app is missing a secure TSA timestamp." >&2
  exit 1
}
if grep -q '^Timestamp=none$' <<< "$cs_details"; then
  echo "ERROR: Exported app has Timestamp=none instead of a secure TSA timestamp." >&2
  exit 1
fi

cs_entitlements="$(codesign -d --entitlements - "$APP" 2>&1)"
if grep -q 'get-task-allow' <<< "$cs_entitlements"; then
  echo "ERROR: Exported app contains forbidden get-task-allow entitlement." >&2
  exit 1
fi

APP_ZIP="$WORK_DIR/${RELEASE_BASENAME}-submit.zip"
APP_RECEIPT="$RELEASES_DIR/${RELEASE_BASENAME}-app-notary.json"
APP_LOG="$RELEASES_DIR/${RELEASE_BASENAME}-app-notary-log.json"

echo "==> zip Turna.app for notarization"
ditto -c -k --keepParent "$APP" "$APP_ZIP"

notarize_file "$APP_ZIP" "$APP_RECEIPT" "$APP_LOG" "app"

echo "==> staple and validate Turna.app"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

echo "==> Gatekeeper assess Turna.app"
spctl --assess --type execute --verbose=4 --ignore-cache --no-cache "$APP"

FINAL_ZIP="$RELEASES_DIR/${RELEASE_BASENAME}.zip"
echo "==> package notarized+stapled ZIP -> $FINAL_ZIP"
rm -f "$FINAL_ZIP"
ditto -c -k --keepParent "$APP" "$FINAL_ZIP"

FINAL_DMG=""
DMG_RECEIPT=""
if [[ "$NO_DMG" -eq 0 ]]; then
  DMG_STAGE="$WORK_DIR/dmg-stage"
  DMG_RW="$WORK_DIR/${RELEASE_BASENAME}-rw.dmg"
  DMG_WORK="$WORK_DIR/${RELEASE_BASENAME}.dmg"
  FINAL_DMG="$RELEASES_DIR/${RELEASE_BASENAME}.dmg"
  DMG_RECEIPT="$RELEASES_DIR/${RELEASE_BASENAME}-dmg-notary.json"
  DMG_LOG="$RELEASES_DIR/${RELEASE_BASENAME}-dmg-notary-log.json"

  echo "==> stage ULMO DMG"
  mkdir -p "$DMG_STAGE"
  ditto "$APP" "$DMG_STAGE/Turna.app"
  ln -s /Applications "$DMG_STAGE/Applications"

  echo "==> create UDRW DMG"
  hdiutil create \
    -volname "Turna" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDRW \
    -fs HFS+ \
    "$DMG_RW"

  echo "==> convert DMG to compressed ULMO"
  hdiutil convert "$DMG_RW" \
    -format ULMO \
    -o "$DMG_WORK"

  echo "==> sign DMG"
  codesign --force --sign "$IDENTITY" --timestamp "$DMG_WORK"
  codesign --verify --verbose=2 "$DMG_WORK"

  notarize_file "$DMG_WORK" "$DMG_RECEIPT" "$DMG_LOG" "dmg"

  echo "==> staple and validate DMG"
  xcrun stapler staple "$DMG_WORK"
  xcrun stapler validate "$DMG_WORK"

  echo "==> Gatekeeper assess DMG"
  spctl --assess --type open --context context:primary-signature --verbose=4 --ignore-cache --no-cache "$DMG_WORK"

  echo "==> copy final DMG -> $FINAL_DMG"
  rm -f "$FINAL_DMG"
  cp -f "$DMG_WORK" "$FINAL_DMG"
fi

DEST_APP="/Applications/Turna.app"
if [[ "$DO_INSTALL" -eq 1 ]]; then
  check_turna_not_running

  if [[ -d "$DEST_APP" ]]; then
    BACKUP_DIR="$ARTIFACTS_ROOT/install-backups/$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$BACKUP_DIR"
    echo "==> backup existing $DEST_APP -> $BACKUP_DIR/Turna.app"
    ditto "$DEST_APP" "$BACKUP_DIR/Turna.app"
  fi

  echo "==> install notarized+stapled Turna.app -> $DEST_APP"
  rm -rf "${DEST_APP}.installing"
  ditto "$APP" "${DEST_APP}.installing"
  rm -rf "$DEST_APP"
  mv "${DEST_APP}.installing" "$DEST_APP"
  touch "$DEST_APP"

  echo "==> validate installed $DEST_APP"
  xcrun stapler validate "$DEST_APP"
  spctl --assess --type execute --verbose=4 --ignore-cache --no-cache "$DEST_APP"

  echo "==> refresh LaunchServices"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST_APP" || true
fi

echo ""
echo "==> Release notarization complete: Turna ${RELEASE_VERSION} (build ${BUILD}, channel ${CHANNEL})"
echo "    Notarized ZIP:      $FINAL_ZIP"
if [[ -n "$FINAL_DMG" ]]; then
  echo "    Notarized DMG:      $FINAL_DMG"
fi
echo "    App Notary Receipt: $APP_RECEIPT"
if [[ -n "$DMG_RECEIPT" ]]; then
  echo "    DMG Notary Receipt: $DMG_RECEIPT"
fi
if [[ "$DO_INSTALL" -eq 1 ]]; then
  echo "    Installed App:      $DEST_APP (not launched)"
fi
