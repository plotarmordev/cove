#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"

swift build -c release --arch arm64
binary_dir=$(swift build -c release --arch arm64 --show-bin-path)
mkdir -p dist
stage=$(mktemp -d "$PWD/dist/.build.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
app="$stage/Cove.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$binary_dir/Cove" "$app/Contents/MacOS/Cove"
xcrun strip -S -x "$app/Contents/MacOS/Cove"
install -m 755 "$binary_dir/cove-clipd" "$app/Contents/Resources/cove-clipd"
xcrun strip -S -x "$app/Contents/Resources/cove-clipd"
codesign --force --sign - "$app/Contents/Resources/cove-clipd"
codesign --verify --strict "$app/Contents/Resources/cove-clipd"
install -m 755 install-cove-clipd "$app/Contents/Resources/install-cove-clipd"
install -m 644 Info.plist "$app/Contents/Info.plist"
install -m 644 Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$app/Contents/PkgInfo"
codesign --force --sign - --entitlements Cove.entitlements "$app"
codesign --verify --strict "$app"
# Replace only the named build product, after the new bundle has passed signing.
if [[ -e dist/Cove.app ]]; then mv -- dist/Cove.app "$stage/previous.app"; fi
if ! mv -- "$app" dist/Cove.app; then
    if [[ -d "$stage/previous.app" ]]; then mv -- "$stage/previous.app" dist/Cove.app; fi
    exit 1
fi
printf '%s\n' "$PWD/dist/Cove.app"
