import AppKit
import CoveClipboard
import Darwin
import Dispatch
import Testing
@testable import Cove

@Test func clipboardFramesRoundTripFragmentedUnicodeAndEmptyText() throws {
    let unicode = try #require(ClipboardText("⌘C\nこんにちは\u{0}\u{3}\u{4}\r\n🪼"))
    let empty = try #require(ClipboardText(""))
    let frames: [ClipboardFrame] = [.ready, .text(unicode), .focus(true), .text(empty), .focus(false)]
    var result: [ClipboardFrame] = []
    var decoder = ClipboardDecoder()
    for frame in frames {
        for byte in frame.encode() {
            decoder.receive(Data([byte])) { result.append($0) }
        }
    }
    #expect(result == frames)
}

@Test func clipboardRejectsOversizeAndInvalidUTF8AndResyncsAfterTruncation() throws {
    let limit = ClipboardText.maxBytes
    #expect(ClipboardText(String(repeating: "a", count: limit)) != nil)
    #expect(ClipboardText(String(repeating: "é", count: limit / 2 + 1)) == nil)
    var decoder = ClipboardDecoder()
    var result: [ClipboardFrame] = []
    let oversize = limit + 1
    let oversizedHeader = Data([255, UInt8(oversize >> 21), UInt8(oversize >> 14 & 127),
                                UInt8(oversize >> 7 & 127), UInt8(oversize & 127)])
    decoder.receive(oversizedHeader) { result.append($0) }
    decoder.receive(Data([255, 0, 0, 0, 1, 0x80])) { result.append($0) }
    decoder.receive(Data([255, 0, 0, 0, 5, 65, 66])) { result.append($0) }
    decoder.receive(Data(ClipboardFrame.ready.encode())) { result.append($0) }
    #expect(result == [.ready])
}

@MainActor @Test(arguments: ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"])
func clipboardSkipsPrivateItemsEvenOnFirstFocus(_ marker: String) throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let sync = ClipboardMonitor(board: board)
    let item = NSPasteboardItem()
    item.setString("private", forType: .string)
    item.setData(Data(), forType: NSPasteboard.PasteboardType(marker))
    try #require(board.writeObjects([item]))
    #expect(sync.takeChange() == nil)
    #expect(!sync.hasPendingChange)
    let plain = NSPasteboardItem()
    plain.setString("first", forType: .string)
    let marked = NSPasteboardItem()
    marked.setString("second", forType: .string)
    marked.setData(Data(), forType: NSPasteboard.PasteboardType(marker))
    board.clearContents()
    try #require(board.writeObjects([plain, marked]))
    #expect(sync.takeChange() == nil)
    board.clearContents()
    board.setString("public", forType: .string)
    #expect(sync.takeChange()?.string == "public")
}

@MainActor @Test func clipboardRecopyReplacesRemoteImageWithoutEcho() throws {
    let host = NSPasteboard.withUniqueName()
    let guest = NSPasteboard.withUniqueName()
    defer { host.releaseGlobally(); guest.releaseGlobally() }
    let sender = ClipboardMonitor(board: host)
    let receiver = ClipboardMonitor(board: guest)
    for _ in 0..<2 {
        guest.clearContents()
        guest.setData(Data([1]), forType: .png)
        #expect(receiver.takeChange() == nil)
        host.clearContents()
        host.setString("again", forType: .string)
        receiver.apply(try #require(sender.takeChange()))
        #expect(guest.string(forType: .string) == "again")
        #expect(receiver.takeChange() == nil)
        #expect(sender.takeChange() == nil)
    }
}

@MainActor
@Test func clipboardWritesDoNotEchoOrEraseMatchingRichClipboard() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let sync = ClipboardMonitor(board: board)
    let incoming = try #require(ClipboardText("guest text"))
    sync.apply(incoming)
    #expect(board.string(forType: .string) == "guest text")
    #expect(sync.takeChange() == nil)
    let count = board.changeCount
    sync.apply(incoming)
    #expect(board.changeCount == count)

    let item = NSPasteboardItem()
    item.setString("guest text", forType: .string)
    item.setString("<b>guest text</b>", forType: .html)
    board.clearContents()
    board.writeObjects([item])
    sync.apply(incoming)
    #expect(board.string(forType: .html) == "<b>guest text</b>")

    board.clearContents()
    board.setString("host text", forType: .string)
    #expect(sync.takeChange()?.string == "host text")
    #expect(sync.takeChange() == nil)
}

