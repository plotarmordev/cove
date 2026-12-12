import AppKit
import CoveClipboard
import Foundation
import Virtualization

@MainActor
final class NativeClipboard {
    let attachment: VZFileHandleSerialPortAttachment
    private let channel: ClipboardChannel
    private let clipboard: ClipboardMonitor
    private var focused = false
    private var ready = false
    private var requestedFocus: Bool?
    private var acknowledgedFocus: Bool?
    private var flush: (count: Int, deadline: ContinuousClock.Instant)?
    var onStatusChange: ((Bool) -> Void)?
    var isConnected: Bool { ready }

    init(board: NSPasteboard = .general) {
        clipboard = ClipboardMonitor(board: board)
        let toGuest = Pipe()
        let fromGuest = Pipe()
        attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: toGuest.fileHandleForReading,
                                                       fileHandleForWriting: fromGuest.fileHandleForWriting)
        channel = ClipboardChannel(reading: fromGuest.fileHandleForReading, writing: toGuest.fileHandleForWriting)
        channel.onFrame = { [weak self] in self?.receive($0) }
        channel.onClose = { [weak self] in
            let wasReady = self?.ready == true
            self?.ready = false
            self?.flush = nil
            self?.clipboard.stop()
            if wasReady { self?.onStatusChange?(false) }
        }
    }

    func setFocused(_ value: Bool) {
        guard focused != value else { return }
        focused = value
        if !value {
            clipboard.stop()
            if channel.discardPendingText() { clipboard.reset() }
            // Never let a late guest copy replace an unsent host copy.
            flush = acknowledgedFocus == true && !clipboard.hasPendingChange
                ? (clipboard.changeCount, .now + .milliseconds(500)) : nil
        } else if requestedFocus == true {
            startMonitoring()
        }
        updateFocus()
    }

    func stop() {
        channel.stop()
    }

    private func updateFocus() {
        // Serialize focus changes so a late response cannot reopen an old focus session.
        guard ready, requestedFocus == acknowledgedFocus, requestedFocus != focused else { return }
        requestedFocus = focused
        channel.send(.focus(focused))
        if focused { startMonitoring() }
    }

    private func startMonitoring() {
        pushHostChange()
        clipboard.start { [weak channel] in channel?.send(.text($0)) }
    }

    private func pushHostChange() {
        if let text = clipboard.takeChange() { channel.send(.text(text)) }
    }

    private func receive(_ frame: ClipboardFrame) {
        switch frame {
        case .ready:
            let changed = !ready
            ready = true
            requestedFocus = nil
            acknowledgedFocus = nil
            flush = nil
            channel.discardPendingText()
            clipboard.stop()
            clipboard.reset()
            if changed { onStatusChange?(true) }
            updateFocus()
        case .text(let text):
            if focused && requestedFocus == true && acknowledgedFocus == true {
                if clipboard.hasPendingChange { pushHostChange() }
                else { clipboard.apply(text) }
            } else if let flush, .now < flush.deadline, clipboard.changeCount == flush.count {
                clipboard.apply(text)
                self.flush?.count = clipboard.changeCount
            }
        case .focus(let value):
            guard requestedFocus == value, acknowledgedFocus != value else { return }
            acknowledgedFocus = value
            if !value { flush = nil }
            updateFocus()
        }
    }
}
