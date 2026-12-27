import AppKit
import Carbon.HIToolbox
import CoveClipboard
import Foundation
import Testing
import Virtualization
@testable import Cove

// MARK: - Type Clipboard Keystroke Encoder Tests

@Test func keystrokeEncoderMapsPrintableASCIIAndNewlines() throws {
    let encoded = try ClipboardKeystrokeEncoder.encode("Hi!\r\n\t1+2").get()
    #expect(encoded.count == 8)
    #expect(encoded[0] == ClipboardKeystroke(keyCode: UInt16(kVK_ANSI_H), needsShift: true, characters: "H", charactersIgnoringModifiers: "h"))
    #expect(encoded[1] == ClipboardKeystroke(keyCode: UInt16(kVK_ANSI_I), needsShift: false, characters: "i", charactersIgnoringModifiers: "i"))
    #expect(encoded[2] == ClipboardKeystroke(keyCode: UInt16(kVK_ANSI_1), needsShift: true, characters: "!", charactersIgnoringModifiers: "1"))
    #expect(encoded[3] == ClipboardKeystroke(keyCode: UInt16(kVK_Return), needsShift: false, characters: "\r", charactersIgnoringModifiers: "\r"))
    #expect(encoded[4] == ClipboardKeystroke(keyCode: UInt16(kVK_Tab), needsShift: false, characters: "\t", charactersIgnoringModifiers: "\t"))
    #expect(encoded[6] == ClipboardKeystroke(keyCode: UInt16(kVK_ANSI_Equal), needsShift: true, characters: "+", charactersIgnoringModifiers: "="))
}

@MainActor @Test func typedClipboardPressesAndReleasesLeftShiftAroundEachShiftedKey() throws {
    final class RecordingView: VZVirtualMachineView {
        var events: [NSEvent] = []
        override func flagsChanged(with event: NSEvent) { events.append(event) }
        override func keyDown(with event: NSEvent) { events.append(event) }
        override func keyUp(with event: NSEvent) { events.append(event) }
    }
    let view = RecordingView(frame: .zero)
    let shift = UInt16(kVK_Shift)
    let leftShift = NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICELSHIFTKEYMASK))
    for stroke in try ClipboardKeystrokeEncoder.encode("H!|h").get() {
        view.events.removeAll()
        ClipboardTyper.deliver(stroke, to: view, windowNumber: 0)
        if stroke.characters == "h" {
            #expect(view.events.map(\.type) == [.keyDown, .keyUp])
            #expect(view.events.allSatisfy { !$0.modifierFlags.contains(.shift) })
        } else {
            #expect(view.events.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
            #expect(view.events.map(\.keyCode) == [shift, stroke.keyCode, stroke.keyCode, shift])
            #expect(view.events.first?.modifierFlags.contains([.shift, leftShift]) == true)
            #expect(view.events.last?.modifierFlags.intersection([.shift, leftShift]).isEmpty == true)
        }
    }
}

@Test func keystrokeEncoderRejectsEmptyOversizeAndNonASCII() {
    #expect(ClipboardKeystrokeEncoder.encode("") == .failure(.emptyClipboard))
    #expect(ClipboardKeystrokeEncoder.encode(String(repeating: "a", count: ClipboardKeystrokeEncoder.maxCharacters + 1))
            == .failure(.tooLong(limit: ClipboardKeystrokeEncoder.maxCharacters)))
    #expect(ClipboardKeystrokeEncoder.encode(String(repeating: "a", count: ClipboardKeystrokeEncoder.maxCharacters)).isSuccess)
    #expect(ClipboardKeystrokeEncoder.encode("echo “hi”") == .failure(.unsupportedCharacters))
}

private extension Result {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}

// MARK: - DHCP Lease Discovery Tests

@Test func dhcpLeaseLookupNormalizesStrippedHexZerosAndDUIDEntries() {
    let future = String(Int(Date().addingTimeInterval(3600).timeIntervalSince1970), radix: 16)
    let older = String(Int(Date().addingTimeInterval(600).timeIntervalSince1970), radix: 16)
    let expired = String(Int(Date().addingTimeInterval(-3600).timeIntervalSince1970), radix: 16)
    let leases = """
    {
    \tip_address=192.168.64.2
    \thw_address=1,72:8f:3:71:fc:7b
    \tlease=0x\(older)
    }
    {
    \tip_address=192.168.64.5
    \thw_address=1,72:8f:3:71:fc:7b
    \tlease=0x\(future)
    }
    {
    \tip_address=192.168.64.9
    \thw_address=ff,59:39:ce:3c:0:1:0:1:32:ad:3a:26:e:22:aa:bb:cc:dd:ee:f
    \tlease=0x\(future)
    }
    {
    \tip_address=192.168.64.12
    \thw_address=1,12:34:56:78:9a:bc
    \tlease=0x\(expired)
    }
    """

    // Prefers newest valid lease and handles single-digit hex octets like "3" -> "03".
    #expect(DHCPLeaseLookup.ipAddress(forMAC: "72:8F:03:71:FC:7B", leaseFileContents: leases) == "192.168.64.5")
    // Also resolves DHCPv4-over-DUID ("ff,...") entries by trailing 6 MAC octets.
    #expect(DHCPLeaseLookup.ipAddress(forMAC: "aa:bb:cc:dd:ee:0f", leaseFileContents: leases) == "192.168.64.9")
    // Expired leases must never be suggested (another VM could now hold that IP).
    #expect(DHCPLeaseLookup.ipAddress(forMAC: "12:34:56:78:9a:bc", leaseFileContents: leases) == nil)
    #expect(DHCPLeaseLookup.ipAddress(forMAC: "00:11:22:33:44:55", leaseFileContents: leases) == nil)
    #expect(DHCPLeaseLookup.normalizeMAC("not-a-mac") == nil)
}

