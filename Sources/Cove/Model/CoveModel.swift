import AppKit
import Observation
import Virtualization

struct PollingPolicy {
    enum Source { case system, display }
    private var sleeping: Set<Source> = []
    var isAwake: Bool { sleeping.isEmpty }

    mutating func setSleeping(_ asleep: Bool, source: Source) {
        if asleep { sleeping.insert(source) } else { sleeping.remove(source) }
    }

    func interval(for status: VMStatus) -> DispatchTimeInterval? {
        guard isAwake else { return nil }
        return .seconds(status.canOpen || status.isBusy ? 10 : 30)
    }
}

enum IslandPreference {
    case visibility, privacy, calibration
}

@MainActor @Observable
final class CoveModel {
    private let defaults: UserDefaults
    private let store: NativeVMStore
    @ObservationIgnored private let engine = NativeVZEngine()
    @ObservationIgnored private var pollTimer: DispatchSourceTimer?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    private var pollingPolicy = PollingPolicy()
    private var opening = false
    private var quitting = false
    private var localGuests: [VMID: Date] = [:]
    private var connectedClipboards: Set<VMID> = []
    private(set) var vms: [VM] = []
    private(set) var listError: String?
    private(set) var actionError: String?
    private(set) var isLoading = true
    private(set) var operation: VMAction?

    var selectedID: VMID? {
        didSet {
            if selectedID != oldValue { actionError = nil }
            defaults.set(selectedID?.name, forKey: "vmName")
        }
    }
    @ObservationIgnored var onIslandPreferenceChange: ((IslandPreference) -> Void)?
    var showIsland: Bool {
        didSet {
            guard showIsland != oldValue else { return }
            defaults.set(showIsland, forKey: "showIsland")
            onIslandPreferenceChange?(.visibility)
        }
    }
    var autoHideForCapture: Bool {
        didSet {
            guard autoHideForCapture != oldValue else { return }
            defaults.set(autoHideForCapture, forKey: "islandAutoHideOptIn")
            onIslandPreferenceChange?(.privacy)
        }
    }
    var captureSystemKeys: Bool {
        didSet {
            guard captureSystemKeys != oldValue else { return }
            defaults.set(captureSystemKeys, forKey: "captureSystemKeys")
            engine.setCaptureSystemKeys(captureSystemKeys)
        }
    }
    var calibration: IslandCalibration {
        didSet {
            guard calibration != oldValue else { return }
            defaults.set(calibration.style.rawValue, forKey: "islandStyle")
            defaults.set(calibration.x, forKey: "islandX")
            defaults.set(calibration.y, forKey: "islandY")
            defaults.set(calibration.width, forKey: "islandWidth")
            onIslandPreferenceChange?(.calibration)
        }
    }
    private var automaticDisplays: [String: Bool] {
        didSet { defaults.set(automaticDisplays, forKey: "automaticVMDisplays") }
    }
    private var pendingConfig: [String: VMConfigChanges] {
        didSet { defaults.set(try? JSONEncoder().encode(pendingConfig), forKey: "pendingVMConfig") }
    }
    private var sharedFolders: [String: VMSharedFolderGrant] {
        didSet { defaults.set(try? JSONEncoder().encode(sharedFolders), forKey: "vmSharedFolders") }
    }

    init(defaults: UserDefaults = .standard, store: NativeVMStore = .init()) {
        self.defaults = defaults
        self.store = store
        selectedID = defaults.string(forKey: "vmName").map(VMID.init(name:))
        showIsland = defaults.object(forKey: "showIsland") == nil || defaults.bool(forKey: "showIsland")
        autoHideForCapture = defaults.bool(forKey: "islandAutoHideOptIn")
        captureSystemKeys = defaults.bool(forKey: "captureSystemKeys")
        calibration = IslandCalibration(
            style: defaults.string(forKey: "islandStyle").flatMap(IslandStyle.init(rawValue:)) ?? .automatic,
            x: defaults.integer(forKey: "islandX"), y: defaults.integer(forKey: "islandY"),
            width: defaults.integer(forKey: "islandWidth"))
        automaticDisplays = defaults.dictionary(forKey: "automaticVMDisplays") as? [String: Bool] ?? [:]
        pendingConfig = defaults.data(forKey: "pendingVMConfig").flatMap {
            try? JSONDecoder().decode([String: VMConfigChanges].self, from: $0)
        } ?? [:]
        sharedFolders = defaults.data(forKey: "vmSharedFolders").flatMap {
            try? JSONDecoder().decode([String: VMSharedFolderGrant].self, from: $0)
        } ?? [:]
        engine.onStopped = { [weak self] id, error in
            guard let self else { return }
            localGuests[id] = nil
            connectedClipboards.remove(id)
            if selectedID == id, let error { actionError = error.localizedDescription }
            Task { await refresh() }
        }
        engine.onClipboardStatusChange = { [weak self] id, connected in
            guard let self else { return }
            if connected {
                connectedClipboards.insert(id)
            } else {
                connectedClipboards.remove(id)
            }
        }
    }

