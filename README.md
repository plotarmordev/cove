<p align="center">
  <img src="docs/assets/cove-icon.png" width="112" height="112" alt="Cove app icon" />
</p>

<h1 align="center">Cove</h1>

<p align="center"><strong>Native macOS Dynamic Island &amp; menu bar home for local Lume sandboxes — zero VNC, zero TCC permissions.</strong></p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS 15+" />
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-000000?style=flat-square&logo=apple&logoColor=white" alt="Apple Silicon" />
  <img src="https://img.shields.io/badge/License-MIT-000000?style=flat-square" alt="License: MIT" />
</p>

> **Support independent open tools & local-AI R&D:** I build Cove and my other open tools and local-AI research out of pocket, with no lab or VC funding. If Cove is useful to you, you can support future releases and GPU runs here: [ko-fi.com/plotarmordev](https://ko-fi.com/plotarmordev)

---

## Screenshots

| Dynamic Island (Expanded) | First-Run Initial Box | Menu Bar Popover |
| :---: | :---: | :---: |
| ![Cove Dynamic Island showing sandbox-1](docs/screenshots/island-expanded.png) | ![Cove First-Run Initial Box setup wizard](docs/screenshots/first-run-onboarding.png) | ![Cove Menu Bar popover](docs/screenshots/menubar-popover.png) |

---

## Why I built Cove

I wanted a fast, quiet place on Apple Silicon to run local macOS and Linux sandboxes without VNC lag, background HTTP servers, or macOS permission prompts. Cove reads Lume VM bundles directly and boots them inside Apple's native `Virtualization.framework` viewer, keeping your active sandbox one glance away in the Dynamic Island or menu bar — with zero Screen Recording, Accessibility, Input Monitoring, microphone, or camera permissions.

---

## Download

**[Download Cove.dmg](https://github.com/plotarmordev/cove/releases/latest)** *(macOS 15+ · Apple Silicon)*

1. Download **`Cove.dmg`** from the latest release.
2. Open the disk image and drag **`Cove.app`** into **`Applications`**.
3. Open **Cove** from Applications.

> [!NOTE]
> **Gatekeeper note for open-source builds:** Prebuilt releases are locally ad-hoc signed with the Virtualization entitlement rather than notarized with a paid Apple Developer ID. If macOS blocks the first launch, clear the quarantine attribute in Terminal:
>
> ```sh
> xattr -dr com.apple.quarantine /Applications/Cove.app
> ```
>
> Alternatively, open **System Settings → Privacy & Security** and click **Open Anyway**.

---

## First Launch — Create Your First Sandbox

Cove works out of the box with zero prior setup:

- **No sandboxes yet?** Cove opens its **Initial Box** setup window on first launch.
  1. Cove checks for the `lume` CLI (`0.7.2+` in the `0.7` series). If Lume is not installed yet, Cove shows the official install command with one-click copy and **Open Terminal** actions:
     ```sh
     /bin/bash -c "$(curl -fsSL https://cua.ai/lume/install.sh)"
     ```
  2. Pick a sandbox name (default `sandbox-1`), OS (**macOS** or **Linux**), provisioning mode (**Fresh Install** or **Pull Image**), host-bounded **CPU** and **Memory** sliders, and a custom **Disk Size** in GB (type any size or tap a quick preset).
  3. Click **Create Sandbox** to stream live provisioning progress inside Cove, then launch directly into Cove's native viewer once ready.
- **Already have local Lume VMs?** Cove automatically discovers existing bundles in `~/.lume` on startup — no migration required, and `lume` is not required to run VMs that Cove starts directly.

---

## Features

### Native Apple `Virtualization.framework` Viewer
- Boots `~/.lume/<vm>` (`config.json`, `disk.img`, `nvram.bin`) directly with hardware-accelerated graphics and zero VNC fallback.
- Choose fixed Retina resolutions or **Auto / Dynamic** resizing in **Cove Settings**, alongside host-sized CPU and RAM presets or custom values.
- **Native macOS Full Screen Spaces:** Click the green window button or press **⌃⌘F** to move the VM into a standard macOS Full Screen Space. The guest menu bar stays cleanly below the top camera strip (100% clickable without triggering the host menu bar), 3-finger trackpad Space swipes work natively, and **Auto / Dynamic** resizing keeps the guest display sharp.
- **Host-safe keyboard input:** System shortcut capture (`⌘Tab`, `⌘Space`, Mission Control) is **off by default** so the sandbox never steals host shortcuts; opt in anytime under **Cove Settings → Capture system keys in VM**.
- Audio output is enabled; microphone passthrough is off.
- Closing the VM window hides it while keeping the guest running; clicking the Dock icon or **Open** restores the same window.
- **Stop** requests a clean guest shutdown with a 15-second force-off fallback; **Force Stop** powers off immediately; quitting Cove cleanly shuts down guests Cove owns.
- Config edits update only CPU, RAM, or display fields in Lume's config once the VM stops and take effect on the next boot (**Restart Now** requests a clean shutdown without force power-off).
- If Lume already owns a VM's disk, Cove never double-opens it: **Attach in Lume** hands display to Lume `0.7.2+`'s native viewer, and **Stop VM** hands shutdown to Lume. A Lume-suspended guest should be resumed and shut down in Lume before Cove boots it directly.

### Dynamic Island & Menu Bar Popover
- Hover over the island to expand controls and a **read-only native display preview** mounted only while hovered and expanded — zero frame copying, screen capture, or preview polling.
- Click to pin the expanded island, click away or press **Escape** to collapse.
- **Auto-hide** is opt-in and **off by default**. Enable it in Settings to yield to active local microphone/camera capture or visible overlapping system HUDs.
- Prefer a classic setup? Disable **Show Cove island** in Settings for menu-bar-only controls with guaranteed non-overlap.

### macOS Guest Clipboard (Zero-Setup + Seamless Two-Way Sync)
- **Instant Type Clipboard (`⇧⌘V`, zero setup):** Press **⇧⌘V**, choose **Edit → Type Clipboard into Sandbox**, or click **Type** in the expanded island/menu bar popover to send your host clipboard text directly into the active sandbox as keystrokes — works on minute one on every brand-new macOS or Linux VM with **zero guest helper**, **zero SSH**, and **zero Accessibility permissions**.
- **Seamless Two-Way Clipboard Sync (`cove-clipd`):** For automatic bidirectional copy/paste (up to **4 MB** plain text, including Unicode) over Cove's private virtual serial device with zero network traffic:
  1. Open **Cove Settings → Clipboard** to see live connection status (**Clipboard: Connected** vs **Not installed**).
  2. Cove auto-discovers your VM's local IP from `/var/db/dhcpd_leases` — click **Install Sync** to install over SSH in one click, or click **Copy to Shared Folder** to drop a double-clickable `Install-Cove-Clipboard.command` into **Finder → My Shared Files** (no SSH needed).
  3. You can also run the bundled script from Terminal:
     ```sh
     /Applications/Cove.app/Contents/Resources/install-cove-clipd lume@192.168.64.2
     ```
- Clipboard sync stays active while the VM window is key and flushes the last guest copy on blur unless you have already copied new text on the host. macOS may prompt once for programmatic clipboard access when Cove or `cove-clipd` first reads copied text. If the agent is not installed, the VM works normally and **Type Clipboard (`⇧⌘V`)** is always available.
- Automatic sync skips items marked concealed or transient. To send such text deliberately, use **Type Clipboard** for plain ASCII. Reinstall the updated guest helper to apply the same filter to guest copies.
- Linux guests support Spice clipboard sharing natively (plus **Type Clipboard**).

### Opt-In Finder Shared Folder
- Off by default and configured per VM in **Cove Settings → Shared Folder**.
- Pulling the same image again under the same name does not restore access. If you shared a folder with an earlier version of Cove, select it again after upgrading.
- Click **Use ~/CoveDrop** to create or select a dedicated drop folder, or pick any folder you choose.
- Defaults to **Read-Only**; switch to **Read & Write** when you want the guest to create, modify, or delete shared files. **Clear** disables sharing without deleting files.
- Start or restart the VM in Cove and open **Finder → My Shared Files** in a macOS guest — no guest helper or `sudo` needed.

### Instant APFS Snapshots
- **Snapshot** creates a same-volume APFS copy-on-write clone of a stopped VM, coordinating safely with Lume file locks.
- Snapshots preserve the original guest identity, so avoid running a snapshot and its source VM at the same time.

### Privacy & Security First
- Single entitlement: `com.apple.security.virtualization` — no sandbox creep or hidden helpers.
- Zero TCC permissions: no Screen Recording, Accessibility, Input Monitoring, Camera, Microphone, Contacts, Location, or Apple Events usage descriptions.
- No background HTTP server or open loopback API.

---

## Build from Source

Requires **macOS 15+**, **Apple Silicon**, and **Xcode** selected (`xcode-select`).

```sh
# Run the test suite
swift test

# Build Release arm64 dist/Cove.app
./build-app.sh

# Build and verify a drag-to-Applications dist/Cove.dmg (+ SHA-256 checksum)
./scripts/build-dmg.sh
```

### Swap the App Icon

To replace the Dock and bundle icon with a custom PNG (512×512 px or larger recommended) or `.icns` file:

```sh
./scripts/set-icon.sh path/to/icon.png --rebuild
```

This generates `Resources/AppIcon.icns` atomically and rebuilds `dist/Cove.app` and `dist/Cove.dmg`. See [docs/RELEASE.md](docs/RELEASE.md) for the full release workflow.

---

## Display & Notch Notes

- Xcode 27.2 marks `ActivityAttributes`, `Activity.request`, `ActivityConfiguration`, and `DynamicIsland` unavailable on macOS regardless of signing. Cove renders its overlay in a fixed, transparent, non-activating AppKit panel.
- Automatic overlay placement prefers the built-in camera display.
- On OLED MacBook Pro models, Cove centers a 137 pt collapsed pill 6 pt below the top display edge with a 71 pt center gap reserved for the camera and privacy indicator, flanked by the Cove mark and status dot. Classic notches anchor to the top display edge; external monitors use the 6 pt floating gap.
- Settings exposes overlay style, horizontal/vertical offset, and width adjustments.
- Auto-hide ignores virtual, Bluetooth, and Continuity inputs; private compositor surfaces may not appear in the public window list. Visual tokens and geometry defaults live in `Sources/Cove/UI/Theme.swift`.

---

## Architecture Overview

```text
Sources/
├── Cove/
│   ├── App/             # App lifecycle, menu commands, window coordination (CoveApp.swift)
│   ├── Model/           # Observable VM state, host resource limits, shared folder config
│   ├── Virtualization/  # Native Virtualization.framework engine, ~/.lume store, VM window,
│   │                    # virtual-serial clipboard bridge, and Lume CLI service
│   ├── Island/          # Non-activating overlay panel, hover geometry, system HUD/mic checks
│   ├── Onboarding/      # First-run Initial Box wizard and streaming Lume provisioning runner
│   └── UI/              # Menu bar popover, Cove Settings, and dark OLED visual theme
├── CoveClipboard/       # Framed virtual-serial clipboard protocol and monitor
└── CoveClipd/           # Lightweight macOS guest clipboard LaunchAgent binary
```

---

## References

- [Cua Spaces' notch panel](https://github.com/trycua/cua/blob/main/libs/spaces-notch-swift/Sources/CuaSpacesNotchUI/NotchPanel.swift) uses an above-menu-bar non-activating panel across Spaces, a stable frame during animation, and AppKit's screen insets. Its [notch model](https://github.com/trycua/cua/blob/main/apps/cua-spaces-macos/Sources/CuaSpacesMacKit/Models/NotchModel.swift) separates hover dwell and close delays; its [backend](https://github.com/trycua/cua/blob/main/apps/cua-spaces-macos/Sources/CuaSpacesMacKit/Models/SpacesBackend.swift) subscribes to SDK changes and queries the loopback Lume API for VM counts. That app code is FSL-1.1-MIT and credits MIT-licensed CodeIsland and NotchDrop for panel behavior. Cove uses original code, AppKit window-local hover and clicks, and bounded polling of the existing `lume` executable — no Cua app code or dependencies are included.
- [Lume CLI reference](https://cua.ai/docs/lume/reference/cli) and the [0.7.2 list printer](https://github.com/trycua/cua/blob/lume-v0.7.2/libs/lume/src/VM/VMDetailsPrinter.swift).
- [AppKit's auxiliary top-left area](https://developer.apple.com/documentation/appkit/nsscreen/auxiliarytopleftarea-uglc) and [safe-area compatibility mode](https://developer.apple.com/documentation/bundleresources/information-property-list/nsprefersdisplaysafeareacompatibilitymode).

---

## License

Released under the [MIT License](LICENSE).
