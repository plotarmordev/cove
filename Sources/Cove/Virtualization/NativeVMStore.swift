import Darwin
import Foundation

/// Lume 0.7.2's on-disk VM ABI. Identity blobs use JSONDecoder's base64 decoding.
struct LumeVMConfig: Decodable, Sendable {
    let os: String
    let cpuCount: Int?
    let memorySize: UInt64?
    let diskSize: UInt64?
    let macAddress: String?
    let display: String
    let hardwareModel: Data?
    let machineIdentifier: Data?
    let networkMode: String?

    var resolution: Resolution? { Resolution(display) }
    var macShareIdentity: Data? {
        // Pulling the same image preserves its machine identifier but assigns a new MAC.
        guard os.lowercased() == "macos", var identity = machineIdentifier,
              let mac = macAddress.flatMap(DHCPLeaseLookup.normalizeMAC) else { return nil }
        identity.append(contentsOf: mac.utf8)
        return identity
    }
}

struct NativeVMStore: Sendable {
    let root: URL

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".lume")) {
        self.root = root.resolvingSymlinksInPath()
    }

    func directory(for id: VMID) throws -> LumeVMDirectory {
        guard VMID.validName(id.name) else { throw NativeVMError.invalidName }
        return LumeVMDirectory(url: root.appendingPathComponent(id.name, isDirectory: true))
    }

    func list() throws -> [VM] {
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                              options: .skipsHiddenFiles)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        return urls.compactMap { url -> VM? in
            let name = url.lastPathComponent
            guard VMID.validName(name), (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            let directory = LumeVMDirectory(url: url)
            guard FileManager.default.fileExists(atPath: directory.config.path) else { return nil }
            let config = try? directory.readConfig()
            return VM(id: VMID(name: name), status: directory.status(configReadable: config != nil),
                      macShareIdentity: config?.macShareIdentity, macAddress: config?.macAddress,
                      cores: config?.cpuCount, memoryBytes: config?.memorySize, display: config?.display)
        }.sorted { $0.id.name.localizedStandardCompare($1.id.name) == .orderedAscending }
    }
}

struct LumeVMDirectory: Sendable {
    let url: URL
    var config: URL { file("config.json") }
    var disk: URL { file("disk.img") }
    var nvram: URL { file("nvram.bin") }
    var session: URL { file("sessions.json") }
    var resizeGuard: URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).resize.guard")
    }
    private var resizeMarker: URL { file("resize.lock.json") }
    private var provisioning: URL { file(".provisioning") }
    private var savedState: URL { file("state.vzvmsave") }

    private func file(_ name: String) -> URL { url.appendingPathComponent(name) }

    func readConfig() throws -> LumeVMConfig {
        try JSONDecoder().decode(LumeVMConfig.self, from: Data(contentsOf: config))
    }

    func updateConfig(_ changes: VMConfigChanges) throws -> LumeVMConfig {
        // Never replace an active VM’s config: flock protects its current inode.
        let lease = try acquire()
        return try withExtendedLifetime(lease) {
            let original = try Data(contentsOf: config)
            let saved = try JSONDecoder().decode(LumeVMConfig.self, from: original)
            guard var fields = try JSONSerialization.jsonObject(with: original) as? [String: Any] else {
                throw NativeVMError.invalidConfig("config.json")
            }
            var changed = false
            if let count = changes.cpuCount, count != saved.cpuCount {
                fields["cpuCount"] = count
                changed = true
            }
            if let bytes = changes.memorySize, bytes != saved.memorySize {
                fields["memorySize"] = bytes
                changed = true
            }
            if let display = changes.display?.resolution.description, display != saved.display {
                fields["display"] = display
                changed = true
            }
            guard changed else { return saved }
            let updated = try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys])
            let decoded = try JSONDecoder().decode(LumeVMConfig.self, from: updated)
            try updated.write(to: config, options: .atomic)
            return decoded
        }
    }

    func status(configReadable: Bool) -> VMStatus {
        do {
            return try withExtendedLifetime(VMFileLock(config)) {
                if has(resizeMarker) || has(provisioning) { return .provisioning }
                if has(savedState) { return .suspended }
                return configReadable && has(disk) && has(nvram) ? .stopped : .unknown
            }
        } catch NativeVMError.locked {
            return .external
        } catch {
            return .unknown
        }
    }

    /// Hold both Lume locks until the VZ machine is fully stopped or the clone is published.
    func acquire() throws -> VMDiskLease {
        let resize = try VMFileLock(resizeGuard, create: true)
        let run = try VMFileLock(config)
        guard !has(resizeMarker), !has(provisioning) else { throw NativeVMError.preparing }
        guard !has(savedState) else { throw NativeVMError.suspended }
        guard has(disk), has(nvram) else { throw NativeVMError.incomplete }
        return VMDiskLease(resize: resize, run: run)
    }

    private func has(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    func snapshot(named name: String) throws {
        guard VMID.validName(name) else { throw NativeVMError.invalidName }
        let lease = try acquire()
        let parent = url.deletingLastPathComponent()
        let destination = LumeVMDirectory(url: parent.appendingPathComponent(name, isDirectory: true))
        let destinationGuard = try VMFileLock(destination.resizeGuard, create: true)
        try withExtendedLifetime((lease, destinationGuard)) {
            let manager = FileManager.default
            let stage = LumeVMDirectory(url: parent.appendingPathComponent(".cove-snapshot-\(UUID())", isDirectory: true))
            try manager.createDirectory(at: stage.url, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: stage.url) }
            if clonefile(disk.path, stage.disk.path, UInt32(CLONE_NOFOLLOW)) != 0 {
                throw NativeVMError.snapshotClone(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            // Preserve the MAC, machine identifier, and matching auxiliary boot state.
            try manager.copyItem(at: nvram, to: stage.nvram)
            try manager.copyItem(at: config, to: stage.config)
            if renamex_np(stage.url.path, destination.url.path, UInt32(RENAME_EXCL)) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }
}

struct VMDiskLease {
    fileprivate let resize: VMFileLock
    fileprivate let run: VMFileLock
}

final class VMFileLock {
    private let fd: Int32

    init(_ url: URL, create: Bool = false) throws {
        let flags = O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        let descriptor = create ? open(url.path, flags | O_RDWR | O_CREAT, mode_t(0o600)) : open(url.path, flags | O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            throw NativeVMError.incomplete
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            if code == EWOULDBLOCK { throw NativeVMError.locked }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        fd = descriptor
    }

    deinit { close(fd) }
}
