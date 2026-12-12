import AppKit
import Foundation
import Observation

@MainActor @Observable
final class InitialBoxModel {
    enum Phase: Equatable {
        case setup
        case creating
        case completed(VMID)
        case failed(String)
    }

    static let unattendedOptions: [(id: String, label: String)] = [
        ("", "Interactive Setup"),
        ("sequoia", "macOS Sequoia (Unattended)"),
        ("tahoe", "macOS Tahoe (Unattended)"),
    ]

    @ObservationIgnored private let detector: any LumeCLIDetecting
    @ObservationIgnored private let runner: any LumeProvisioningRunning
    @ObservationIgnored private let existingNamesProvider: @MainActor () -> [String]
    @ObservationIgnored private let canStartCreatedBoxCheck: @MainActor () -> Bool
    @ObservationIgnored private let copyAction: @MainActor (String) -> Void
    @ObservationIgnored private let openTerminalAction: @MainActor () -> Void
    @ObservationIgnored private let storageRoot: URL
    @ObservationIgnored private let defaultDisplay: Resolution
    @ObservationIgnored private let hasExistingBoxesFlag: Bool
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var copiedResetTask: Task<Void, Never>?

    let limits: VMResourceLimits
    @ObservationIgnored var onBoxCreated: (@MainActor (VMID) -> Void)?
    @ObservationIgnored var onStartAndOpen: (@MainActor (VMID) -> Void)?

    private(set) var lumeStatus: LumeCLIStatus = .checking
    private(set) var phase: Phase = .setup
    private(set) var progress: Double?
    private(set) var statusLine: String = ""
    private(set) var startedAt: Date?
    private(set) var copiedInstallCommand = false
    private(set) var copiedMountCommand = false
    private(set) var isCancelling = false
    private(set) var createdVMID: VMID?
    private(set) var createdSpecRequiresInstallerMount = false

    @ObservationIgnored private var isSyncingDefaultDisk = false
    @ObservationIgnored private var hasUserEditedDisk = false

    var name: String = "sandbox-1"
    var os: InitialBoxOS = .macOS {
        didSet {
            guard os != oldValue else { return }
            let belowNewMinimum = parsedDiskGB.map { $0 < os.minimumDiskGB } ?? false
            if !hasUserEditedDisk || belowNewMinimum {
                isSyncingDefaultDisk = true
                diskGBText = "\(os.defaultDiskGB)"
                isSyncingDefaultDisk = false
            }
            if imageReference == oldValue.defaultImageReference || imageReference.trimmingCharacters(in: .whitespaces).isEmpty {
                imageReference = os.defaultImageReference
            }
            if os != .macOS {
                unattendedPreset = nil
            }
        }
    }
    var modeKind: InitialBoxModeKind = .createFresh
    var imageReference: String = InitialBoxOS.macOS.defaultImageReference
    var cpuCount: Int
    var memoryGB: Int
    var diskGBText: String = "\(InitialBoxOS.macOS.defaultDiskGB)" {
        didSet {
            if !isSyncingDefaultDisk {
                hasUserEditedDisk = true
            }
        }
    }
    var unattendedPreset: String?

    init(
        detector: any LumeCLIDetecting = LumeCLIDetector(),
        runner: any LumeProvisioningRunning = LumeProvisioningRunner(),
        initialLumeStatus: LumeCLIStatus = .checking,
        existingNames: @escaping @MainActor () -> [String] = { [] },
        limits: VMResourceLimits = .host,
        storageRoot: URL = NativeVMStore().root,
        defaultDisplay: Resolution = InitialBoxSpec.defaultDisplay,
        hasExistingBoxes: Bool = false,
        canStartCreatedBox: @escaping @MainActor () -> Bool = { true },
        copyToPasteboard: @escaping @MainActor (String) -> Void = { text in
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        },
        openTerminal: @escaping @MainActor () -> Void = {
            let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.openApplication(at: terminalURL, configuration: NSWorkspace.OpenConfiguration())
        },
        onBoxCreated: (@MainActor (VMID) -> Void)? = nil,
        onStartAndOpen: (@MainActor (VMID) -> Void)? = nil
    ) {
        self.detector = detector
        self.runner = runner
        self.lumeStatus = initialLumeStatus
        self.existingNamesProvider = existingNames
        self.limits = limits
        let balanced = limits.allocation(for: .balanced)
        self.cpuCount = balanced?.cores ?? limits.cores.lowerBound
        self.memoryGB = balanced?.memoryGB ?? limits.memoryGB.first ?? 4
        self.storageRoot = storageRoot
        self.defaultDisplay = defaultDisplay
        self.hasExistingBoxesFlag = hasExistingBoxes
        self.canStartCreatedBoxCheck = canStartCreatedBox
        self.copyAction = copyToPasteboard
        self.openTerminalAction = openTerminal
        self.onBoxCreated = onBoxCreated
        self.onStartAndOpen = onStartAndOpen
    }

