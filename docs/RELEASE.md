# Releasing Cove

This guide covers updating the app icon, building and verifying a local `Cove.dmg`, and publishing a tagged GitHub Release.

## Prerequisites

- Apple Silicon Mac running **macOS 15+**
- Xcode command-line tools selected (`xcode-select -p`)
- Clean git working tree on `main`

## 1. Swap the App Icon (Optional)

To drop in a new square PNG (1024×1024 px recommended; minimum 512×512 px) or prebuilt `.icns` file:

```sh
./scripts/set-icon.sh path/to/icon.png --rebuild
```

What this does:
- Validates the source image and generates all standard macOS `.iconset` resolutions (`16`, `32`, `128`, `256`, `512` and `@2x` variants).
- Writes `Resources/AppIcon.icns` atomically via `iconutil` and verifies the output.
- With `--rebuild`, runs `./build-app.sh` and `./scripts/build-dmg.sh` to refresh `dist/Cove.app` and `dist/Cove.dmg`.

Commit `Resources/AppIcon.icns` before tagging if the icon changed.

## 2. Run Tests & Build `dist/Cove.dmg`

```sh
swift test
./scripts/build-dmg.sh
```

`./scripts/build-dmg.sh` performs a full release build and automated verification:
1. Builds Release arm64 `dist/Cove.app` via `./build-app.sh` (pass `--skip-app-build` if already built).
2. Runs `codesign --verify --strict dist/Cove.app`.
3. Verifies `dist/Cove.app` carries only `com.apple.security.virtualization` with zero unexpected sandbox or TCC entitlements.
4. Verifies `Info.plist` contains zero TCC usage description keys.
5. Packages `Cove.app` and an `Applications -> /Applications` symlink into a UDZO-compressed `dist/Cove.dmg` and generates `dist/Cove.dmg.sha256`.
6. Mounts `dist/Cove.dmg` read-only in a temporary mount point, extracts `Cove.app` via `ditto`, re-runs `codesign --verify --strict`, detaches cleanly, and prints the final DMG size in MB.

> [!TIP]
> Pass `--no-verify` only for fast local iteration. Always keep verification enabled for release candidates.

## 3. Bump Version (When Cutting a New Release)

Update `CFBundleShortVersionString` (for example `0.1.0`) and `CFBundleVersion` in `Info.plist`, commit the change, and push to `main`.

## 4. Tag & Publish via GitHub Actions

Create and push an annotated semver tag matching `v*`:

```sh
git tag -a v0.1.0 -m "Cove v0.1.0"
git push origin v0.1.0
```

Pushing a `v*` tag triggers `.github/workflows/release.yml` on `macos-15`, which:
1. Runs `swift test`.
2. Builds and verifies `dist/Cove.dmg` and `dist/Cove.dmg.sha256` via `./scripts/build-dmg.sh`.
3. Creates a GitHub Release for the tag and uploads `Cove.dmg` and `Cove.dmg.sha256` with installation and Gatekeeper instructions.

You can also trigger the release workflow manually from the GitHub Actions tab via **Run workflow** (`workflow_dispatch`).

## 5. Post-Release Smoke Check

1. Download `Cove.dmg` from the published GitHub Release page.
2. Verify the checksum against `Cove.dmg.sha256`:
   ```sh
   shasum -a 256 -c Cove.dmg.sha256
   ```
3. Mount `Cove.dmg`, drag `Cove.app` to `Applications`, clear quarantine (`xattr -dr com.apple.quarantine /Applications/Cove.app`), and verify Cove launches cleanly.