    var selected: VM? { vms.first { $0.id == selectedID } }
    var status: VMStatus {
        switch operation {
        case .start: return .starting
        case .stop, .forceStop, .restart: return .stopping
        default: break
        }
        if let selectedID, localGuests[selectedID] != nil { return .running }
        return listError == nil ? selected?.status ?? .unknown : .unknown
    }
    var runningSince: Date? { selectedID.flatMap { localGuests[$0] } }
    var isBusy: Bool { operation != nil || opening || quitting }
    var hasGuests: Bool { engine.hasGuests }
    var hasNoVMs: Bool { !isLoading && listError == nil && vms.isEmpty }
    var storageRoot: URL { store.root }
    var isAwake: Bool { pollingPolicy.isAwake }
    var previewVM: VMID? { isAwake && status == .running ? selectedID : nil }
    var pendingSettings: VMConfigChanges { selectedID.flatMap { pendingConfig[$0.name] } ?? VMConfigChanges() }
    var canEditSettings: Bool { !isBusy && (status == .stopped || status.canOpen) }

    func clipboardSyncStatus(for vm: VM) -> ClipboardSyncStatus {
        guard vm.supportsClipboardSync else { return .unavailable }
        guard localGuests[vm.id] != nil else { return .stopped }
        return connectedClipboards.contains(vm.id) ? .connected : .notInstalled
    }

    func discoveredIP(for vm: VM) -> String? {
        guard let mac = vm.macAddress else { return nil }
        return DHCPLeaseLookup.discoverIP(forMAC: mac)
    }

    @discardableResult
    func typeClipboardIntoFocusedVM(
        board: NSPasteboard = .general,
        onSuccess: (() -> Void)? = nil
    ) -> Bool {
        guard !isBusy, let id = engine.focusedVMID() else {
            actionError = ClipboardTypingError.vmNotRunning.localizedDescription
            return false
        }
        actionError = nil
        let text = board.string(forType: .string) ?? ""
        switch engine.typeClipboard(text, into: id) {
        case .success:
            onSuccess?()
            return true
        case .failure(let error):
            actionError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func typeClipboardIntoSelectedVM(
        board: NSPasteboard = .general,
        onSuccess: (() -> Void)? = nil
    ) -> Bool {
        guard !isBusy, status == .running, let id = selectedID else {
            actionError = ClipboardTypingError.vmNotRunning.localizedDescription
            return false
        }
        actionError = nil
        let text = board.string(forType: .string) ?? ""
        switch engine.typeClipboard(text, into: id) {
        case .success:
            onSuccess?()
            return true
        case .failure(let error):
            actionError = error.localizedDescription
            return false
        }
    }

    func sharedFolder(for vm: VM) -> VMSharedFolder? { sharedFolders[vm.id.name]?.folder(for: vm.macShareIdentity) }

    func setSharedFolder(_ folder: VMSharedFolder?, for vm: VM) {
        guard let identity = vm.macShareIdentity else { return }
        actionError = nil
        sharedFolders[vm.id.name] = folder.map { VMSharedFolderGrant(guestIdentity: identity, folder: $0) }
    }

    func sharedFolderNeedsRestart(for vm: VM) -> Bool {
        vm.supportsSharedFolder && status == .running && sharedFolder(for: vm) != engine.sharedFolder(for: vm.id)
    }

    func displaySetting(for vm: VM) -> VMDisplaySetting? {
        if let pending = pendingConfig[vm.id.name]?.display { return pending }
        guard let display = vm.display, let resolution = Resolution(display) else { return nil }
        return VMDisplaySetting(resolution: resolution, isAutomatic: automaticDisplays[vm.id.name] ?? true)
    }

    func saveSettings(_ edits: VMConfigChanges) -> Bool {
        guard canEditSettings, let id = selected?.id, !edits.isEmpty else { return false }
        actionError = nil
        let changes = pendingSettings.merging(edits)
        do {
            if status.canOpen {
                pendingConfig[id.name] = changes
            } else {
                let saved = try persist(changes, for: id, in: store.directory(for: id))
                if let index = vms.firstIndex(where: { $0.id == id }) {
                    vms[index] = updatedVM(vms[index], from: saved)
                }
                Task {
                    if refreshTask != nil { await refresh() }
                    await refresh()
                }
            }
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    private func persist(_ changes: VMConfigChanges, for id: VMID, in directory: LumeVMDirectory) throws -> LumeVMConfig {
        let saved = try directory.updateConfig(changes)
        if let display = changes.display {
            automaticDisplays[id.name] = display.isAutomatic
        }
        if pendingConfig[id.name] != nil { pendingConfig[id.name] = nil }
        return saved
    }

    private func updatedVM(_ vm: VM, from saved: LumeVMConfig) -> VM {
        VM(id: vm.id, status: vm.status, macShareIdentity: saved.macShareIdentity,
           macAddress: saved.macAddress ?? vm.macAddress,
           cores: saved.cpuCount, memoryBytes: saved.memorySize, display: saved.display)
    }

    func makePreview(for id: VMID) -> VZVirtualMachineView? { engine.makePreview(for: id) }

    func startPolling() {
        guard pollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.poll() } }
        pollTimer = timer
        timer.activate()
        poll()
    }

    func stopPolling() {
        pollTimer?.cancel()
        pollTimer = nil
        refreshTask?.cancel()
    }

    func setSleeping(_ asleep: Bool, source: PollingPolicy.Source) {
        let wasAwake = isAwake
        pollingPolicy.setSleeping(asleep, source: source)
        guard wasAwake != isAwake else { return }
        if isAwake { poll() }
        else { pollTimer?.schedule(deadline: .distantFuture) }
    }

    private func poll() {
        guard isAwake else { return }
        Task {
            await refresh()
            if let interval = pollingPolicy.interval(for: status) {
                pollTimer?.schedule(deadline: .now() + interval, leeway: .seconds(3))
            }
        }
    }

    func refresh() async {
        if let current = refreshTask {
            await current.value
            return
        }
        let task = Task {
            defer { refreshTask = nil }
            let result = await Task.detached(priority: .utility) { [store] in try store.list() }.result
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let rows):
                // A scan sees Cove’s config lock too. The VM delegate owns local lifecycle.
                let next = rows.map { vm in
                    var vm = vm
                    if localGuests[vm.id] != nil { vm.status = .running }
                    if vm.status == .stopped, let changes = pendingConfig[vm.id.name] {
                        do {
                            let saved = try persist(changes, for: vm.id, in: store.directory(for: vm.id))
                            return updatedVM(vm, from: saved)
                        } catch NativeVMError.locked {
                            vm.status = .external
                        } catch {
                            if selectedID == vm.id { actionError = error.localizedDescription }
                        }
                    }
                    return vm
                }
                if vms != next { vms = next }
                if next.isEmpty {
                    if localGuests.isEmpty && selectedID != nil {
                        selectedID = nil
                    }
                } else if selected == nil {
                    let running = next.first { $0.status.canOpen }
                    selectedID = (running ?? next[0]).id
                }
                if listError != nil { listError = nil }
            case .failure(let error):
                let message = error.localizedDescription
                if listError != message { listError = message }
            }
            if isLoading { isLoading = false }
        }
        refreshTask = task
        await task.value
    }