@MainActor
@Test func clipboardTransportRoundTripsAcrossDuplexFileDescriptors() async throws {
    let toGuest = Pipe()
    let toHost = Pipe()
    let host = ClipboardChannel(reading: toHost.fileHandleForReading, writing: toGuest.fileHandleForWriting)
    let guest = ClipboardChannel(reading: toGuest.fileHandleForReading, writing: toHost.fileHandleForWriting)
    defer { host.stop(); guest.stop() }
    let hostText = try #require(ClipboardText(String(repeating: "é", count: ClipboardText.maxBytes / 2)))
    let guestText = try #require(ClipboardText("guest reply\n"))
    await confirmation { confirmed in
        var reply: ClipboardFrame?
        guest.onFrame = { frame in
            #expect(frame == .text(hostText))
            guest.send(.text(guestText))
        }
        host.onFrame = { frame in
            reply = frame
            confirmed()
        }
        host.send(.text(hostText))
        let deadline = ContinuousClock.now + .seconds(2)
        while reply == nil && .now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(reply == .text(guestText))
    }
}

@MainActor
@Test func clipboardOnlyPushesOnFocusAndFlushDoesNotClobberANewHostCopy() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let host = NativeClipboard(board: board)
    let guest = ClipboardChannel(reading: try #require(host.attachment.fileHandleForReading),
                                 writing: try #require(host.attachment.fileHandleForWriting))
    defer { guest.stop(); host.stop() }
    let initial = try #require(ClipboardText("host before focus"))
    let inside = try #require(ClipboardText("guest while focused"))
    let final = try #require(ClipboardText("guest on blur"))
    let late = try #require(ClipboardText("late guest copy"))
    board.setString(initial.string, forType: .string)
    var received: [ClipboardFrame] = []
    guest.onFrame = { frame in
        received.append(frame)
        if case .focus = frame { guest.send(frame) }
    }
    guest.send(.ready)
    await until { received.contains(.focus(false)) }
    #expect(received == [.focus(false)])
    received.removeAll()

    host.setFocused(true)
    await until { received.contains(.text(initial)) }
    #expect(received == [.focus(true), .text(initial)])
    guest.send(.text(inside))
    await until { board.string(forType: .string) == inside.string }
    #expect(board.string(forType: .string) == inside.string)

    received.removeAll()
    guest.onFrame = { frame in
        received.append(frame)
        if frame == .focus(false) { guest.send(.text(final)); guest.send(frame) }
    }
    host.setFocused(false)
    await until { board.string(forType: .string) == final.string }
    #expect(board.string(forType: .string) == final.string)

    board.clearContents()
    board.setString("host after blur", forType: .string)
    guest.send(.text(late))
    // A subsequent ready frame traverses the same stream, proving the late text was read.
    guest.send(.ready)
    await until { received == [.focus(false), .focus(false)] }
    #expect(received == [.focus(false), .focus(false)])
    #expect(board.string(forType: .string) == "host after blur")
}

@MainActor @Test func clipboardDoesNotForgetAQueuedHostCopyOnBlur() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let host = NativeClipboard(board: board)
    defer { host.stop() }
    let reader = try #require(host.attachment.fileHandleForReading)
    let writer = try #require(host.attachment.fileHandleForWriting)
    let large = String(repeating: "x", count: ClipboardText.maxBytes)
    let latest = "Latest host copy"
    board.setString(large, forType: .string)
    host.setFocused(true)
    try writer.write(contentsOf: Data(ClipboardFrame.ready.encode()))

    func pipeReadable() -> Bool {
        var fd = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        return poll(&fd, 1, 0) > 0 && fd.revents & Int16(POLLIN) != 0
    }
    await until(pipeReadable)
    try #require(pipeReadable())
    let focus = Data(ClipboardFrame.focus(true).encode())
    #expect(try reader.read(upToCount: focus.count) == focus)
    await until(pipeReadable)
    try #require(pipeReadable())
    // Leave the 4 MB frame stalled in the pipe. The helper has not acknowledged focus yet.
    host.setFocused(false)
    board.clearContents()
    board.setString(latest, forType: .string)
    host.setFocused(true)
    host.setFocused(false) // Drops the queued, not yet written, small copy.
    host.setFocused(true) // Must resend it even though the pasteboard hasn't changed.

    let guest = ClipboardChannel(reading: reader, writing: writer)
    defer { guest.stop() }
    var receivedLengths: [Int] = []
    var small: String?
    guest.onFrame = { frame in
        if case .text(let text) = frame {
            let length = text.string.utf8.count
            receivedLengths.append(length)
            if length < 100 { small = text.string }
        }
    }
    await until { receivedLengths.count == 2 }
    #expect(receivedLengths == [ClipboardText.maxBytes, latest.utf8.count])
    #expect(small == latest)
}

