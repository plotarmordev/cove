#!/bin/bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./scripts/set-icon.sh <path/to/logo.png|logo.icns> [--rebuild]

Swaps Resources/AppIcon.icns from a square PNG/raster image or an existing .icns file.

Options:
  --rebuild   Rebuild dist/Cove.app and dist/Cove.dmg after updating the icon
  -h, --help  Show this help message
EOF
}

INPUT_ARG=""
REBUILD=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --rebuild)
            REBUILD=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "Error: Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
        *)
            if [[ -n "$INPUT_ARG" ]]; then
                echo "Error: Unexpected extra argument: $1" >&2
                usage >&2
                exit 2
            fi
            INPUT_ARG="$1"
            shift
            ;;
    esac
done

if [[ -z "$INPUT_ARG" ]]; then
    echo "Error: Missing input image path." >&2
    usage >&2
    exit 2
fi

if [[ ! -f "$INPUT_ARG" || ! -r "$INPUT_ARG" ]]; then
    echo "Error: Input file not found or not readable: $INPUT_ARG" >&2
    exit 1
fi

# Resolve input path before changing working directory to repo root
INPUT_PATH="$(python3 -c 'import os, sys; print(os.path.abspath(sys.argv[1]))' "$INPUT_ARG")"

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
cd -- "$REPO_ROOT"

mkdir -p "$REPO_ROOT/Resources"
TARGET_ICNS="$REPO_ROOT/Resources/AppIcon.icns"

TMP_DIR="$(mktemp -d /tmp/cove-set-icon.XXXXXXXX)"
STAGE_DIR="$(mktemp -d "$REPO_ROOT/Resources/.icon-stage.XXXXXXXX")"
TMP_ICNS="$STAGE_DIR/AppIcon.icns"

cleanup() {
    rm -rf -- "$TMP_DIR" "$STAGE_DIR"
}
trap cleanup EXIT

EXT="${INPUT_PATH##*.}"
EXT_LOWER="$(printf '%s' "$EXT" | tr '[:upper:]' '[:lower:]')"

if [[ "$EXT_LOWER" == "icns" ]]; then
    echo "==> Validating .icns input..."
    if ! iconutil -c iconset "$INPUT_PATH" -o "$TMP_DIR/verify.iconset" >/dev/null 2>&1; then
        echo "Error: Invalid .icns file (iconutil could not unpack it): $INPUT_PATH" >&2
        exit 1
    fi
    cp -- "$INPUT_PATH" "$TMP_ICNS"
else
    echo "==> Inspecting raster image with sips..."
    SIPS_OUT="$(sips -g pixelWidth -g pixelHeight "$INPUT_PATH" 2>/dev/null || true)"
    WIDTH="$(printf '%s\n' "$SIPS_OUT" | awk '/pixelWidth:/ {print $2}')"
    HEIGHT="$(printf '%s\n' "$SIPS_OUT" | awk '/pixelHeight:/ {print $2}')"

    if [[ ! "$WIDTH" =~ ^[0-9]+$ || ! "$HEIGHT" =~ ^[0-9]+$ || "$WIDTH" -le 0 || "$HEIGHT" -le 0 ]]; then
        echo "Error: Unsupported or invalid image file: $INPUT_PATH" >&2
        exit 1
    fi

    if [[ "$WIDTH" -ne "$HEIGHT" ]]; then
        echo "Error: Icon image must be square (got ${WIDTH}x${HEIGHT}). Provide a square image (1024x1024 recommended)." >&2
        exit 1
    fi

    if [[ "$WIDTH" -lt 512 ]]; then
        echo "Warning: Icon image is ${WIDTH}x${HEIGHT} (<512px). A 1024x1024 PNG is recommended for crisp Retina icons." >&2
    fi

    echo "==> Generating macOS .iconset from ${WIDTH}x${HEIGHT} image..."
    ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
    mkdir -p "$ICONSET_DIR"

    generate_icon() {
        local size="$1"
        local name="$2"
        sips -s format png -z "$size" "$size" "$INPUT_PATH" --out "$ICONSET_DIR/$name" >/dev/null
    }

    generate_icon 16   "icon_16x16.png"
    generate_icon 32   "icon_16x16@2x.png"
    generate_icon 32   "icon_32x32.png"
    generate_icon 64   "icon_32x32@2x.png"
    generate_icon 128  "icon_128x128.png"
    generate_icon 256  "icon_128x128@2x.png"
    generate_icon 256  "icon_256x256.png"
    generate_icon 512  "icon_256x256@2x.png"
    generate_icon 512  "icon_512x512.png"
    generate_icon 1024 "icon_512x512@2x.png"

    echo "==> Compiling Resources/AppIcon.icns with iconutil..."
    iconutil -c icns "$ICONSET_DIR" -o "$TMP_ICNS"
fi

# Verify output .icns with file and sips before replacing Resources/AppIcon.icns
echo "==> Verifying output .icns..."
FILE_DESC="$(file -b -- "$TMP_ICNS")"
if ! printf '%s' "$FILE_DESC" | grep -Eqi 'Mac OS X icon|Apple Icon Image'; then
    echo "Error: Output failed file(1) verification: $FILE_DESC" >&2
    exit 1
fi

SIPS_VERIFY="$(sips -g format -g pixelWidth -g pixelHeight "$TMP_ICNS" 2>/dev/null || true)"
OUT_FMT="$(printf '%s\n' "$SIPS_VERIFY" | awk '/format:/ {print $2}')"
if [[ "$OUT_FMT" != "icns" ]]; then
    echo "Error: Output failed sips verification (format: ${OUT_FMT:-unknown})" >&2
    exit 1
fi

chmod 644 "$TMP_ICNS"
mv -f -- "$TMP_ICNS" "$TARGET_ICNS"

SIZE_BYTES="$(stat -f%z "$TARGET_ICNS")"
SIZE_KB="$(awk -v bytes="$SIZE_BYTES" 'BEGIN { printf "%.1f", bytes / 1000 }')"
echo "Updated: $TARGET_ICNS ($SIZE_KB KB)"
echo "Info:    $FILE_DESC"

if [[ "$REBUILD" -eq 1 ]]; then
    echo "==> Rebuilding Cove.app and Cove.dmg..."
    ./build-app.sh
    ./scripts/build-dmg.sh --skip-app-build
fi
