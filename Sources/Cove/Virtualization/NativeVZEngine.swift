import AppKit
import Virtualization

@MainActor
final class NativeVZEngine {
    private var sessions: [VMID: NativeVZSession] = [:]
    var onStopped: ((VMID, Error?) -> Void)?
    var onClipboardStatusChange: ((VMID, Bool) -> Void)?
    var hasGuests: Bool { !sessions.isEmpty }
    func contains(_ id: VMID) -> Bool { sessions[id] != nil }
    func sharedFolder(for id: VMID) -> VMSharedFolder? { sessions[id]?.sharedFolder }
    func isClipboardConnected(for id: VMID) -> Bool { sessions[id]?.isClipboardConnected == true }

    func start(_ id: VMID, directory: LumeVMDirectory, automaticDisplay: Bool,
               captureSystemKeys: Bool = false,
               sharedFolderGrant: VMSharedFolderGrant?) async throws {
        guard sessions[id] == nil else { return }
        let lease = try directory.acquire()
        let saved = try directory.readConfig()
        guard let resolution = saved.resolution else { throw NativeVMError.invalidConfig("display") }
        let clipboard = saved.os.lowercased() == "macos" ? NativeClipboard() : nil
        let sharedFolder = sharedFolderGrant?.folder(for: saved.macShareIdentity)
        let config = try Self.configuration(saved, directory: directory, resolution: resolution,
                                            clipboard: clipboard?.attachment, sharedFolder: sharedFolder)
        let machine = VZVirtualMachine(configuration: config)
        let session = NativeVZSession(machine: machine, lease: lease, directory: directory, title: id.name,
                                      resolution: resolution, automaticDisplay: automaticDisplay,
                                      captureSystemKeys: captureSystemKeys, clipboard: clipboard,
                                      sharedFolder: sharedFolder)
        sessions[id] = session
        session.onStopped = { [weak self, weak session] error in
            guard let self, let session, self.sessions[id] === session else { return }
            self.sessions[id] = nil
            self.onClipboardStatusChange?(id, false)
            self.onStopped?(id, error)
        }
        session.onClipboardStatusChange = { [weak self, weak session] connected in
            guard let self, let session, self.sessions[id] === session else { return }
            self.onClipboardStatusChange?(id, connected)
        }
        do {
            try session.publishLumeStatus()
            try await machine.startOnMainActor()
        } catch {
            session.finish(error: nil)
            throw error
        }
    }

    func stop(_ id: VMID, force: Bool = false, gracefulOnly: Bool = false) async throws {
        guard let session = sessions[id] else { return }
        try await session.stop(force: force, gracefulOnly: gracefulOnly)
    }

    func stopAll() async throws {
        for id in Array(sessions.keys) { try await stop(id) }
    }

    func setCaptureSystemKeys(_ enabled: Bool) {
        for session in sessions.values {
            session.viewer.setCaptureSystemKeys(enabled)
        }
    }

    func open(_ id: VMID) -> Bool {
        guard let session = sessions[id] else { return false }
        session.viewer.show()
        return true
    }

    func focusedVMID() -> VMID? {
        sessions.first(where: { $0.value.viewer.window.isKeyWindow && $0.value.viewer.window.isVisible })?.key
    }

    func typeClipboard(_ text: String, into id: VMID) -> Result<Void, ClipboardTypingError> {
        guard let session = sessions[id] else { return .failure(.vmNotRunning) }
        return session.viewer.typeClipboardText(text)
    }

    func makePreview(for id: VMID) -> VZVirtualMachineView? {
        guard let session = sessions[id] else { return nil }
        let view = NativePreviewView(frame: .zero)
        // Keep the main viewer as the only view that can resize the guest display.
        view.virtualMachine = session.machine
        return view
    }

