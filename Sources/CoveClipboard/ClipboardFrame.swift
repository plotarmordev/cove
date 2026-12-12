import Dispatch
import Foundation

package struct ClipboardText: Equatable {
    package static let maxBytes = 4_000_000
    package let string: String
    let bytes: Data

    package init?(_ string: String) {
        guard string.utf8.count <= Self.maxBytes else { return nil }
        self.string = string
        bytes = Data(string.utf8)
    }

    init?(bytes: Data) {
        guard let string = String(data: bytes, encoding: .utf8) else { return nil }
        self.string = string
        self.bytes = bytes
    }
}

package enum ClipboardFrame: Equatable {
    case text(ClipboardText), ready, focus(Bool)

    // Four big-endian 7-bit length bytes. High values are control messages.
    // FF can't appear in either the length or UTF-8, so the stream resyncs after an agent restart.
    fileprivate static let marker: UInt8 = 0xff
    fileprivate static let readyCode = 0x0fff_fffc
    fileprivate static let focusCode = 0x0fff_fffd
    fileprivate static let blurCode = 0x0fff_fffe

    package func encode() -> DispatchData {
        let code: Int
        switch self {
        case .text(let text): code = text.bytes.count
        case .ready: code = Self.readyCode
        case .focus(true): code = Self.focusCode
        case .focus(false): code = Self.blurCode
        }
        let header = [Self.marker, UInt8(code >> 21), UInt8(code >> 14 & 127),
                      UInt8(code >> 7 & 127), UInt8(code & 127)]
        var frame = header.withUnsafeBytes { DispatchData(bytes: $0) }
        if case .text(let text) = self, !text.bytes.isEmpty {
            frame.append(text.bytes.withUnsafeBytes { DispatchData(bytes: $0) })
        }
        return frame
    }

    var queueSlot: Int {
        switch self {
        case .text: 0
        case .ready: 1
        case .focus: 2
        }
    }
}

package struct ClipboardDecoder {
    private var collecting = false
    private var expected: Int?
    private var buffer = Data()

    package init() {}

    package mutating func receive(_ data: Data, emit: (ClipboardFrame) -> Void) {
        var bytes = data[...]
        while !bytes.isEmpty {
            let end = bytes.firstIndex(of: ClipboardFrame.marker) ?? bytes.endIndex
            if collecting { collect(bytes[..<end], emit: emit) }
            guard end != bytes.endIndex else { return }
            collecting = true
            expected = nil
            buffer = Data()
            bytes = bytes.dropFirst(end - bytes.startIndex + 1)
        }
    }

    private mutating func collect(_ input: Data, emit: (ClipboardFrame) -> Void) {
        var bytes = input
        if expected == nil {
            let count = min(4 - buffer.count, bytes.count)
            buffer.append(bytes.prefix(count))
            guard buffer.count == 4 else { return }
            bytes = bytes.dropFirst(count)
            let code = buffer.reduce(0) { ($0 << 7) | Int($1) }
            collecting = false
            guard buffer.allSatisfy({ $0 < 128 }) else { return }
            buffer = Data()
            switch code {
            case ClipboardFrame.readyCode: emit(.ready)
            case ClipboardFrame.focusCode: emit(.focus(true))
            case ClipboardFrame.blurCode: emit(.focus(false))
            case 0...ClipboardText.maxBytes:
                collecting = true
                expected = code
            default: break
            }
        }
        guard let expected else { return }
        buffer.append(bytes.prefix(expected - buffer.count))
        guard buffer.count == expected else { return }
        collecting = false
        if let text = ClipboardText(bytes: buffer) { emit(.text(text)) }
        buffer = Data()
    }
}
