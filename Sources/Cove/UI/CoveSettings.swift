import AppKit
import SwiftUI

struct CoveSettings: View {
    let island: IslandController

    var body: some View {
        @Bindable var model = island.model
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                CoveAlcoveMark()
                    .frame(width: 18, height: 18)
                Text("Cove Settings").font(.headline)
            }
            VStack(alignment: .leading, spacing: 7) {
                Toggle("Show Cove island", isOn: $model.showIsland)
                Toggle("Auto-hide for mic/camera & system HUDs", isOn: $model.autoHideForCapture)
                Toggle("Capture system keys in VM (⌘Tab, ⌘Space)", isOn: $model.captureSystemKeys)
                if let reason = island.autoHideReason {
                    Text("Auto-hidden: \(reason.rawValue)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Picker("Island style", selection: $model.calibration.style) {
                    ForEach(IslandStyle.allCases) { Text($0.rawValue).tag($0) }
                }
                calibrationSlider("Horizontal", value: $model.calibration.x, range: -20...20)
                calibrationSlider("Vertical", value: $model.calibration.y, range: -15...40)
                calibrationSlider("Width adjustment", value: $model.calibration.width, range: -20...72)
                Text("OLED mode clears the measured camera width plus a 12 pt buffer.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Reset island calibration") { model.calibration = IslandCalibration() }
                    .buttonStyle(.link)
            }
            .disabled(!model.showIsland)
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                if !model.vms.isEmpty {
                    HStack {
                        Picker("Virtual machine", selection: $model.selectedID) {
                            ForEach(model.vms) { Text($0.id.name).tag(Optional($0.id)) }
                        }
                        .disabled(model.isBusy)
                        Button("New Sandbox…", action: island.openCreateSandbox)
                            .controlSize(.small)
                            .help("Create a new local sandbox")
                    }
                } else {
                    HStack {
                        Text(model.isLoading ? "Checking Lume…" : "No local sandboxes yet.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Create Sandbox…", action: island.openCreateSandbox)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                }
                if let vm = model.selected {
                    VMSettingsControls(model: model, vm: vm)
                        .id(vm.id)
                }
                if let error = model.actionError { Text(error).font(.caption).foregroundStyle(Theme.amber) }
            }
            Divider()
            Button("Quit Cove") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
        }
        .padding(15)
        .frame(width: 364)
    }

    private func calibrationSlider(_ label: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        let points = Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) })
        let reading = "\(value.wrappedValue.formatted(.number.sign(strategy: .always()))) pt"
        return HStack {
            Slider(value: points, in: Double(range.lowerBound)...Double(range.upperBound), step: 1) {
                Text(label)
            }
            .accessibilityValue(reading)
            Text(reading).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }
}

private struct VMSettingsControls: View {
    let model: CoveModel
    let vm: VM
    @State private var draftCores: Int?
    @State private var draftMemory: UInt64?
    @State private var draftDisplay: String?
    @State private var width: String?
    @State private var height: String?
    @State private var sshTarget = ""
    @State private var installingClipboard = false
    @State private var clipboardFeedback: String?
    @State private var clipboardFeedbackIsError = false

    private static let auto = "auto"
    private static let custom = "custom"
    private static let displays = [
        ("3024x1964", "3024 × 1964 · 14-inch OLED Retina"),
        ("2560x1664", "2560 × 1664 · 14-inch HiDPI"),
        ("1728x1117", "1728 × 1117 · 16-inch"),
        ("1512x982", "1512 × 982"),
    ]

    private let limits = VMResourceLimits.host
    private var savedCores: Int? { model.pendingSettings.cpuCount ?? vm.cores }
    private var savedMemory: UInt64? { model.pendingSettings.memorySize ?? vm.memoryBytes }
    private var savedDisplay: VMDisplaySetting? { model.displaySetting(for: vm) }
    private var displayChoice: String {
        if let draftDisplay { return draftDisplay }
        guard let savedDisplay else { return Self.custom }
        if savedDisplay.isAutomatic { return Self.auto }
        let name = savedDisplay.resolution.description
        return Self.displays.contains { $0.0 == name } ? name : Self.custom
    }

    private var resolution: Resolution? {
        switch displayChoice {
        case Self.auto:
            if draftDisplay != nil, let screen = NSScreen.main {
                let backing = screen.convertRectToBacking(screen.frame)
                if let host = Resolution(Int(backing.width), Int(backing.height)) { return host }
            }
            return savedDisplay?.resolution ?? Resolution(1512, 982)
        case Self.custom:
            guard let w = Int(width ?? savedDisplay.map { String($0.resolution.width) } ?? ""),
                  let h = Int(height ?? savedDisplay.map { String($0.resolution.height) } ?? "") else { return nil }
            return Resolution(w, h)
        default:
            return Resolution(displayChoice)
        }
    }

