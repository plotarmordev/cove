import Foundation

struct VMSharedFolder: Codable, Equatable {
    let url: URL
    var readOnly: Bool

    init(url: URL, readOnly: Bool = true) throws {
        let directory = url.resolvingSymlinksInPath()
        guard directory.isFileURL, (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw NativeVMError.invalidConfig("shared folder")
        }
        self.url = directory
        self.readOnly = readOnly
    }

    func checkAvailable() throws {
        // Don't silently share a new target if the chosen path was replaced with a symlink.
        guard try Self(url: url).url.path == url.path else { throw NativeVMError.invalidConfig("shared folder") }
    }

    static func coveDrop(in home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> Self {
        let directory = home.resolvingSymlinksInPath().appendingPathComponent("CoveDrop", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        } catch CocoaError.fileWriteFileExists {
            // An existing normal directory is fine; never follow a convenience-path symlink.
        }
        let folder = try Self(url: directory)
        guard folder.url.path == directory.path else { throw NativeVMError.invalidConfig("CoveDrop folder") }
        return folder
    }
}

struct VMSharedFolderGrant: Codable {
    let guestIdentity: Data
    let folder: VMSharedFolder

    func folder(for identity: Data?) -> VMSharedFolder? {
        identity == guestIdentity ? folder : nil
    }
}