    var isFirstBox: Bool {
        !hasExistingBoxesFlag && existingNamesProvider().isEmpty
    }

    var windowTitle: String {
        isFirstBox ? "Create Your First Sandbox" : "Create Sandbox"
    }

    var currentMode: InitialBoxMode {
        switch modeKind {
        case .createFresh: .createFresh
        case .pullImage: .pullImage(reference: imageReference)
        }
    }

    var parsedDiskGB: Int? {
        InitialBoxSpec.parseDiskGB(diskGBText)
    }

    var diskGB: Int {
        get { parsedDiskGB ?? os.defaultDiskGB }
        set { diskGBText = "\(newValue)" }
    }

    /// Nearest index into `limits.memoryGB` for binding the native RAM slider cleanly.
    var memorySliderIndex: Int {
        get {
            guard !limits.memoryGB.isEmpty else { return 0 }
            if let exact = limits.memoryGB.firstIndex(of: memoryGB) {
                return exact
            }
            return limits.memoryGB.enumerated()
                .min(by: { abs($0.element - memoryGB) < abs($1.element - memoryGB) })?.offset ?? 0
        }
        set {
            guard !limits.memoryGB.isEmpty else { return }
            let clamped = min(max(newValue, 0), limits.memoryGB.count - 1)
            memoryGB = limits.memoryGB[clamped]
        }
    }

    var spec: InitialBoxSpec {
        InitialBoxSpec(
            name: name,
            os: os,
            mode: currentMode,
            cpuCount: cpuCount,
            memoryGB: memoryGB,
            diskGB: parsedDiskGB ?? 0,
            limits: limits,
            display: defaultDisplay,
            unattendedPreset: os == .macOS ? unattendedPreset : nil
        )
    }

