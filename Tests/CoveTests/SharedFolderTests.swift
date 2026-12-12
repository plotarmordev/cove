import Foundation
import Testing
import Virtualization
@testable import Cove

@MainActor @Test func shareIsOptInPerGuestAndPersistsAcrossLaunches() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = CoveModel(defaults: defaults)
    func vm(_ name: String, identity: UInt8) -> VM {
        VM(id: VMID(name: name), status: .stopped, macShareIdentity: Data([identity]),
           cores: nil, memoryBytes: nil, display: nil)
    }
    let guest = vm("sandbox-1", identity: 1)
    let replacement = vm("sandbox-1", identity: 2)
    let snapshot = vm("sandbox-1-snapshot", identity: 1)
    #expect(model.sharedFolder(for: guest) == nil)
    var folder = try VMSharedFolder(url: FileManager.default.temporaryDirectory)
    #expect(folder.readOnly)
    folder.readOnly = false
    model.setSharedFolder(folder, for: guest)
    let relaunched = CoveModel(defaults: defaults)
    #expect(relaunched.sharedFolder(for: guest) == folder)
    #expect(relaunched.sharedFolder(for: replacement) == nil)
    #expect(relaunched.sharedFolder(for: snapshot) == nil)
    relaunched.setSharedFolder(nil, for: guest)
    #expect(CoveModel(defaults: defaults).sharedFolder(for: guest) == nil)
}

@MainActor @Test(arguments: [true, false])
func macGuestShareUsesAppleAutomountAndRequestedAccess(_ readOnly: Bool) throws {
    let folder = try VMSharedFolder(url: FileManager.default.temporaryDirectory, readOnly: readOnly)
    let device = try NativeVZEngine.sharedFolderDevice(folder)
    let share = try #require(device.share as? VZSingleDirectoryShare)
    #expect(device.tag == VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag)
    #expect(share.directory.url.path == folder.url.path)
    #expect(share.directory.isReadOnly == readOnly)
}

@MainActor @Test func quickShareCreatesDedicatedFolderAndRejectsSymlinkReplacement() throws {
    let manager = FileManager.default
    let home = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: home, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: home) }
    let folder = try VMSharedFolder.coveDrop(in: home)
    #expect(folder.url.lastPathComponent == "CoveDrop")
    #expect(folder.readOnly)
    #expect(try VMSharedFolder.coveDrop(in: home) == folder)
    try manager.moveItem(at: folder.url, to: home.appendingPathComponent("original"))
    let unrelated = home.appendingPathComponent("unrelated", isDirectory: true)
    try manager.createDirectory(at: unrelated, withIntermediateDirectories: false)
    try manager.createSymbolicLink(at: folder.url, withDestinationURL: unrelated)
    #expect(throws: NativeVMError.self) { try VMSharedFolder.coveDrop(in: home) }
    #expect(throws: NativeVMError.self) { try NativeVZEngine.sharedFolderDevice(folder) }
}
