#!/bin/bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./scripts/build-dmg.sh [--skip-app-build] [--no-verify] [-h|--help]

Builds dist/Cove.dmg and dist/Cove.dmg.sha256 from Release arm64 dist/Cove.app,
validates code signing, entitlements, and Info.plist privacy guarantees, and
verifies the resulting DMG by mounting, extracting, and checking the signature.

Options:
  --skip-app-build  Skip running ./build-app.sh and package existing dist/Cove.app
  --no-verify       Skip mounting and verifying the built DMG
  -h, --help        Show this help message
EOF
}

SKIP_APP_BUILD=0
VERIFY_DMG=1

while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-app-build)
            SKIP_APP_BUILD=1
            shift
            ;;
        --no-verify)
            VERIFY_DMG=0
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
cd -- "$REPO_ROOT"

STAGE_DIR=""
TMP_FINAL_DMG=""
RW_MOUNT=""
VERIFY_MOUNT=""
VERIFY_EXTRACT=""

detach_mount() {
    local mountpoint="$1"
    if [[ -n "$mountpoint" && -d "$mountpoint" ]]; then
        local real_mp
        real_mp="$(cd -- "$mountpoint" 2>/dev/null && pwd -P || printf '%s' "$mountpoint")"
        if mount | grep -Fq " on $real_mp "; then
            hdiutil detach "$real_mp" -quiet 2>/dev/null \
                || hdiutil detach "$real_mp" -force -quiet 2>/dev/null \
                || true
        fi
    fi
}

