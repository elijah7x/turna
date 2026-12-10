#!/usr/bin/env zsh
# Local package: builds Turna (Release) with the Developer ID identity, validates
# CHANGELOG.md and version metadata, verifies the signature, hardened runtime, TSA
# timestamp, and entitlements, backs up any existing /Applications/Turna.app to
# ../private-artifacts/install-backups/, and atomically installs to /Applications/Turna.app.
# Never launches or quits Turna, never creates a DMG, and never notarizes.
#
# Usage:
#   ./scripts/package_local.sh [--release-version <ver>]
#   TURNA_RELEASE_VERSION=0.1.0-preview.1 ./scripts/package_local.sh
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
Usage: ./scripts/package_local.sh [--release-version <ver>]

Options:
  --release-version <ver>  Override TURNA_RELEASE_VERSION (X.Y.Z, X.Y.Z-preview.N, or X.Y.Z-beta.N).
  -h, --help               Show this help message.

Environment:
  TURNA_RELEASE_VERSION    Release version override when --release-version is not passed.
                           Defaults to project.yml's TURNA_RELEASE_VERSION / MARKETING_VERSION.
EOF
  exit "${1:-2}"
}

cli_release_version=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --release-version)
      [[ $# -ge 2 && -n "$2" ]] || usage 2
      cli_release_version="$2"
      shift 2
      ;;
    --release-version=*)
      cli_release_version="${1#--release-version=}"
      [[ -n "$cli_release_version" ]] || usage 2
      shift
      ;;
    -h|--help)
      usage 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage 2
      ;;
  esac
done

cd "${0:A:h:h}"

app=Turna
dest="/Applications/$app.app"
derived=build.noindex/release
product="$derived/Build/Products/Release/$app.app"
backup_root="../private-artifacts/install-backups"

if pgrep -f "/$app.app/Contents/MacOS/$app\$" >/dev/null; then
  echo "Turna is running. Quit it before packaging." >&2
  exit 1
fi

resolved_override="${cli_release_version:-${TURNA_RELEASE_VERSION:-}}"
version_meta="$(python3 - project.yml "$resolved_override" <<'PY'
import re
import sys
from pathlib import Path

project_text = Path(sys.argv[1]).read_text(encoding="utf-8")
override = sys.argv[2].strip()

def read_setting(key):
    match = re.search(
        r"^[ \t]+" + re.escape(key) + r':[ \t]*"?([^"\n#]+?)"?[ \t]*(?:#.*)?$',
        project_text,
        re.MULTILINE,
    )
    return match.group(1).strip() if match else ""

marketing = read_setting("MARKETING_VERSION")
project_release = read_setting("TURNA_RELEASE_VERSION")
build = read_setting("CURRENT_PROJECT_VERSION")

if not re.fullmatch(r"\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\Z", marketing):
    sys.stderr.write(f"MARKETING_VERSION in project.yml must be strict 3-part SemVer X.Y.Z without leading zeros: {marketing!r}\n")
    sys.exit(1)

if not re.fullmatch(r"\A[1-9][0-9]*\Z", build):
    sys.stderr.write(f"CURRENT_PROJECT_VERSION in project.yml must be a positive integer without leading zeros: {build!r}\n")
    sys.exit(1)

if override:
    release_version = override
elif project_release and project_release != "$(MARKETING_VERSION)":
    release_version = project_release
else:
    release_version = marketing

if release_version == marketing:
    channel = "stable"
else:
    prerelease = re.fullmatch(
        r"\A" + re.escape(marketing) + r"-(preview|beta)\.([1-9][0-9]*)\Z",
        release_version,
    )
    if not prerelease:
        sys.stderr.write(
            f"TURNA_RELEASE_VERSION ({release_version}) must be '{marketing}', "
            f"'{marketing}-preview.<N>', or '{marketing}-beta.<N>' (N >= 1, no leading zero)\n"
        )
        sys.exit(1)
    channel = prerelease.group(1)

print(f"{marketing}\t{release_version}\t{build}\t{channel}")
PY
)"
IFS=$'\t' read -r marketing_version release_version build_number channel <<< "$version_meta"

changelog_target="$marketing_version"
if [[ "$release_version" != "$marketing_version" && -f CHANGELOG.md ]] && python3 - CHANGELOG.md "$release_version" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
target = sys.argv[2]
section_re = re.compile(r"^##\s+\[([^\]]+)\](?:\s*-\s*.*|\s*)$")
fence_re = re.compile(r"^(`{3,}|~{3,})")

