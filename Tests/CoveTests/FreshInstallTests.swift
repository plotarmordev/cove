import Foundation
import Testing
@testable import Cove

private func writeLume(_ script: String, in root: URL) throws -> URL {
    let executable = root.appendingPathComponent("lume")
    try Data("#!/bin/sh\nset -eu\n\(script)\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    return executable
}

@MainActor @Test func cancelledFreshInstallReleasesNameForRetry() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    let store = NativeVMStore(root: root.appendingPathComponent("VMs"))
    let executable = try writeLume(#"""
    test "$1" = create
    name=$2
    while [ "$1" != --storage ]; do shift; done
    vm=$2/$name
    mkdir -p "$2"
    mkdir "$vm"
    echo '{"os":"macOS","display":"1512x982"}' > "$vm/config.json"
    if [ ! -f "$0.retry" ]; then
        touch "$0.retry" "$vm/.provisioning"
        echo 'Installing 25%'
        exec /bin/sleep 15
    fi
    touch "$vm/disk.img" "$vm/nvram.bin"
    """#, in: root)
    let model = InitialBoxModel(initialLumeStatus: .ready(executable: executable, version: "0.7.2"),
                                existingNames: { (try? store.list().map(\.id.name)) ?? [] }, storageRoot: store.root)
    model.createSandbox()
    defer { model.cancelCreation() }
    let deadline = ContinuousClock.now + .seconds(5)
    while model.progress == nil && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(model.progress == 0.25)
    model.cancelCreation()
    while model.isCreating && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.phase == .setup)
    #expect(try manager.contentsOfDirectory(atPath: store.root.path).isEmpty)
    #expect(model.canCreate)

    await model.runCreation()
    #expect(model.phase == .completed(VMID(name: "sandbox-1")))
    #expect(try store.list().map(\.status) == [.stopped])
}

@MainActor @Test(arguments: [true, false])
func freshInstallProtectsExistingDestination(_ presentAtStart: Bool) async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let vm = root.appendingPathComponent("sandbox-1")
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    if presentAtStart { try manager.createDirectory(at: vm, withIntermediateDirectories: false) }
    let executable = try writeLume(#"""
    name=$2
    while [ "$1" != --storage ]; do shift; done
    mkdir -p "$2/$name"
    touch "$2/$name/config.json"
    mkdir -p "$(dirname "$0")/$name"
    """#, in: root)
    let model = InitialBoxModel(initialLumeStatus: .ready(executable: executable, version: "0.7.2"), storageRoot: root)
    await model.runCreation()
    #expect(model.phase == .failed(InitialBoxValidationError.duplicateName(model.name).localizedDescription))
    #expect(try manager.contentsOfDirectory(atPath: vm.path).isEmpty)
}