    private var edits: VMConfigChanges {
        let display = resolution.map { VMDisplaySetting(resolution: $0, isAutomatic: displayChoice == Self.auto) }
        return VMConfigChanges(cpuCount: draftCores == savedCores ? nil : draftCores,
                               memorySize: draftMemory == savedMemory ? nil : draftMemory,
                               display: display == savedDisplay ? nil : display)
    }

    var body: some View {
        let changes = edits
        let pending = !model.pendingSettings.isEmpty
        let needsRestart = model.status.canOpen && (pending || !changes.isEmpty || model.sharedFolderNeedsRestart(for: vm))
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("Performance")
                Spacer()
                ForEach(VMResourceLimits.Preset.allCases, id: \.self) { preset in
                    if let allocation = limits.allocation(for: preset) {
                        Button(preset.rawValue) {
                            draftCores = allocation.cores
                            draftMemory = UInt64(allocation.memoryGB) * VMResourceLimits.bytesPerGB
                        }
                        .help("\(allocation.cores) cores · \(allocation.memoryGB) GB RAM")
                    }
                }
            }
            .controlSize(.small)
            let cores = min(limits.cores.upperBound, max(limits.cores.lowerBound, draftCores ?? savedCores ?? 2))
            Stepper(value: Binding(get: { cores }, set: { draftCores = $0 }), in: limits.cores) {
                LabeledContent("CPU", value: "\(cores) cores")
                    .monospacedDigit()
            }
            if let minimum = limits.memoryGB.first {
                let requested = (draftMemory ?? savedMemory ?? 0) / VMResourceLimits.bytesPerGB
                let index = limits.memoryGB.lastIndex { UInt64($0) <= requested } ?? 0
                let reading = "\(limits.memoryGB[index]) GB"
                if limits.memoryGB.count > 1 {
                    HStack {
                        Slider(value: Binding(get: { Double(index) }, set: {
                            draftMemory = UInt64(limits.memoryGB[Int($0)]) * VMResourceLimits.bytesPerGB
                        }), in: 0...Double(limits.memoryGB.count - 1), step: 1) {
                            Text("RAM")
                        }
                        .accessibilityValue(reading)
                        Text(reading).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                } else {
                    LabeledContent("RAM", value: "\(minimum) GB")
                }
            }
            Picker("VM display", selection: Binding(get: { displayChoice }, set: { draftDisplay = $0 })) {
                Text("Auto / Dynamic").tag(Self.auto)
                ForEach(Self.displays, id: \.0) { Text($0.1).tag($0.0) }
                Text("Custom").tag(Self.custom)
            }
            if displayChoice == Self.custom {
                HStack {
                    TextField("Width", text: Binding(get: { width ?? savedDisplay.map { String($0.resolution.width) } ?? "" },
                                                     set: { width = $0 }))
                    Text("×")
                    TextField("Height", text: Binding(get: { height ?? savedDisplay.map { String($0.resolution.height) } ?? "" },
                                                      set: { height = $0 }))
                }
                .textFieldStyle(.roundedBorder)
            }
            if vm.supportsSharedFolder {
                Divider()
                sharedFolderControls
            }
            if vm.supportsClipboardSync {
                Divider()
                clipboardControls
            }
            HStack {
                Text(needsRestart ? (model.status == .external ? "Applies after stopping in Lume" : "Applies on restart")
                     : model.status == .stopped ? "Applies on next start" : "")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("Save") { save(changes) }
                    .disabled(changes.isEmpty || resolution == nil)
                if model.status == .running && needsRestart {
                    Button("Restart Now") {
                        if changes.isEmpty || save(changes) { model.act(.restart) }
                    }
                    .disabled(!changes.isEmpty && resolution == nil)
                }
            }
            .controlSize(.small)
        }
        .disabled(!model.canEditSettings)
    }

    private var sharedFolderControls: some View {
        let folder = model.sharedFolder(for: vm)
        return VStack(alignment: .leading, spacing: 7) {
            Text("Shared Folder").font(.subheadline.weight(.semibold))
            if let folder {
                Text(folder.url.path)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(folder.url.path)
                Picker("Guest access", selection: Binding(get: { folder.readOnly }, set: { readOnly in
                    var updated = folder
                    updated.readOnly = readOnly
                    model.setSharedFolder(updated, for: vm)
                })) {
                    Text("Read Only").tag(true)
                    Text("Read & Write").tag(false)
                }
                .pickerStyle(.segmented)
            } else {
                Text("Off · No host folders are shared.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Choose Folder…", action: chooseFolder)
                Button("Use ~/CoveDrop") {
                    do { model.setSharedFolder(try .coveDrop(), for: vm) }
                    catch { model.recordError(error) }
                }
                if folder != nil {
                    Spacer()
                    Button("Clear") { model.setSharedFolder(nil, for: vm) }
                }
            }
            .controlSize(.small)
            if model.status == .external {
                Text("Shared folders apply only when you start this guest in Cove.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if folder != nil {
                Text("In the guest: Finder → My Shared Files.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var clipboardControls: some View {
        let syncStatus = model.clipboardSyncStatus(for: vm)
        let folder = model.sharedFolder(for: vm)
        let (dotColor, badgeText): (Color, String) = switch syncStatus {
        case .connected: (Theme.green, "Clipboard: Connected")
        case .notInstalled: (Theme.amber, "Clipboard: Not installed")
        case .stopped: (Theme.stopped, "Start VM to check")
        case .unavailable: (Theme.stopped, "Unavailable")
        }
        let suggested = ClipboardHelperInstaller.suggestedSSHTarget(forMAC: vm.macAddress)
        let effectiveTarget = sshTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (suggested ?? "")
            : sshTarget
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Clipboard").font(.subheadline.weight(.semibold))
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(dotColor).frame(width: 6, height: 6)
                    Text(badgeText).font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 6) {
                Button("Type Clipboard (⇧⌘V)") {
                    _ = model.typeClipboardIntoSelectedVM()
                }
                .disabled(model.status != .running || model.isBusy)
                .help("Send host clipboard as keystrokes with zero guest setup")
                Spacer()
            }
            .controlSize(.small)
            if syncStatus != .connected {
                HStack(spacing: 6) {
                    TextField(suggested ?? "lume@192.168.64.x", text: $sshTarget)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                        .onAppear {
                            if sshTarget.isEmpty, let suggested { sshTarget = suggested }
                        }
                    Button(installingClipboard ? "Installing…" : "Install Sync") {
                        installClipboardHelper(target: effectiveTarget)
                    }
                    .disabled(installingClipboard || ClipboardHelperInstaller.validateSSHTarget(effectiveTarget) == nil)
                }
                .controlSize(.small)
                HStack(spacing: 6) {
                    Button("Copy to Shared Folder") {
                        stageClipboardHelperInSharedFolder(folder)
                    }
                    .disabled(folder == nil || folder?.readOnly == true)
                    .help(folder == nil ? "Choose a Read & Write Shared Folder above first"
                          : folder?.readOnly == true ? "Switch Shared Folder to Read & Write first"
                          : "Copy double-clickable installer to Shared Folder (no SSH needed)")
                    Button("Copy Command") {
                        let cmd = ClipboardHelperInstaller.installCommand(forTarget: effectiveTarget)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(cmd, forType: .string)
                        clipboardFeedbackIsError = false
                        clipboardFeedback = "Copied install command to clipboard."
                    }
                    Spacer()
                }
                .controlSize(.small)
                if let clipboardFeedback {
                    Text(clipboardFeedback)
                        .font(.caption)
                        .foregroundStyle(clipboardFeedbackIsError ? Theme.amber : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func installClipboardHelper(target: String) {
        installingClipboard = true
        clipboardFeedback = nil
        clipboardFeedbackIsError = false
        Task {
            defer { installingClipboard = false }
            do {
                try await ClipboardHelperInstaller.installOverSSH(target: target)
                clipboardFeedbackIsError = false
                clipboardFeedback = "Clipboard Sync installed. It connects automatically over virtual serial."
            } catch {
                clipboardFeedbackIsError = true
                clipboardFeedback = error.localizedDescription
            }
        }
    }

    private func stageClipboardHelperInSharedFolder(_ folder: VMSharedFolder?) {
        do {
            _ = try ClipboardHelperInstaller.stageInSharedFolder(folder)
            clipboardFeedbackIsError = false
            clipboardFeedback = "Copied Install-Cove-Clipboard.command to Shared Folder. Double-click it in Finder → My Shared Files inside the guest."
        } catch {
            clipboardFeedbackIsError = true
            clipboardFeedback = error.localizedDescription
        }
    }

    private func chooseFolder() {
        guard let window = NSApp.keyWindow else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.prompt = "Share"
        picker.beginSheetModal(for: window) { response in
            guard response == .OK, let url = picker.url else { return }
            do { model.setSharedFolder(try VMSharedFolder(url: url), for: vm) }
            catch { model.recordError(error) }
        }
    }

    @discardableResult
    private func save(_ changes: VMConfigChanges) -> Bool {
        guard model.saveSettings(changes) else { return false }
        draftCores = nil
        draftMemory = nil
        draftDisplay = nil
        width = nil
        height = nil
        return true
    }
}
