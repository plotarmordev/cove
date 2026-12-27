import Foundation
import Testing
@testable import Cove

private let config = Data(#"{"os":"macOS","cpuCount":8,"memorySize":8589934592,"diskSize":68719476736,"macAddress":"02:12:34:56:78:9a","display":"3024x1964","hardwareModel":"AQID","machineIdentifier":"BAUG","future":{"count":18446744073709551615,"members":[true,null,"λ"]}}"#.utf8)

private func withVolume(_ run: (NativeVMStore, LumeVMDirectory) throws -> Void) throws {
    let (root, store, vm) = try makeVolume()
    defer { try? FileManager.default.removeItem(at: root) }
    try run(store, vm)
}

private func makeVolume(names: [String] = ["sandbox-1"]) throws -> (URL, NativeVMStore, LumeVMDirectory) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = NativeVMStore(root: root)
    let manager = FileManager.default
    var firstVM: LumeVMDirectory?
    for name in names {
        let vm = try store.directory(for: VMID(name: name))
        try manager.createDirectory(at: vm.url, withIntermediateDirectories: true)
        try config.write(to: vm.config)
        try Data([1]).write(to: vm.disk)
        try Data([2]).write(to: vm.nvram)
        if firstVM == nil { firstVM = vm }
    }
    if firstVM == nil {
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
    }
    return (root, store, try firstVM ?? store.directory(for: VMID(name: "sandbox-1")))
}

@Test func macOSConfigRetainsLumeIdentityAndByteCounts() throws {
    let saved = try JSONDecoder().decode(LumeVMConfig.self, from: config)
    #expect(saved.hardwareModel == Data([1, 2, 3]))
    #expect(saved.machineIdentifier == Data([4, 5, 6]))
    #expect(saved.diskSize == 68_719_476_736)
    #expect(saved.memorySize == 8_589_934_592)
    #expect(saved.resolution == Resolution(3024, 1964))
    #expect(saved.networkMode == nil) // Older Lume configs omit NAT.
}

@Test func repulledImageDoesNotInheritWritableShare() throws {
    try withVolume { store, vm in
        let folder = try VMSharedFolder(url: store.root, readOnly: false)
        let identity = try #require(store.list().first?.macShareIdentity)
        let grant = VMSharedFolderGrant(guestIdentity: identity, folder: folder)
        #expect(try grant.folder(for: vm.readConfig().macShareIdentity) == folder)

        try FileManager.default.removeItem(at: vm.url)
        try FileManager.default.createDirectory(at: vm.url, withIntermediateDirectories: false)
        let replacement = String(decoding: config, as: UTF8.self)
            .replacingOccurrences(of: "02:12:34:56:78:9a", with: "02:12:34:56:78:9b")
        try Data(replacement.utf8).write(to: vm.config)
        let newIdentity = try #require(store.list().first?.macShareIdentity)
        #expect(grant.folder(for: newIdentity) == nil)
        #expect(try grant.folder(for: vm.readConfig().macShareIdentity) == nil)
    }
}

@Test func detectionAndSnapshotRespectLumesExclusiveConfigFlock() throws {
    try withVolume { store, vm in
        try withExtendedLifetime(VMFileLock(vm.config)) { () throws in
            let rows = try store.list()
            #expect(rows.first?.status == .external)
            #expect(throws: NativeVMError.locked) { try vm.acquire() }
            #expect(throws: NativeVMError.locked) { try vm.snapshot(named: "snapshot") }
        }
        #expect(try store.list().first?.status == .stopped)
        #expect(try store.list().map(\.id.name) == ["sandbox-1"])
    }
}

