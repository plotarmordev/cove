import AppKit

@MainActor
package final class ClipboardMonitor {
    private static let privateTypes = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]
        .map { NSPasteboard.PasteboardType($0) }
    private let board: NSPasteboard
    private var sampledCount: Int?
    private var timer: Timer?

    package init(board: NSPasteboard = .general) { self.board = board }

    package var changeCount: Int { board.changeCount }
    package var hasPendingChange: Bool { sampledCount != changeCount }

    package func baseline() {
        sampledCount = changeCount
    }

    package func reset() {
        sampledCount = nil
    }

    package func takeChange() -> ClipboardText? {
        let count = board.changeCount
        guard sampledCount != count else { return nil }
        sampledCount = count
        // A new copy of the same text can replace an image on the other side.
        guard board.availableType(from: Self.privateTypes) == nil,
              let string = board.string(forType: .string), board.changeCount == count else { return nil }
        return ClipboardText(string)
    }

    package func apply(_ text: ClipboardText) {
        let count = board.changeCount
        if board.string(forType: .string)?.utf8.elementsEqual(text.string.utf8) != true {
            guard board.changeCount == count else { return }
            board.clearContents()
            board.setString(text.string, forType: .string)
        }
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