@MainActor @Test func clipboardReconnectAndRapidRefocusPreserveTheLatestHostCopy() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let host = NativeClipboard(board: board)
    let guest = ClipboardChannel(reading: try #require(host.attachment.fileHandleForReading),
                                 writing: try #require(host.attachment.fileHandleForWriting))
    defer { guest.stop(); host.stop() }
    let initial = try #require(ClipboardText("initial host"))
    let current = try #require(ClipboardText("host copied while focus changed"))
    let stale = try #require(ClipboardText("old guest data"))
    var received: [ClipboardFrame] = []
    guest.onFrame = { received.append($0) }
    board.setString(initial.string, forType: .string)
    host.setFocused(true)
    guest.send(.ready)
    await until { received.contains(.text(initial)) }
    try #require(received == [.focus(true), .text(initial)])
    host.setFocused(false)
    board.clearContents()
    board.setString(current.string, forType: .string)
    host.setFocused(true)
    guest.send(.text(stale))
    guest.send(.focus(true))
    await until { received.contains(.text(current)) }
    try #require(received == [.focus(true), .text(initial), .text(current)])
    #expect(board.string(forType: .string) == current.string)

    received.removeAll()
    // A new agent sends ready even when Cove's VM-side pipes did not close.
    guest.send(.ready)
    await until { received.contains(.text(current)) }
    #expect(received == [.focus(true), .text(current)])
}

@MainActor @Test func productionGuestClipboardRoundTripsRawPTYAndReopensWithoutEcho() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    var masterFD: Int32 = -1
    var anchor: Int32 = -1
    let opened = openpty(&masterFD, &anchor, nil, nil, nil)
    try #require(opened == 0)
    defer { close(masterFD); close(anchor) }
    let nameCapacity = Int(MAXPATHLEN)
    var name = [CChar](repeating: 0, count: nameCapacity)
    let resolved = ttyname_r(anchor, &name, nameCapacity)
    try #require(resolved == 0)
    let path = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)

    for suffix in ["first link", "after reopen"] {
        let fd = dup(masterFD)
        try #require(fd >= 0)
        let master = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let rawTTY = try openRawClipboardTTY(path)
        let host = ClipboardChannel(reading: master, writing: master)
        let bus = ClipboardChannel(reading: rawTTY, writing: rawTTY)
        defer { host.stop(); bus.stop() }
        var disconnected = false
        let agent = GuestClipboard(channel: bus, board: board) { disconnected = true }
        defer { withExtendedLifetime(agent) {} }
        var received: [ClipboardFrame] = []
        host.onFrame = { received.append($0) }
        await until { received == [.ready] }
        try #require(received == [.ready])

        let outbound = try #require(ClipboardText("Mac → sandbox ｱ\r\n\u{3}\u{4}\u{11}\u{13}\u{0} 🪼 \(suffix)"))
        let inbound = try #require(ClipboardText("sandbox → Mac こんにちは\r\n\u{3}\u{4}\n \(suffix)"))
        host.send(.focus(true))
        host.send(.text(outbound))
        await until { board.string(forType: .string)?.utf8.elementsEqual(outbound.string.utf8) == true }
        try #require(board.string(forType: .string)?.utf8.elementsEqual(outbound.string.utf8) == true)
        board.clearContents()
        board.setString(inbound.string, forType: .string)
        host.send(.focus(false)) // Force the final sample and its ordered barrier.
        await until { received.last == .focus(false) }
        #expect(received == [.ready, .focus(true), .text(inbound), .focus(false)])
        #expect(!disconnected)
        bus.stop()
        #expect(disconnected)
    }
}

@MainActor
private func until(_ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition() && .now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
}