@Test func snapshotPreservesDiskAndFirmwareWithoutOverwritingExistingVM() throws {
    try withVolume { store, vm in
        try vm.snapshot(named: "snapshot")
        let copy = try store.directory(for: VMID(name: "snapshot"))
        #expect(try Data(contentsOf: copy.config) == config)
        #expect(try Data(contentsOf: copy.nvram) == Data([2]))
        try Data([9]).write(to: copy.disk)
        #expect(throws: POSIXError.self) { try vm.snapshot(named: "snapshot") }
        #expect(try Data(contentsOf: copy.disk) == Data([9]))
        #expect(try Data(contentsOf: vm.disk) == Data([1]))
    }
}

@Test func provisioningOrSavedLumeStateBlocksNativeWrites() throws {
    try withVolume { store, vm in
        let state = vm.url.appendingPathComponent("state.vzvmsave")
        try Data([7]).write(to: state)
        #expect(try store.list().first?.status == .suspended)
        #expect(throws: NativeVMError.suspended) { try vm.acquire() }
        #expect(throws: NativeVMError.suspended) { try vm.snapshot(named: "snapshot") }
        #expect(try Data(contentsOf: state) == Data([7]))
        try Data().write(to: vm.url.appendingPathComponent("resize.lock.json"))
        #expect(try store.list().first?.status == .provisioning)
        #expect(throws: NativeVMError.preparing) { try vm.acquire() }
    }
}

@Test(arguments: ["--force", "../guest", "image:tag", "foo\\bar", "bad\0name", "", ".", ".."])
func rejectFlagPathImageReferenceAndControlNames(_ name: String) throws {
    try withVolume { store, vm in
        #expect(throws: NativeVMError.invalidName) { try store.directory(for: VMID(name: name)) }
        #expect(throws: NativeVMError.invalidName) { try vm.snapshot(named: name) }
    }
}

@Test func customResolutionRejectsZeroAndOutOfBoundsDimensions() {
    #expect(Resolution("1512x982")?.description == "1512x982")
    #expect(Resolution("4096x2160")?.description == "4096x2160")
    #expect(Resolution("0x982") == nil)
    #expect(Resolution("1512x8193") == nil)
}

@Test func configEditsPreserveEveryOtherLumeFieldAndReplaceTheFile() throws {
    try withVolume { _, vm in
        let openOriginal = try FileHandle(forReadingFrom: vm.config)
        defer { try? openOriginal.close() }
        let display = try #require(Resolution(2560, 1664))
        let bytes = 24 * VMResourceLimits.bytesPerGB
        _ = try vm.updateConfig(.init(cpuCount: 6, memorySize: bytes,
                                      display: .init(resolution: display, isAutomatic: false)))

        #expect(try openOriginal.readToEnd() == config)
        let original = try #require(JSONSerialization.jsonObject(with: config) as? NSDictionary)
        let updated = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: vm.config)) as? NSDictionary)
        let expected = try #require(original.mutableCopy() as? NSMutableDictionary)
        expected["cpuCount"] = 6
        expected["memorySize"] = bytes
        expected["display"] = "2560x1664"
        #expect(updated == expected)
    }
}

@Test func configEditsLeaveTheOriginalUntouchedWhenLockedOrUnchanged() throws {
    try withVolume { _, vm in
        try withExtendedLifetime(VMFileLock(vm.config)) { () throws in
            #expect(throws: NativeVMError.locked) { try vm.updateConfig(.init(cpuCount: 4)) }
            #expect(try Data(contentsOf: vm.config) == config)
        }
        _ = try vm.updateConfig(.init(cpuCount: 8))
        #expect(try Data(contentsOf: vm.config) == config)
    }
}