    static func configuration(_ saved: LumeVMConfig, directory: LumeVMDirectory,
                              resolution: Resolution,
                              clipboard: VZSerialPortAttachment?, sharedFolder: VMSharedFolder?) throws -> VZVirtualMachineConfiguration {
        let config = VZVirtualMachineConfiguration()
        guard let count = saved.cpuCount, (VZVirtualMachineConfiguration.minimumAllowedCPUCount...VZVirtualMachineConfiguration.maximumAllowedCPUCount).contains(count) else {
            throw NativeVMError.invalidConfig("cpuCount")
        }
        guard let bytes = saved.memorySize, (VZVirtualMachineConfiguration.minimumAllowedMemorySize...VZVirtualMachineConfiguration.maximumAllowedMemorySize).contains(bytes) else {
            throw NativeVMError.invalidConfig("memorySize")
        }
        guard let address = saved.macAddress.flatMap(VZMACAddress.init(string:)) else {
            throw NativeVMError.invalidConfig("macAddress")
        }
        config.cpuCount = count
        config.memorySize = bytes
        let guest = saved.os.lowercased()
        switch guest {
        case "macos":
            guard let model = saved.hardwareModel.flatMap(VZMacHardwareModel.init(dataRepresentation:)), model.isSupported else {
                throw NativeVMError.invalidConfig("hardwareModel (unsupported on this Mac)")
            }
            guard let identifier = saved.machineIdentifier.flatMap(VZMacMachineIdentifier.init(dataRepresentation:)) else {
                throw NativeVMError.invalidConfig("machineIdentifier")
            }
            let platform = VZMacPlatformConfiguration()
            platform.hardwareModel = model
            platform.machineIdentifier = identifier
            platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: directory.nvram)
            config.platform = platform
            config.bootLoader = VZMacOSBootLoader()
            let graphics = VZMacGraphicsDeviceConfiguration()
            graphics.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: resolution.width,
                                                                  heightInPixels: resolution.height, pixelsPerInch: 254)]
            config.graphicsDevices = [graphics]
            if let sharedFolder {
                config.directorySharingDevices = [try sharedFolderDevice(sharedFolder)]
            }
        case "linux":
            let platform = VZGenericPlatformConfiguration()
            platform.isNestedVirtualizationEnabled = VZGenericPlatformConfiguration.isNestedVirtualizationSupported
            config.platform = platform
            let loader = VZEFIBootLoader()
            loader.variableStore = VZEFIVariableStore(url: directory.nvram)
            config.bootLoader = loader
            let graphics = VZVirtioGraphicsDeviceConfiguration()
            graphics.scanouts = [VZVirtioGraphicsScanoutConfiguration(widthInPixels: resolution.width,
                                                                     heightInPixels: resolution.height)]
            config.graphicsDevices = [graphics]
        default:
            throw NativeVMError.invalidConfig("os")
        }
        configureInput(in: config)
        let network = VZVirtioNetworkDeviceConfiguration()
        network.macAddress = address
        let mode = (saved.networkMode ?? "nat").lowercased()
        if mode == "nat" {
            network.attachment = VZNATNetworkDeviceAttachment()
        } else if mode == "bridged" || mode.hasPrefix("bridged:") {
            let identifier = mode == "bridged" ? "" : String(mode.dropFirst("bridged:".count))
            guard let interface = VZBridgedNetworkInterface.networkInterfaces.first(where: { identifier.isEmpty || $0.identifier == identifier }) else {
                throw NativeVMError.invalidConfig("networkMode (bridged interface unavailable)")
            }
            network.attachment = VZBridgedNetworkDeviceAttachment(interface: interface)
        } else {
            throw NativeVMError.invalidConfig("networkMode")
        }
        config.networkDevices = [network]
        let disk = try VZDiskImageStorageDeviceAttachment(url: directory.disk, readOnly: false,
                                                          cachingMode: guest == "linux" ? .cached : .automatic,
                                                          synchronizationMode: .fsync)
        config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: disk)]
        config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        config.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]
        let sound = VZVirtioSoundDeviceConfiguration()
        let output = VZVirtioSoundDeviceOutputStreamConfiguration()
        output.sink = VZHostAudioOutputStreamSink()
        // Host microphone passthrough would require a privacy prompt.
        sound.streams = [output]
        config.audioDevices = [sound]
        if let clipboard, guest == "macos" {
            // The legacy single-port device exposes the unprivileged /dev/cu.virtio callout.
            let serial = VZVirtioConsoleDeviceSerialPortConfiguration()
            serial.attachment = clipboard
            config.serialPorts = [serial]
        } else if guest == "linux" {
            let console = VZVirtioConsoleDeviceConfiguration()
            let port = VZVirtioConsolePortConfiguration()
            port.name = VZSpiceAgentPortAttachment.spiceAgentPortName
            let spice = VZSpiceAgentPortAttachment()
            spice.sharesClipboard = true
            port.attachment = spice
            console.ports[0] = port
            config.consoleDevices = [console]
        }
        try config.validate()
        return config
    }

    static func sharedFolderDevice(_ folder: VMSharedFolder) throws -> VZVirtioFileSystemDeviceConfiguration {
        try folder.checkAvailable()
        let device = VZVirtioFileSystemDeviceConfiguration(tag: VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag)
        let directory = VZSharedDirectory(url: folder.url, readOnly: folder.readOnly)
        device.share = VZSingleDirectoryShare(directory: directory)
        return device
    }

    static func configureInput(in config: VZVirtualMachineConfiguration) {
        if config.platform is VZMacPlatformConfiguration {
            config.keyboards = [VZMacKeyboardConfiguration(), VZUSBKeyboardConfiguration()]
            config.pointingDevices = [VZMacTrackpadConfiguration()]
        } else {
            config.keyboards = [VZUSBKeyboardConfiguration()]
            config.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]
        }
    }
}

