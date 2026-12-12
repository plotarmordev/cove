import SwiftUI

struct InitialBoxView: View {
    @Bindable var model: InitialBoxModel
    var onClose: (@MainActor () -> Void)?

    private static let cardBackground = Color.white.opacity(0.055)
    private static let surfaceRadius: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            switch model.phase {
            case .setup:
                setupContent
            case .creating:
                creatingContent
            case .completed(let id):
                completedContent(id: id)
            case .failed(let message):
                failedContent(message: message)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Theme.oled)
        .preferredColorScheme(.dark)
        .task {
            if model.lumeStatus == .checking {
                await model.checkLume()
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.control)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.controlBorder, lineWidth: 1)
                CoveAlcoveMark()
                    .frame(width: 19, height: 19)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.windowTitle)
                    .font(.system(size: 17, weight: .semibold))
                    .tracking(-0.25)
                    .foregroundStyle(.white)
                Text("Native Apple Virtualization sandbox")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            lumeStatusBadge
        }
    }

    private var lumeStatusBadge: some View {
        let (dotColor, label): (Color, String) = switch model.lumeStatus {
        case .checking:
            (Theme.amber, "Checking…")
        case .missing:
            (Theme.amber, "Lume Required")
        case .incompatible:
            (Theme.amber, "Update Lume")
        case .ready(_, let version):
            (Theme.green, "Lume \(version)")
        }

        return HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.label)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Color.white.opacity(0.06), in: Capsule())
        .overlay { Capsule().strokeBorder(Theme.hairline, lineWidth: 1) }
    }

    @ViewBuilder
    private var setupContent: some View {
        if !model.lumeStatus.isReady {
            lumeInstallCard
        }

        configurationCard
            .opacity(model.lumeStatus.isReady ? 1 : 0.45)
            .allowsHitTesting(model.lumeStatus.isReady)

        setupFooter
    }

    private var lumeInstallCard: some View {
        let shape = RoundedRectangle(cornerRadius: Self.surfaceRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.amber)
                Text(lumeCardHeading)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Link(destination: LumeCLIDetector.docsURL) {
                    HStack(spacing: 3) {
                        Text("Lume Docs")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.muted)
                }
            }

            Text(lumeCardDescription)
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text(LumeCLIDetector.installCommand)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Theme.value)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Theme.controlBorder, lineWidth: 1)
            }

            HStack(spacing: 8) {
                Button {
                    model.copyInstallCommand()
                } label: {
                    Label(
                        model.copiedInstallCommand ? "Copied" : "Copy Command",
                        systemImage: model.copiedInstallCommand ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(OnboardingButtonStyle(.secondary))

                Button {
                    model.openTerminalApp()
                } label: {
                    Label("Open Terminal", systemImage: "terminal")
                }
                .buttonStyle(OnboardingButtonStyle(.secondary))

                Spacer(minLength: 4)

                Button {
                    Task { await model.checkLume() }
                } label: {
                    if model.lumeStatus == .checking {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Check Again", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(OnboardingButtonStyle(.primaryCompact))
                .disabled(model.lumeStatus == .checking)
            }
        }
        .padding(16)
        .background(Self.cardBackground, in: shape)
        .overlay { shape.strokeBorder(Theme.controlBorder, lineWidth: 1) }
    }

    private var lumeCardHeading: String {
        switch model.lumeStatus {
        case .checking:
            "Checking for Lume…"
        case .incompatible(let version):
            "Update Lume (found \(version))"
        case .missing, .ready:
            "Install Lume to Create Sandboxes"
        }
    }

    private var lumeCardDescription: String {
        switch model.lumeStatus {
        case .incompatible(let version):
            "Cove found Lume \(version), but requires Lume \(LumeCLIDetector.minimumSupportedVersion) or newer in the 0.7 series to provision sandboxes. Cove runs every VM natively via Apple Virtualization."
        default:
            "Cove uses the open-source Lume CLI to download and initialize VMs, then runs them directly via Apple Virtualization. Run this command in Terminal, then click Check Again."
        }
    }

    private var configurationCard: some View {
        let shape = RoundedRectangle(cornerRadius: Self.surfaceRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 14) {
            // Sandbox Name
            VStack(alignment: .leading, spacing: 6) {
                sectionLabel("Sandbox Name")
                TextField("sandbox-1", text: $model.name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                hasNameError ? Theme.amber.opacity(0.8) : Theme.controlBorder,
                                lineWidth: 1
                            )
                    }
                if let error = model.validationError {
                    Text(error.localizedDescription)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.amber)
                }
            }

            // OS + Provisioning Mode
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    sectionLabel("Operating System")
                    Picker("Operating System", selection: $model.os) {
                        ForEach(InitialBoxOS.allCases) { os in
                            Text(os.rawValue).tag(os)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                VStack(alignment: .leading, spacing: 6) {
                    sectionLabel("Setup Mode")
                    Picker("Setup Mode", selection: $model.modeKind) {
                        ForEach(InitialBoxModeKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }

            if model.modeKind == .pullImage {
                VStack(alignment: .leading, spacing: 6) {
                    sectionLabel("OCI Image Reference")
                    TextField(model.os.defaultImageReference, text: $model.imageReference)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Theme.controlBorder, lineWidth: 1)
                        }
                    Text("Pulls a prebuilt VM image directly into your local Lume storage.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                }
            } else {
                // Host-bounded CPU & RAM Sliders
                VStack(alignment: .leading, spacing: 10) {
                    cpuSliderRow
                    memorySliderRow
                }

                // Editable Disk Size (custom GB typing + quick-pick chips)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .center, spacing: 10) {
                        sectionLabel("Disk Size")
                        Spacer()
                        HStack(spacing: 5) {
                            TextField("\(model.os.defaultDiskGB)", text: $model.diskGBText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced).monospacedDigit())
                                .multilineTextAlignment(.trailing)
                                .foregroundStyle(.white)
                                .frame(width: 58)
                                .accessibilityLabel("Disk size in GB")
                            Text("GB")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.muted)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    model.diskValidationMessage != nil ? Theme.amber.opacity(0.75) : Theme.controlBorder,
                                    lineWidth: 1
                                )
                        }
                    }

                    HStack(spacing: 8) {
                        ForEach(model.os.diskOptionsGB, id: \.self) { sizeGB in
                            diskOptionChip(sizeGB)
                        }
                    }

                    if let diskMessage = model.diskValidationMessage {
                        Text(diskMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.amber)
                    }
                }

                // Optional Unattended Setup (macOS fresh only)
                if model.os == .macOS {
                    HStack {
                        sectionLabel("macOS Setup Assistant")
                        Spacer()
                        Picker("Unattended Setup", selection: Binding(
                            get: { model.unattendedPreset ?? "" },
                            set: { model.unattendedPreset = $0.isEmpty ? nil : $0 }
                        )) {
                            ForEach(InitialBoxModel.unattendedOptions, id: \.id) { option in
                                Text(option.label).tag(option.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }
                }
            }
        }
        .padding(18)
        .background(Self.cardBackground, in: shape)
        .overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1) }
    }

    private var cpuSliderRow: some View {
        let range = model.limits.cores
        let canSlide = range.lowerBound < range.upperBound
        let binding = Binding<Double>(
            get: { Double(model.cpuCount) },
            set: { model.cpuCount = Int($0.rounded()) }
        )
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                sectionLabel("CPU")
                Spacer()
                Text("\(model.cpuCount) \(model.cpuCount == 1 ? "core" : "cores")")
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(.white)
            }
            if canSlide {
                Slider(
                    value: binding,
                    in: Double(range.lowerBound)...Double(range.upperBound),
                    step: 1
                )
                .controlSize(.small)
                .tint(.white)
                .accessibilityLabel("CPU cores")
                .accessibilityValue("\(model.cpuCount) cores")
            }
        }
    }

    private var memorySliderRow: some View {
        let options = model.limits.memoryGB
        let canSlide = options.count > 1
        let binding = Binding<Double>(
            get: { Double(model.memorySliderIndex) },
            set: { model.memorySliderIndex = Int($0.rounded()) }
        )
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                sectionLabel("Memory")
                Spacer()
                Text("\(model.memoryGB) GB")
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(.white)
            }
            if canSlide {
                Slider(
                    value: binding,
                    in: 0...Double(options.count - 1),
                    step: 1
                )
                .controlSize(.small)
                .tint(.white)
                .accessibilityLabel("Memory in GB")
                .accessibilityValue("\(model.memoryGB) GB")
            }
        }
    }

    private func diskOptionChip(_ sizeGB: Int) -> some View {
        let selected = model.parsedDiskGB == sizeGB
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button {
            model.diskGB = sizeGB
        } label: {
            Text("\(sizeGB) GB")
                .font(.system(size: 12, weight: selected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(selected ? .black : Theme.label)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(selected ? Color.white : Theme.control, in: shape)
                .overlay {
                    if !selected {
                        shape.strokeBorder(Theme.controlBorder, lineWidth: 1)
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    private var setupFooter: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Storage: \(model.storagePreviewPath)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if model.modeKind == .createFresh, model.os == .macOS {
                    Text("First macOS download fetches an Apple IPSW (~15 GB).")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted.opacity(0.85))
                } else if model.spec.requiresInstallerMount {
                    Text("Creates a blank ARM64 disk. Mount a Linux ARM64 ISO on first boot, or use Pull Image.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted.opacity(0.85))
                }
            }

            Spacer(minLength: 8)

            Button {
                model.createSandbox()
            } label: {
                Label("Create Sandbox", systemImage: "plus")
            }
            .buttonStyle(OnboardingButtonStyle(.primary))
            .disabled(!model.canCreate)
        }
    }

    private var creatingContent: some View {
        let shape = RoundedRectangle(cornerRadius: Self.surfaceRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Creating \(model.spec.normalizedName)…")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                if let progress = model.progress {
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(Theme.value)
                }
            }

            if let progress = model.progress {
                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(.white)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(.white)
            }

            HStack(alignment: .top, spacing: 12) {
                Text(model.statusLine.isEmpty ? "Working…" : model.statusLine)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let startedAt = model.startedAt {
                    TimelineView(.periodic(from: startedAt, by: 1)) { context in
                        Text(formatElapsed(since: startedAt, now: context.date))
                            .font(.system(size: 12, design: .monospaced).monospacedDigit())
                            .foregroundStyle(Theme.muted)
                    }
                }
            }

            HStack {
                Text("Cove runs Lume locally with telemetry disabled.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.muted.opacity(0.85))
                Spacer()
                Button(model.isCancelling ? "Cancelling…" : "Cancel") {
                    model.cancelCreation()
                }
                .buttonStyle(OnboardingButtonStyle(.destructive))
                .disabled(model.isCancelling)
            }
        }
        .padding(18)
        .background(Self.cardBackground, in: shape)
        .overlay { shape.strokeBorder(Theme.controlBorder, lineWidth: 1) }
    }

    private func completedContent(id: VMID) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.surfaceRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Theme.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.createdSpecRequiresInstallerMount ? "Blank Linux disk created" : "\(id.name) is ready")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(model.createdSpecRequiresInstallerMount
                         ? "Mount a Linux ARM64 installer ISO on first boot to install an OS:"
                         : "Your sandbox is initialized and ready to start natively in Cove.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
            }

            if model.createdSpecRequiresInstallerMount {
                Text(model.linuxInstallerMountCommand(for: id))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Theme.value)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Theme.controlBorder, lineWidth: 1)
                    }

                HStack(spacing: 10) {
                    Button {
                        model.copyLinuxMountCommand(for: id)
                    } label: {
                        Label(
                            model.copiedMountCommand ? "Copied" : "Copy Command",
                            systemImage: model.copiedMountCommand ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .buttonStyle(OnboardingButtonStyle(.secondary))

                    Spacer()

                    if let onClose {
                        Button("Done") {
                            onClose()
                        }
                        .buttonStyle(OnboardingButtonStyle(.primary))
                    }
                }
            } else {
                HStack(spacing: 10) {
                    if !model.canStartCreatedBox {
                        Text("Waiting for current VM action to finish…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if let onClose {
                        Button("Done") {
                            onClose()
                        }
                        .buttonStyle(OnboardingButtonStyle(.secondary))
                    }
                    Button {
                        if model.startAndOpenCreatedBox() {
                            onClose?()
                        }
                    } label: {
                        Label("Start & Open", systemImage: "play.fill")
                    }
                    .buttonStyle(OnboardingButtonStyle(.primary))
                    .disabled(!model.canStartCreatedBox)
                }
            }
        }
        .padding(18)
        .background(Self.cardBackground, in: shape)
        .overlay { shape.strokeBorder(Theme.green.opacity(0.35), lineWidth: 1) }
    }

    private func failedContent(message: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.surfaceRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Theme.amber)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Couldn’t Create Sandbox")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(message)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.label)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 10) {
                Spacer()
                Button("Edit Settings") {
                    model.resetAfterError()
                }
                .buttonStyle(OnboardingButtonStyle(.secondary))

                Button("Try Again") {
                    model.resetAfterError()
                    model.createSandbox()
                }
                .buttonStyle(OnboardingButtonStyle(.primaryCompact))
                .disabled(!model.lumeStatus.isReady)
            }
        }
        .padding(18)
        .background(Self.cardBackground, in: shape)
        .overlay { shape.strokeBorder(Theme.amber.opacity(0.35), lineWidth: 1) }
    }

    private var hasNameError: Bool {
        switch model.validationError {
        case .emptyName, .invalidName, .duplicateName: true
        default: false
        }
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Theme.muted)
    }

    private func formatElapsed(since start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        let minutes = seconds / 60
        let remainder = seconds % 60
        return String(format: "%d:%02d", minutes, remainder)
    }
}

