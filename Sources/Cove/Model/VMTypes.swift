import Foundation

enum VMStatus: String, Sendable {
    case running = "Running", stopped = "Stopped", starting = "Starting", stopping = "Stopping"
    case external = "Running in Lume", suspended = "Suspended in Lume", provisioning = "Preparing", unknown = "Unavailable"

    var canStart: Bool { self == .stopped }
    var isBusy: Bool { self == .starting || self == .stopping || self == .provisioning }
    var canOpen: Bool { self == .running || self == .external }
}

struct VMID: Hashable, Sendable {
    let name: String

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && !name.hasPrefix(".")
            && !name.contains(where: { $0 == "/" || $0 == "\\" || $0 == ":" })
            && name.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

enum ClipboardSyncStatus: Equatable, Sendable {
    case connected
    case notInstalled
    case stopped
    case unavailable
}

struct VM: Identifiable, Equatable, Sendable {
    let id: VMID
    var status: VMStatus
    let macShareIdentity: Data?
    let macAddress: String?
    let cores: Int?
    let memoryBytes: UInt64?
    let display: String?

    init(
        id: VMID,
        status: VMStatus,
        macShareIdentity: Data?,
        macAddress: String? = nil,
        cores: Int?,
        memoryBytes: UInt64?,
        display: String?
    ) {
        self.id = id
        self.status = status
        self.macShareIdentity = macShareIdentity
        self.macAddress = macAddress
        self.cores = cores
        self.memoryBytes = memoryBytes
        self.display = display
    }

    var supportsSharedFolder: Bool { macShareIdentity != nil }
    var supportsClipboardSync: Bool { macShareIdentity != nil }
}

struct Resolution: Codable, Equatable, Sendable, CustomStringConvertible {
    let width: Int
    let height: Int

    init?(_ width: Int, _ height: Int) {
        guard (1...8192).contains(width), (1...8192).contains(height) else { return nil }
        self.width = width
        self.height = height
    }

    init?(_ string: String) {
        let parts = string.split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]) else { return nil }
        self.init(width, height)
    }

    var description: String { "\(width)x\(height)" }
}

enum VMAction: Equatable, Sendable {
    case start, stop, forceStop, snapshot, restart

    static func snapshotName(for id: VMID, at date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp = formatter.string(from: date).replacingOccurrences(of: ":", with: "")
        return "\(id.name)-snapshot-\(stamp)"
    }
}

enum NativeVMError: LocalizedError, Equatable {
    case invalidName, invalidConfig(String), incomplete, locked, preparing, suspended, cannotStop, gracefulShutdownFailed
    case snapshotClone(POSIXErrorCode)
    case missingLume, incompatibleLume, command(String), timedOut(String)

    var errorDescription: String? {
        switch self {
        case .invalidName: "This name isn’t a valid Lume VM folder name."
        case .invalidConfig(let key): "Lume VM has an invalid or unsupported \(key)."
        case .incomplete: "The VM is missing its disk or firmware files."
        case .locked: "The VM files are in use. Stop the VM or wait for the other operation to finish."
        case .preparing: "Finish provisioning or resizing the VM in Lume first."
        case .suspended: "Resume the saved VM in Lume and shut it down there first."
        case .cannotStop: "The VM is still active. Wait for the current transition and try Force Stop."
        case .gracefulShutdownFailed: "The guest didn’t shut down cleanly. The new settings are queued for its next start."
        case .snapshotClone(let code): "Snapshots require an APFS copy-on-write clone: \(POSIXError(code).localizedDescription)"
        case .missingLume: "Use the owning Lume process to open or stop this VM. Cove could not find the Lume CLI."
        case .incompatibleLume: "Native attachment and safe external stop require Lume 0.7.2 or newer in the 0.7 series."
        case .command(let verb): "Lume couldn’t complete ‘\(verb)’. Use the owning Lume process to open or stop this VM."
        case .timedOut(let verb): "Lume didn’t finish ‘\(verb)’ in time."
        }
    }
}