@MainActor @Test func settingsSavedWhileLumeRunsFlushOnlyAfterShutdown() async throws {
    let (root, store, vm) = try makeVolume()
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = CoveModel(defaults: defaults, store: store)
    var fileLock: VMFileLock? = try VMFileLock(vm.config)
    await model.refresh()
    try #require(model.status == .external)
    let display = try #require(Resolution(1512, 982))
    let cpuSaved = model.saveSettings(.init(cpuCount: 4))
    let displaySaved = model.saveSettings(.init(display: .init(resolution: display, isAutomatic: false)))
    #expect(cpuSaved && displaySaved)
    #expect(try Data(contentsOf: vm.config) == config)
    let reopened = CoveModel(defaults: defaults, store: store)
    await reopened.refresh()
    try #require(reopened.status == .external)
    #expect(reopened.pendingSettings.cpuCount == 4)
    #expect(try Data(contentsOf: vm.config) == config)
    withExtendedLifetime(fileLock) {}
    fileLock = nil
    await reopened.refresh()
    #expect(reopened.status == .stopped)
    #expect(reopened.pendingSettings.isEmpty)
    let saved = try vm.readConfig()
    #expect(saved.cpuCount == 4)
    #expect(saved.memorySize == 8 * VMResourceLimits.bytesPerGB)
    #expect(saved.resolution == display)
    #expect(reopened.selected.flatMap { reopened.displaySetting(for: $0) }?.isAutomatic == false)
}

@MainActor @Test func defaultSelectionPrefersRunningVMOtherwiseFirstAlphabetically() async throws {
    let (root, store, _) = try makeVolume(names: ["zeta-box", "alpha-box", "middle-box"])
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let stoppedModel = CoveModel(defaults: defaults, store: store)
    await stoppedModel.refresh()
    #expect(stoppedModel.vms.map(\.id.name) == ["alpha-box", "middle-box", "zeta-box"])
    #expect(stoppedModel.selectedID == VMID(name: "alpha-box"))
    #expect(!stoppedModel.hasNoVMs)

    let zeta = try store.directory(for: VMID(name: "zeta-box"))
    let fileLock = try VMFileLock(zeta.config)
    defer { withExtendedLifetime(fileLock) {} }

    let runningSuite = UUID().uuidString
    let runningDefaults = try #require(UserDefaults(suiteName: runningSuite))
    defer { runningDefaults.removePersistentDomain(forName: runningSuite) }

    let runningModel = CoveModel(defaults: runningDefaults, store: store)
    await runningModel.refresh()
    #expect(runningModel.selectedID == VMID(name: "zeta-box"))
    #expect(runningModel.status == .external)
}

@MainActor @Test func emptyStoreLeavesSelectionNilAndSignalsHasNoVMs() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = NativeVMStore(root: root)
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    defaults.set("stale-sandbox", forKey: "vmName")
    let model = CoveModel(defaults: defaults, store: store)
    #expect(model.isLoading)
    #expect(!model.hasNoVMs)

    await model.refresh()
    #expect(!model.isLoading)
    #expect(model.listError == nil)
    #expect(model.vms.isEmpty)
    #expect(model.selectedID == nil)
    #expect(model.hasNoVMs)
    #expect(defaults.string(forKey: "vmName") == nil)
}

@Test(arguments: [
    ("0.7.2", true),
    ("0.7.3", true),
    ("0.7.12", true),
    ("  0.7.2\n", true),
    ("v0.7.2", true),
    ("lume 0.7.2", true),
    ("lume v0.7.9", true),
    ("0.7.1", false),
    ("0.7.0", false),
    ("0.6.9", false),
    ("0.8.0", false),
    ("1.0.0", false),
    ("", false),
    ("   ", false),
    ("0.7", false),
    ("0.7.2.1", false),
    ("0.7.2-beta", false),
    ("0.7.abc", false),
    ("0.7.-2", false),
    ("lume 0.7.2 extra", false),
    ("other 0.7.2", false),
])
func lumeVersionCompatibilityCheck(_ rawVersion: String, supported: Bool) {
    #expect(LumeService.isSupportedVersion(rawVersion) == supported)
}

@Test func lumeInstalledVersionReadsAndTrimsCLIOutput() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let script = dir.appendingPathComponent("lume")
    try Data("#!/bin/sh\necho \"0.7.4\"\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

    let version = try await LumeService.installedVersion(at: script)
    #expect(version == "0.7.4")
    #expect(LumeService.isSupportedVersion(version))
}