/// Compact dark empty-state card designed for `IslandDetail` and `MenuBarPopover` when no VMs exist.
struct EmptySandboxCard: View {
    let onCreate: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.previewRadius, style: .continuous)
        VStack(spacing: 10) {
            CoveAlcoveMark()
                .frame(width: 24, height: 24)
            VStack(spacing: 3) {
                Text("No Sandboxes Yet")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Create a local macOS or Linux VM to get started.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
            }
            Button(action: onCreate) {
                Label("Create Sandbox", systemImage: "plus")
            }
            .buttonStyle(OnboardingButtonStyle(.primaryCompact))
            .padding(.top, 2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.control, in: shape)
        .overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1).allowsHitTesting(false) }
        .preferredColorScheme(.dark)
    }
}

private struct OnboardingButtonStyle: ButtonStyle {
    enum Variant {
        case primary
        case primaryCompact
        case secondary
        case destructive
    }

    let variant: Variant

    init(_ variant: Variant) {
        self.variant = variant
    }

    func makeBody(configuration: Configuration) -> some View {
        Control(configuration: configuration, variant: variant)
    }

    private struct Control: View {
        let configuration: Configuration
        let variant: Variant
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            let isPrimary = variant == .primary || variant == .primaryCompact
            let hot = (hovered || configuration.isPressed) && enabled
            let height: CGFloat = variant == .primary ? 36 : 30
            let horizontalPad: CGFloat = variant == .primary ? 16 : 12
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

            let foreground: Color = switch variant {
            case .primary, .primaryCompact: .black
            case .secondary: Theme.label
            case .destructive: hot ? Theme.stopHover : Theme.label
            }

            let background: Color = if isPrimary {
                hot ? Theme.label : .white
            } else {
                hot ? Theme.controlHover : Theme.control
            }

            configuration.label
                .font(.system(size: variant == .primary ? 13 : 12, weight: isPrimary ? .semibold : .medium))
                .foregroundStyle(foreground)
                .padding(.horizontal, horizontalPad)
                .frame(height: height)
                .background(background, in: shape)
                .overlay {
                    if !isPrimary {
                        shape.strokeBorder(Theme.controlBorder, lineWidth: 1)
                    }
                }
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.45)
                .onHover { hovered = $0 }
        }
    }
}