    /// Refreshes the VM list, selects the given VM, and starts or focuses it.
    /// Returns `false` if another VM operation is currently in progress.
    @discardableResult
    func selectAndStart(_ id: VMID) -> Bool {
        guard !isBusy else { return false }
        selectedID = id
        Task {
            if refreshTask != nil { await refresh() }
            await refresh()
            guard selectedID == id, !isBusy else { return }
            if status.canStart {
                act(.start)
            } else if status.canOpen {
                openDesktop()
            }
        }
        return true
    }

    func act(_ action: VMAction) {
        guard !isBusy, let id = selected?.id else { return }
        let previous = status
        switch action {
        case .start, .snapshot: guard previous == .stopped else { return }
        case .stop: guard previous.canOpen else { return }
        case .forceStop, .restart: guard previous == .running else { return }
        }
        actionError = nil
        operation = action
        Task {
            do {
                let directory = try store.directory(for: id)
                switch action {
                case .start:
                    try await start(id, in: directory)
                case .restart:
                    try await engine.stop(id, gracefulOnly: true)
                    operation = .start
                    try await start(id, in: directory)
                case .stop where previous == .external:
                    try await LumeService.perform(.stop, on: id, directory: directory)
                case .stop, .forceStop:
                    try await engine.stop(id, force: action == .forceStop)
                case .snapshot:
                    let name = VMAction.snapshotName(for: id, at: .now)
                    try await Task.detached(priority: .utility) { try directory.snapshot(named: name) }.value
                }
            } catch {
                if selectedID == id { actionError = error.localizedDescription }
            }
            // Refresh again after a mutation if a scan started before it completed.
            if refreshTask != nil { await refresh() }
            await refresh()
            operation = nil
        }
    }

    private func start(_ id: VMID, in directory: LumeVMDirectory) async throws {
        if let pending = pendingConfig[id.name] { _ = try persist(pending, for: id, in: directory) }
        try await engine.start(id, directory: directory, automaticDisplay: automaticDisplays[id.name] ?? true,
                               captureSystemKeys: captureSystemKeys,
                               sharedFolderGrant: sharedFolders[id.name])
        if engine.contains(id) {
            localGuests[id] = .now
            _ = engine.open(id)
        }
    }

    func stopAll() async throws {
        quitting = true
        defer { quitting = false }
        try await engine.stopAll()
    }
    func recordError(_ error: Error) { actionError = error.localizedDescription }

    func openDesktop(onSuccess: (() -> Void)? = nil) {
        guard !isBusy, status.canOpen, let id = selectedID else { return }
        if engine.open(id) { onSuccess?(); return }
        actionError = nil
        opening = true
        Task {
            defer { opening = false }
            do {
                try await LumeService.perform(.attach, on: id, directory: store.directory(for: id))
                onSuccess?()
            } catch {
                if selectedID == id { actionError = error.localizedDescription }
            }
        }
    }
}