in_fence = False
fence_char = ""
fence_len = 0
for line in text.splitlines():
    fm = fence_re.match(line.lstrip())
    if fm:
        marker = fm.group(1)
        if not in_fence:
            in_fence = True
            fence_char = marker[0]
            fence_len = len(marker)
        elif marker[0] == fence_char and len(marker) >= fence_len:
            in_fence = False
            fence_char = ""
            fence_len = 0
        continue
    if in_fence:
        continue
    match = section_re.match(line)
    if match and match.group(1).strip() == target:
        sys.exit(0)
sys.exit(1)
PY
then
  changelog_target="$release_version"
fi

echo "==> verify CHANGELOG.md ($changelog_target)"
python3 scripts/build_changelog.py --check "$changelog_target"

echo "==> xcodegen generate"
xcodegen generate --quiet

echo "==> xcodebuild (Turna Release: $release_version, build $build_number, channel $channel)"
xcodebuild \
  -project Turna.xcodeproj \
  -scheme Turna \
  -configuration Release \
  -derivedDataPath "$derived" \
  TURNA_RELEASE_VERSION="$release_version" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  OTHER_CODE_SIGN_FLAGS="--timestamp" \
  -quiet \
  build

echo "==> verify Info.plist version metadata"
product_plist="$product/Contents/Info.plist"
product_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$product_plist")"
product_release_version="$(/usr/libexec/PlistBuddy -c 'Print :TurnaReleaseVersion' "$product_plist")"
product_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$product_plist")"

if [[ "$product_version" != "$marketing_version" ]]; then
  echo "$product_plist CFBundleShortVersionString ($product_version) differs from expected ($marketing_version)." >&2
  exit 1
fi
if [[ "$product_release_version" != "$release_version" ]]; then
  echo "$product_plist TurnaReleaseVersion ($product_release_version) differs from expected ($release_version)." >&2
  exit 1
fi
if [[ "$product_build" != "$build_number" ]]; then
  echo "$product_plist CFBundleVersion ($product_build) differs from expected ($build_number)." >&2
  exit 1
fi

echo "==> verify signature"
codesign --verify --strict --deep "$product"
details=$(codesign -dv --verbose=4 "$product" 2>&1)
print -r -- "$details" | grep -q '^Authority=Developer ID Application:' || {
  echo "Not signed with a Developer ID Application identity." >&2
  exit 1
}
print -r -- "$details" | grep -q 'flags=.*runtime' || {
  echo "Hardened runtime is not enabled." >&2
  exit 1
}
print -r -- "$details" | grep -Eq '^Timestamp=.+' || {
  echo "Secure TSA timestamp is missing." >&2
  exit 1
}
if print -r -- "$details" | grep -q '^Timestamp=none$'; then
  echo "Secure TSA timestamp is missing (Timestamp=none)." >&2
  exit 1
fi
entitlements=$(codesign -d --entitlements - "$product" 2>&1)
if print -r -- "$entitlements" | grep -q 'get-task-allow'; then
  echo "Release bundle must not contain com.apple.security.get-task-allow." >&2
  exit 1
fi

if [[ -d "$dest" ]]; then
  timestamp=$(date +"%Y%m%d-%H%M%S")
  backup_dir="$backup_root/$timestamp"
  mkdir -p "$backup_dir"
  echo "==> backup existing $dest -> $backup_dir/$app.app"
  ditto "$dest" "$backup_dir/$app.app"
fi

echo "==> install $dest"
rm -rf "$dest.installing"
ditto "$product" "$dest.installing"
rm -rf "$dest"
mv "$dest.installing" "$dest"
touch "$dest"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest" || true
codesign --verify --strict --deep "$dest"

installed_plist="$dest/Contents/Info.plist"
installed_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$installed_plist")"
installed_release_version="$(/usr/libexec/PlistBuddy -c 'Print :TurnaReleaseVersion' "$installed_plist")"
installed_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$installed_plist")"
if [[ "$installed_version" != "$marketing_version" ]]; then
  echo "$installed_plist CFBundleShortVersionString ($installed_version) differs from expected ($marketing_version)." >&2
  exit 1
fi
if [[ "$installed_release_version" != "$release_version" ]]; then
  echo "$installed_plist TurnaReleaseVersion ($installed_release_version) differs from expected ($release_version)." >&2
  exit 1
fi
if [[ "$installed_build" != "$build_number" ]]; then
  echo "$installed_plist CFBundleVersion ($installed_build) differs from expected ($build_number)." >&2
  exit 1
fi

echo "Installed $dest ($installed_release_version, build $installed_build, channel $channel); not launched."
