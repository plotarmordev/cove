import AppKit
import Darwin

package func openRawClipboardTTY(_ path: String) throws -> FileHandle {
    let fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    do {
        var settings = termios()
        guard tcgetattr(fd, &settings) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        cfmakeraw(&settings)
        settings.c_cflag |= tcflag_t(CLOCAL | CREAD)
        guard tcsetattr(fd, TCSANOW, &settings) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    } catch {
        close(fd)
        throw error
    }
}

@MainActor
package final class GuestClipboard {
    private let channel: ClipboardChannel
    private let clipboard: ClipboardMonitor
    private var focused = false

    package init(channel: ClipboardChannel, board: NSPasteboard = .general, onClose: @escaping () -> Void) {
        self.channel = channel
        clipboard = ClipboardMonitor(board: board)
        channel.onFrame = { [weak self] in self?.receive($0) }
        channel.onClose = { [weak self] in
            self?.clipboard.stop()
            onClose()
        }
        channel.send(.ready)
    }

    private func receive(_ frame: ClipboardFrame) {
        switch frame {
        case .focus(let value):
            if value != focused {
                focused = value
                if value {
                    clipboard.baseline()
                    clipboard.start { [weak channel] in channel?.send(.text($0)) }
                } else {
                    clipboard.stop()
                    if let text = clipboard.takeChange() { channel.send(.text(text)) }
                }
            }
            // All guest clipboard data for this focus session precedes its blur reply.
            channel.send(.focus(value))
        case .text(let text):
            if focused { clipboard.apply(text) }
        case .ready: break
        }
    }
}
