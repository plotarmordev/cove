import Darwin
import Dispatch
import Foundation

@MainActor
package final class ClipboardChannel {
    private let reader: DispatchIO
    private let writer: DispatchIO
    private var decoder = ClipboardDecoder()
    private var pending: [ClipboardFrame] = []
    private var writing = false
    private var closed = false
    package var onFrame: ((ClipboardFrame) -> Void)?
    package var onClose: (() -> Void)?

    package init(reading: FileHandle, writing: FileHandle) {
        _ = fcntl(writing.fileDescriptor, F_SETNOSIGPIPE, 1)
        reader = DispatchIO(type: .stream, fileDescriptor: reading.fileDescriptor, queue: .main) { _ in
            withExtendedLifetime(reading) {}
        }
        writer = DispatchIO(type: .stream, fileDescriptor: writing.fileDescriptor, queue: .main) { _ in
            withExtendedLifetime(writing) {}
        }
        reader.setLimit(lowWater: 1)
        reader.setLimit(highWater: 64 * 1024)
        reader.read(offset: 0, length: Int.max, queue: .main) { [weak self] done, data, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let data, !data.isEmpty {
                    self.decoder.receive(Data(data)) { self.onFrame?($0) }
                }
                if done || error != 0 { self.stop() }
            }
        }
    }

    package func send(_ frame: ClipboardFrame) {
        guard !closed else { return }
        if writing {
            // A stalled guest cannot build up an unbounded queue of host clipboard copies.
            pending.removeAll { $0.queueSlot == frame.queueSlot }
            pending.append(frame)
        } else {
            write(frame)
        }
    }

    @discardableResult
    package func discardPendingText() -> Bool {
        guard let index = pending.firstIndex(where: { if case .text = $0 { true } else { false } }) else { return false }
        pending.remove(at: index)
        return true
    }

    package func stop() {
        guard !closed else { return }
        closed = true
        pending.removeAll()
        reader.close(flags: .stop)
        writer.close(flags: .stop)
        onClose?()
    }

    private func write(_ frame: ClipboardFrame) {
        writing = true
        writer.write(offset: 0, data: frame.encode(), queue: .main) { [weak self] done, _, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if error != 0 { self.stop() }
                else if done {
                    self.writing = false
                    if !self.pending.isEmpty { self.write(self.pending.removeFirst()) }
                }
            }
        }
    }
}