    var validationError: InitialBoxValidationError? {
        if modeKind == .createFresh, parsedDiskGB == nil {
            // Let name/duplicate errors take precedence if the name itself is invalid.
            let candidate = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.isEmpty { return .emptyName }
            if !VMID.validName(candidate) || candidate.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
                return .invalidName
            }
            if existingNamesProvider().contains(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame }) {
                return .duplicateName(candidate)
            }
            return .invalidDiskSize(minimumGB: os.minimumDiskGB, maximumGB: InitialBoxSpec.maximumDiskGB)
        }
        return spec.validate(existingNames: Set(existingNamesProvider()), limits: limits)
    }

    var diskValidationMessage: String? {
        guard modeKind == .createFresh else { return nil }
        switch validationError {
        case .invalidDiskSize, .diskTooSmall, .diskTooLarge:
            return validationError?.localizedDescription
        default:
            return nil
        }
    }

    var isCreating: Bool { phase == .creating }

    var canCreate: Bool {
        lumeStatus.isReady && phase == .setup && activeTask == nil && !isCancelling && validationError == nil
    }

    var canStartCreatedBox: Bool {
        createdVMID != nil && !createdSpecRequiresInstallerMount && canStartCreatedBoxCheck()
    }

    func linuxInstallerMountCommand(for id: VMID) -> String {
        "lume run \(id.name) --mount /path/to/linux-arm64.iso"
    }

    func copyLinuxMountCommand(for id: VMID) {
        copyAction(linuxInstallerMountCommand(for: id))
        copiedMountCommand = true
        copiedResetTask?.cancel()
        copiedResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.copiedMountCommand = false
        }
    }

    var storagePreviewPath: String {
        let clean = spec.normalizedName
        let leaf = clean.isEmpty ? "sandbox-1" : clean
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let rootPath = storageRoot.path
        if rootPath.hasPrefix(home) {
            return "~\(rootPath.dropFirst(home.count))/\(leaf)"
        }
        return "\(rootPath)/\(leaf)"
    }

    func checkLume() async {
        lumeStatus = .checking
        lumeStatus = await detector.detect()
    }

    func copyInstallCommand() {
        copyAction(LumeCLIDetector.installCommand)
        copiedInstallCommand = true
        copiedResetTask?.cancel()
        copiedResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.copiedInstallCommand = false
        }
    }

    func openTerminalApp() {
        openTerminalAction()
    }

    func createSandbox() {
        guard activeTask == nil, !isCancelling else { return }
        activeTask = Task { [weak self] in
            await self?.runCreation()
        }
    }

    func runCreation() async {
        defer {
            activeTask = nil
            isCancelling = false
        }
        guard case .ready(let executable, _) = lumeStatus else {
            switch lumeStatus {
            case .incompatible(let version):
                phase = .failed(LumeProvisioningError.incompatibleLume(version).localizedDescription)
            default:
                phase = .failed(LumeProvisioningError.missingLume.localizedDescription)
            }
            return
        }
        if let issue = validationError {
            phase = .failed(issue.localizedDescription)
            return
        }
        let currentSpec = spec
        let arguments: [String]
        do {
            arguments = try LumeProvisioningCommand.arguments(
                for: currentSpec,
                limits: limits,
                storageRoot: storageRoot
            )
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }

        let targetID = VMID(name: currentSpec.normalizedName)
        phase = .creating
        progress = nil
        startedAt = .now
        statusLine = currentSpec.mode.isPullImage
            ? "Pulling image for \(targetID.name)…"
            : "Preparing \(currentSpec.os.rawValue) sandbox \(targetID.name)…"

        do {
            try await runner.run(executable: executable, arguments: arguments) { [weak self] update in
                Task { @MainActor [weak self] in
                    self?.applyProgress(update)
                }
            }
            guard !Task.isCancelled, !isCancelling else {
                resetToSetup()
                return
            }
            progress = 1.0
            createdSpecRequiresInstallerMount = currentSpec.requiresInstallerMount
            statusLine = currentSpec.requiresInstallerMount ? "Blank Linux disk created." : "Sandbox ready."
            createdVMID = targetID
            phase = .completed(targetID)
            onBoxCreated?(targetID)
        } catch is CancellationError {
            resetToSetup()
        } catch LumeProvisioningError.cancelled {
            resetToSetup()
        } catch {
            if isCancelling {
                resetToSetup()
            } else {
                phase = .failed(error.localizedDescription)
                startedAt = nil
            }
        }
    }

    func cancelCreation() {
        guard phase == .creating else { return }
        isCancelling = true
        statusLine = "Cancelling…"
        if let activeTask {
            activeTask.cancel()
        } else {
            resetToSetup()
            isCancelling = false
        }
    }

    func resetAfterError() {
        resetToSetup()
    }

    func selectUniqueDefaultName() {
        let existing = Set(existingNamesProvider().map { $0.lowercased() })
        guard existing.contains(name.lowercased()) else { return }
        for index in 2...999 {
            let candidate = "sandbox-\(index)"
            if !existing.contains(candidate) {
                name = candidate
                return
            }
        }
    }

    @discardableResult
    func startAndOpenCreatedBox() -> Bool {
        guard canStartCreatedBox, let id = createdVMID else { return false }
        onStartAndOpen?(id)
        return true
    }

    private func applyProgress(_ update: LumeProgressUpdate) {
        guard phase == .creating, !isCancelling else { return }
        if let fraction = update.fraction {
            progress = fraction
        }
        if let label = update.phase, !label.isEmpty {
            statusLine = label
        }
    }

    private func resetToSetup() {
        phase = .setup
        progress = nil
        statusLine = ""
        startedAt = nil
        createdSpecRequiresInstallerMount = false
    }
}