@MainActor
private final class NativePreviewView: VZVirtualMachineView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class NativeVZSession: NSObject, VZVirtualMachineDelegate {
    let machine: VZVirtualMachine
    let viewer: NativeVMWindow
    let sharedFolder: VMSharedFolder?
    private let clipboard: NativeClipboard?
    private var lease: VMDiskLease?
    private let directory: LumeVMDirectory
    private var marker: Data?
    private var gracefulWait: Task<Void, Never>?
    var onStopped: ((Error?) -> Void)?
    var onClipboardStatusChange: ((Bool) -> Void)?
    var isClipboardConnected: Bool { clipboard?.isConnected == true }

    init(machine: VZVirtualMachine, lease: VMDiskLease, directory: LumeVMDirectory, title: String,
         resolution: Resolution, automaticDisplay: Bool, captureSystemKeys: Bool,
         clipboard: NativeClipboard?, sharedFolder: VMSharedFolder?) {
        self.machine = machine
        self.lease = lease
        self.directory = directory
        self.clipboard = clipboard
        self.sharedFolder = sharedFolder
        viewer = NativeVMWindow(title: title, machine: machine, resolution: resolution,
                                automaticDisplay: automaticDisplay, captureSystemKeys: captureSystemKeys)
        super.init()
        viewer.onKeyChange = { [weak clipboard] in clipboard?.setFocused($0) }
        clipboard?.onStatusChange = { [weak self] connected in
            self?.onClipboardStatusChange?(connected)
        }
        machine.delegate = self
    }

    func publishLumeStatus() throws {
        struct Session: Encodable {
            let vncEnabled = false
            let pid = getpid()
            let startedAt = Date.now.timeIntervalSince1970
        }
        // Lume can observe the native run, but never signal Cove as a Lume run owner.
        let data = try JSONEncoder().encode(Session())
        try data.write(to: directory.session, options: .atomic)
        marker = data
    }

    func stop(force: Bool, gracefulOnly: Bool) async throws {
        if !force, machine.canRequestStop, (try? machine.requestStop()) != nil {
            let wait = Task<Void, Never> { _ = try? await Task.sleep(for: .seconds(15)) }
            gracefulWait = wait
            await wait.value
            gracefulWait = nil
        }
        if gracefulOnly {
            guard lease == nil, machine.state == .stopped else { throw NativeVMError.gracefulShutdownFailed }
            return
        }
        guard lease != nil else { return } // Delegate observed a guest-initiated shutdown.
        if machine.canStop { try await machine.stopOnMainActor() }
        switch machine.state {
        case .stopped, .error: finish(error: nil)
        default: throw NativeVMError.cannotStop
        }
    }

    nonisolated func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        MainActor.assumeIsolated { finish(error: nil) }
    }

    nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: any Error) {
        MainActor.assumeIsolated { finish(error: error) }
    }

    func finish(error: Error?) {
        guard lease != nil else { return }
        gracefulWait?.cancel()
        viewer.close()
        clipboard?.stop()
        machine.delegate = nil
        if let marker, (try? Data(contentsOf: directory.session)) == marker {
            try? FileManager.default.removeItem(at: directory.session)
        }
        lease = nil
        onStopped?(error)
    }
}

@MainActor
private extension VZVirtualMachine {
    // Bridges completion-handler APIs directly on the main queue so Swift 6.1 strict
    // concurrency never sends a non-Sendable VZVirtualMachine to nonisolated async thunks.
    func startOnMainActor() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            start(completionHandler: { result in
                continuation.resume(with: result)
            })
        }
    }

    func stopOnMainActor() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            stop(completionHandler: { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }
}
