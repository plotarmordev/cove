import AppKit
import CryptoKit

@MainActor
package final class ClipboardMonitor {
    private let board: NSPasteboard
    private var sampledCount: Int?
    private var syncedHash: SHA256.Digest?
    private var timer: Timer?

    package init(board: NSPasteboard = .general) { self.board = board }

    package var changeCount: Int { board.changeCount }
    package var hasPendingChange: Bool { sampledCount != changeCount }

    package func baseline() {
        sampledCount = changeCount
        syncedHash = nil
    }

    package func reset() {
        sampledCount = nil
        syncedHash = nil
    }

    package func takeChange() -> ClipboardText? {
        let count = board.changeCount
        guard sampledCount != count else { return nil }
        sampledCount = count
        guard let string = board.string(forType: .string), let text = ClipboardText(string) else { return nil }
        let hash = SHA256.hash(data: text.bytes)
        guard syncedHash != hash else { return nil }
        syncedHash = hash
        return text
    }

    package func apply(_ text: ClipboardText) {
        let count = board.changeCount
        let hash = SHA256.hash(data: text.bytes)
        guard sampledCount != count || syncedHash != hash else { return }
        if board.string(forType: .string)?.utf8.elementsEqual(text.string.utf8) != true {
            guard board.changeCount == count else { return }
            board.clearContents()
            board.setString(text.string, forType: .string)
        }
        syncedHash = hash
        sampledCount = board.changeCount
    }

    package func start(send: @escaping @MainActor (ClipboardText) -> Void) {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if let text = self?.takeChange() { send(text) }
            }
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    package func stop() {
        timer?.invalidate()
        timer = nil
    }
}