// MARK: - Clipboard Helper Installer Tests

@Test func stagedInstallerPermissionsNeverFollowAReplacementSymlink() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    let original = root.appendingPathComponent("private")
    try Data().write(to: original)
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: original.path)
    let replacement = root.appendingPathComponent("cove-clipd")
    try manager.createSymbolicLink(at: replacement, withDestinationURL: original)
    try ClipboardHelperInstaller.makeExecutable(at: replacement)
    let attributes = try manager.attributesOfItem(atPath: original.path)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
}

@Test func clipboardHelperValidatesTargetsMapsErrorsAndStagesSharedFolderInstaller() throws {
    #expect(ClipboardHelperInstaller.validateSSHTarget("lume@192.168.64.5") == "lume@192.168.64.5")
    #expect(ClipboardHelperInstaller.validateSSHTarget("  sandbox-1  ") == "sandbox-1")
    #expect(ClipboardHelperInstaller.validateSSHTarget("") == nil)
    #expect(ClipboardHelperInstaller.validateSSHTarget("-oProxyCommand=evil") == nil)
    #expect(ClipboardHelperInstaller.validateSSHTarget("user host") == nil)

    #expect(ClipboardHelperInstaller.friendlySSHError(from: "Permission denied (publickey,password).", exitCode: 255)
            .contains("Shared Folder"))
    #expect(ClipboardHelperInstaller.friendlySSHError(from: "ssh: connect to host 192.168.64.5 port 22: Connection refused", exitCode: 255)
            .contains("Remote Login"))

    // Staging into a writable Shared Folder copies cove-clipd + executable Install-Cove-Clipboard.command.
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cove-stage-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let fakeBundle = tmp.appendingPathComponent("Resources", isDirectory: true)
    let sharedDir = tmp.appendingPathComponent("Shared", isDirectory: true)
    try FileManager.default.createDirectory(at: fakeBundle, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
    let fakeBin = fakeBundle.appendingPathComponent("cove-clipd")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeBin)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.path)

    // Read-only shared folder is rejected cleanly.
    let readOnlyFolder = try VMSharedFolder(url: sharedDir, readOnly: true)
    #expect(throws: ClipboardInstallerError.sharedFolderReadOnly) {
        try ClipboardHelperInstaller.stageInSharedFolder(readOnlyFolder, bundleResourcesURL: fakeBundle)
    }

    // Copy Command POSIX-quotes both script path and target safely.
    let quotedCmd = ClipboardHelperInstaller.installCommand(forTarget: "lume@$(id)")
    #expect(quotedCmd.contains("'lume@$(id)'"))

    // Refuses to delete an existing directory named cove-clipd in the shared folder.
    let conflictDir = tmp.appendingPathComponent("SharedConflict", isDirectory: true)
    try FileManager.default.createDirectory(at: conflictDir.appendingPathComponent("cove-clipd", isDirectory: true),
                                            withIntermediateDirectories: true)
    let conflictFolder = try VMSharedFolder(url: conflictDir, readOnly: false)
    #expect(throws: ClipboardInstallerError.conflictingFile("cove-clipd")) {
        try ClipboardHelperInstaller.stageInSharedFolder(conflictFolder, bundleResourcesURL: fakeBundle)
    }

    // Writable shared folder succeeds and writes executable helper + .command script.
    let writableFolder = try VMSharedFolder(url: sharedDir, readOnly: false)
    let commandURL = try ClipboardHelperInstaller.stageInSharedFolder(writableFolder, bundleResourcesURL: fakeBundle)
    #expect(commandURL.lastPathComponent == ClipboardHelperInstaller.sharedFolderScriptName)
    #expect(FileManager.default.isExecutableFile(atPath: commandURL.path))
    #expect(FileManager.default.isExecutableFile(atPath: sharedDir.appendingPathComponent("cove-clipd").path))
}

@MainActor
@Test func nativeClipboardReportsLiveReadyAndCloseStatus() async throws {
    let clipboard = NativeClipboard()
    var statuses: [Bool] = []
    clipboard.onStatusChange = { statuses.append($0) }
    #expect(!clipboard.isConnected)

    // Simulate guest cove-clipd sending .ready frame over the virtual serial pipe.
    let writer = try #require(clipboard.attachment.fileHandleForWriting)
    try writer.write(contentsOf: ClipboardFrame.ready.encode())
    try await Task.sleep(for: .milliseconds(60))
    #expect(clipboard.isConnected)
    #expect(statuses == [true])

    clipboard.stop()
    #expect(!clipboard.isConnected)
    #expect(statuses == [true, false])
}