cleanup() {
    detach_mount "$RW_MOUNT"
    detach_mount "$VERIFY_MOUNT"
    if [[ -n "$STAGE_DIR" && -d "$STAGE_DIR" ]]; then
        rm -rf -- "$STAGE_DIR"
    fi
    if [[ -n "$TMP_FINAL_DMG" && -e "$TMP_FINAL_DMG" ]]; then
        rm -f -- "$TMP_FINAL_DMG"
    fi
    if [[ -n "$VERIFY_EXTRACT" && -d "$VERIFY_EXTRACT" ]]; then
        rm -rf -- "$VERIFY_EXTRACT"
    fi
    if [[ -n "$RW_MOUNT" && -d "$RW_MOUNT" ]]; then
        rmdir -- "$RW_MOUNT" 2>/dev/null || true
    fi
    if [[ -n "$VERIFY_MOUNT" && -d "$VERIFY_MOUNT" ]]; then
        rmdir -- "$VERIFY_MOUNT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

# 1. Build Release arm64 dist/Cove.app (unless --skip-app-build)
if [[ "$SKIP_APP_BUILD" -eq 0 ]]; then
    echo "==> Building Release arm64 Cove.app..."
    ./build-app.sh
fi

APP_PATH="$REPO_ROOT/dist/Cove.app"
if [[ ! -d "$APP_PATH" ]]; then
    echo "Error: Expected app bundle at $APP_PATH (run without --skip-app-build first)." >&2
    exit 1
fi

# 2. Verify code signature
echo "==> Verifying code signature on dist/Cove.app..."
codesign --verify --strict "$APP_PATH"
if [[ -f "$APP_PATH/Contents/Resources/cove-clipd" ]]; then
    codesign --verify --strict "$APP_PATH/Contents/Resources/cove-clipd"
fi

# 3. Verify entitlements (must contain virtualization and no unexpected sandbox/TCC entitlements)
echo "==> Verifying entitlements on dist/Cove.app..."
codesign -d --entitlements - --xml "$APP_PATH" 2>/dev/null | python3 -c '
import plistlib, sys

raw = sys.stdin.buffer.read()
if not raw.strip():
    sys.exit("Error: No entitlements found on dist/Cove.app")

entitlements = plistlib.loads(raw)
if not isinstance(entitlements, dict):
    sys.exit("Error: Entitlements plist is not a dictionary")

if entitlements.get("com.apple.security.virtualization") is not True:
    sys.exit("Error: Missing required entitlement com.apple.security.virtualization=true")

unexpected = sorted(k for k in entitlements.keys() if k != "com.apple.security.virtualization")
if unexpected:
    sys.exit(f"Error: Unexpected entitlements found on dist/Cove.app: {unexpected}")

print("    Verified entitlements: com.apple.security.virtualization=true (0 unexpected)")
'

# 4. Verify Info.plist contains ZERO TCC usage description keys
echo "==> Verifying Info.plist contains no TCC usage description keys..."
python3 - "$APP_PATH/Contents/Info.plist" <<'PY'
import plistlib, sys

plist_path = sys.argv[1]
with open(plist_path, "rb") as f:
    info = plistlib.load(f)

forbidden_explicit = {
    "NSCameraUsageDescription",
    "NSMicrophoneUsageDescription",
    "NSScreenCaptureUsageDescription",
    "NSAppleEventsUsageDescription",
    "NSLocalNetworkUsageDescription",
    "NSContactsUsageDescription",
    "NSLocationUsageDescription",
}

found = sorted(
    k for k in info.keys()
    if k in forbidden_explicit or k.endswith("UsageDescription")
)
if found:
    sys.exit(f"Error: Forbidden TCC usage description keys in Info.plist: {found}")

print("    Verified Info.plist: 0 TCC usage description keys")
PY

# 5. Stage DMG contents (Cove.app + Applications symlink)
mkdir -p "$REPO_ROOT/dist"
STAGE_DIR="$(mktemp -d "$REPO_ROOT/dist/.dmg-stage.XXXXXXXX")"
DMG_SRC="$STAGE_DIR/root"
mkdir -p "$DMG_SRC"
ditto "$APP_PATH" "$DMG_SRC/Cove.app"
ln -s /Applications "$DMG_SRC/Applications"
if [[ -f "$REPO_ROOT/Resources/AppIcon.icns" ]]; then
    cp "$REPO_ROOT/Resources/AppIcon.icns" "$DMG_SRC/.VolumeIcon.icns"
    if command -v SetFile >/dev/null 2>&1; then
        SetFile -a C "$DMG_SRC" 2>/dev/null || true
    fi
fi

TMP_FINAL_DMG="$STAGE_DIR/Cove.final.dmg"
DMG_PATH="$REPO_ROOT/dist/Cove.dmg"
SHA_PATH="$REPO_ROOT/dist/Cove.dmg.sha256"

# 6. Build UDZO DMG (try Finder layout polish when interactive, always fall back cleanly to headless)
build_styled_dmg() {
    local rw_dmg="$STAGE_DIR/Cove.rw.dmg"
    RW_MOUNT="$(mktemp -d /tmp/cove-dmg-rw.XXXXXXXX)"
    RW_MOUNT="$(cd -- "$RW_MOUNT" && pwd -P)"

    hdiutil create -volname "Cove" -srcfolder "$DMG_SRC" -ov -format UDRW "$rw_dmg" >/dev/null
    hdiutil attach -readwrite -noverify -noautoopen -mountpoint "$RW_MOUNT" "$rw_dmg" >/dev/null
    if [[ -f "$RW_MOUNT/.VolumeIcon.icns" ]] && command -v SetFile >/dev/null 2>&1; then
        SetFile -a C "$RW_MOUNT" 2>/dev/null || true
    fi

    if ! python3 - "$RW_MOUNT" <<'PY'
import subprocess, sys

mountpoint = sys.argv[1]
script = f'''
tell application "Finder"
    set dmgFolder to (POSIX file "{mountpoint}") as alias
    open dmgFolder
    set dmgWindow to container window of dmgFolder
    set current view of dmgWindow to icon view
    set toolbar visible of dmgWindow to false
    set statusbar visible of dmgWindow to false
    set bounds of dmgWindow to {{200, 120, 740, 440}}
    set viewOptions to the icon view options of dmgWindow
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 96
    set position of item "Cove.app" of dmgFolder to {{145, 145}}
    set position of item "Applications" of dmgFolder to {{395, 145}}
    close dmgWindow
    open dmgFolder
    update dmgFolder without registering applications
    delay 1
    close dmgWindow
end tell
'''
try:
    proc = subprocess.run(
        ["osascript", "-e", script],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        timeout=10,
        check=False,
    )
    sys.exit(proc.returncode)
except subprocess.TimeoutExpired:
    sys.exit(124)
PY
    then
        detach_mount "$RW_MOUNT"
        rmdir -- "$RW_MOUNT" 2>/dev/null || true
        RW_MOUNT=""
        rm -f -- "$rw_dmg"
        return 1
    fi

    sync
    detach_mount "$RW_MOUNT"
    rmdir -- "$RW_MOUNT" 2>/dev/null || true
    RW_MOUNT=""

    hdiutil convert "$rw_dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$TMP_FINAL_DMG" >/dev/null
    rm -f -- "$rw_dmg"
    return 0
}

echo "==> Creating dist/Cove.dmg..."
STYLED=0
if [[ -z "${CI:-}" && "${COVE_DMG_HEADLESS:-0}" != "1" ]] \
    && { [[ -t 1 ]] || [[ "${COVE_DMG_STYLE:-0}" == "1" ]]; } \
    && pgrep -x Finder >/dev/null 2>&1; then
    if build_styled_dmg; then
        STYLED=1
        echo "    Applied Finder drag-to-Applications layout"
    else
        echo "    Finder layout unavailable; falling back to headless hdiutil"
    fi
fi

if [[ "$STYLED" -eq 0 ]]; then
    hdiutil create -volname "Cove" -srcfolder "$DMG_SRC" -ov -format UDZO -imagekey zlib-level=9 "$TMP_FINAL_DMG" >/dev/null
fi

mv -f -- "$TMP_FINAL_DMG" "$DMG_PATH"
TMP_FINAL_DMG=""

# 7. Generate SHA-256 checksum
echo "==> Generating dist/Cove.dmg.sha256..."
(cd "$REPO_ROOT/dist" && shasum -a 256 Cove.dmg > Cove.dmg.sha256)

# 8. Verify DMG end-to-end (mount read-only, check Applications symlink, copy via ditto, verify codesign)
if [[ "$VERIFY_DMG" -eq 1 ]]; then
    echo "==> Verifying dist/Cove.dmg..."
    (cd "$REPO_ROOT/dist" && shasum -a 256 -c Cove.dmg.sha256 >/dev/null)

    VERIFY_MOUNT="$(mktemp -d /tmp/cove-dmg-verify.XXXXXXXX)"
    VERIFY_MOUNT="$(cd -- "$VERIFY_MOUNT" && pwd -P)"
    VERIFY_EXTRACT="$(mktemp -d /tmp/cove-dmg-extract.XXXXXXXX)"

    hdiutil attach -nobrowse -readonly -mountpoint "$VERIFY_MOUNT" "$DMG_PATH" >/dev/null

    if [[ ! -L "$VERIFY_MOUNT/Applications" ]]; then
        echo "Error: Applications symlink missing in mounted DMG" >&2
        exit 1
    fi
    APPLICATIONS_TARGET="$(readlink "$VERIFY_MOUNT/Applications")"
    if [[ "$APPLICATIONS_TARGET" != "/Applications" ]]; then
        echo "Error: Applications symlink points to '$APPLICATIONS_TARGET' (expected '/Applications')" >&2
        exit 1
    fi
    if [[ ! -d "$VERIFY_MOUNT/Cove.app" ]]; then
        echo "Error: Cove.app missing in mounted DMG" >&2
        exit 1
    fi

    ditto "$VERIFY_MOUNT/Cove.app" "$VERIFY_EXTRACT/Cove.app"
    codesign --verify --strict "$VERIFY_EXTRACT/Cove.app"
    if [[ -f "$VERIFY_EXTRACT/Cove.app/Contents/Resources/cove-clipd" ]]; then
        codesign --verify --strict "$VERIFY_EXTRACT/Cove.app/Contents/Resources/cove-clipd"
    fi

    hdiutil detach "$VERIFY_MOUNT" -quiet
    rmdir -- "$VERIFY_MOUNT" 2>/dev/null || true
    VERIFY_MOUNT=""
    rm -rf -- "$VERIFY_EXTRACT"
    VERIFY_EXTRACT=""

    echo "    Verified mount, Applications -> /Applications symlink, extraction, and strict code signature"
fi

SIZE_BYTES="$(stat -f%z "$DMG_PATH")"
SIZE_MB="$(awk -v bytes="$SIZE_BYTES" 'BEGIN { printf "%.2f", bytes / 1000000 }')"
SHA256_VALUE="$(awk '{print $1}' "$SHA_PATH")"

echo ""
echo "Built:   $DMG_PATH ($SIZE_MB MB)"
echo "SHA-256: $SHA256_VALUE ($SHA_PATH)"
