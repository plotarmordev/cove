import AppKit
import Carbon.HIToolbox
import Foundation
import Virtualization

struct ClipboardKeystroke: Equatable, Sendable {
    let keyCode: UInt16
    let needsShift: Bool
    let characters: String
    let charactersIgnoringModifiers: String
}

enum ClipboardTypingError: LocalizedError, Equatable, Sendable {
    case emptyClipboard
    case tooLong(limit: Int)
    case unsupportedCharacters
    case vmNotRunning

    var errorDescription: String? {
        switch self {
        case .emptyClipboard:
            "Clipboard is empty."
        case .tooLong(let limit):
            "Clipboard text is too long to type (limit: \(limit) characters). Use Clipboard Sync for larger text."
        case .unsupportedCharacters:
            "Type Clipboard supports plain ASCII text. Use Clipboard Sync for Unicode."
        case .vmNotRunning:
            "Start this sandbox in Cove first to type clipboard text."
        }
    }
}

/// Pure encoder mapping plain ASCII text, tabs, and newlines to US ANSI macOS virtual key codes
/// for synthetic keystroke delivery directly to Cove's own `VZVirtualMachineView` (zero TCC needed).
enum ClipboardKeystrokeEncoder {
    static let maxCharacters = 4096

    static func encode(_ raw: String) -> Result<[ClipboardKeystroke], ClipboardTypingError> {
        guard !raw.isEmpty else { return .failure(.emptyClipboard) }
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard normalized.count <= maxCharacters else {
            return .failure(.tooLong(limit: maxCharacters))
        }
        var keystrokes: [ClipboardKeystroke] = []
        keystrokes.reserveCapacity(normalized.count)
        for scalar in normalized.unicodeScalars {
            guard let mapped = keystroke(for: scalar) else {
                return .failure(.unsupportedCharacters)
            }
            keystrokes.append(mapped)
        }
        return .success(keystrokes)
    }

    private static func keystroke(for scalar: Unicode.Scalar) -> ClipboardKeystroke? {
        switch scalar {
        case "\n":
            return ClipboardKeystroke(keyCode: UInt16(kVK_Return), needsShift: false,
                                      characters: "\r", charactersIgnoringModifiers: "\r")
        case "\t":
            return ClipboardKeystroke(keyCode: UInt16(kVK_Tab), needsShift: false,
                                      characters: "\t", charactersIgnoringModifiers: "\t")
        case " ":
            return ClipboardKeystroke(keyCode: UInt16(kVK_Space), needsShift: false,
                                      characters: " ", charactersIgnoringModifiers: " ")
        default:
            break
        }
        guard scalar.value >= 0x21, scalar.value <= 0x7E else { return nil }
        let ch = String(scalar)
        if let (code, shifted, base) = asciiMap[ch] {
            return ClipboardKeystroke(keyCode: UInt16(code), needsShift: shifted,
                                      characters: ch, charactersIgnoringModifiers: base)
        }
        return nil
    }

    // Complete US ANSI key map for printable ASCII (0x21...0x7E).
    private static let asciiMap: [String: (Int, Bool, String)] = [
        "a": (kVK_ANSI_A, false, "a"), "A": (kVK_ANSI_A, true, "a"),
        "b": (kVK_ANSI_B, false, "b"), "B": (kVK_ANSI_B, true, "b"),
        "c": (kVK_ANSI_C, false, "c"), "C": (kVK_ANSI_C, true, "c"),
        "d": (kVK_ANSI_D, false, "d"), "D": (kVK_ANSI_D, true, "d"),
        "e": (kVK_ANSI_E, false, "e"), "E": (kVK_ANSI_E, true, "e"),
        "f": (kVK_ANSI_F, false, "f"), "F": (kVK_ANSI_F, true, "f"),
        "g": (kVK_ANSI_G, false, "g"), "G": (kVK_ANSI_G, true, "g"),
        "h": (kVK_ANSI_H, false, "h"), "H": (kVK_ANSI_H, true, "h"),
        "i": (kVK_ANSI_I, false, "i"), "I": (kVK_ANSI_I, true, "i"),
        "j": (kVK_ANSI_J, false, "j"), "J": (kVK_ANSI_J, true, "j"),
        "k": (kVK_ANSI_K, false, "k"), "K": (kVK_ANSI_K, true, "k"),
        "l": (kVK_ANSI_L, false, "l"), "L": (kVK_ANSI_L, true, "l"),
        "m": (kVK_ANSI_M, false, "m"), "M": (kVK_ANSI_M, true, "m"),
        "n": (kVK_ANSI_N, false, "n"), "N": (kVK_ANSI_N, true, "n"),
        "o": (kVK_ANSI_O, false, "o"), "O": (kVK_ANSI_O, true, "o"),
        "p": (kVK_ANSI_P, false, "p"), "P": (kVK_ANSI_P, true, "p"),
        "q": (kVK_ANSI_Q, false, "q"), "Q": (kVK_ANSI_Q, true, "q"),
        "r": (kVK_ANSI_R, false, "r"), "R": (kVK_ANSI_R, true, "r"),
        "s": (kVK_ANSI_S, false, "s"), "S": (kVK_ANSI_S, true, "s"),
        "t": (kVK_ANSI_T, false, "t"), "T": (kVK_ANSI_T, true, "t"),
        "u": (kVK_ANSI_U, false, "u"), "U": (kVK_ANSI_U, true, "u"),
        "v": (kVK_ANSI_V, false, "v"), "V": (kVK_ANSI_V, true, "v"),
        "w": (kVK_ANSI_W, false, "w"), "W": (kVK_ANSI_W, true, "w"),
        "x": (kVK_ANSI_X, false, "x"), "X": (kVK_ANSI_X, true, "x"),
        "y": (kVK_ANSI_Y, false, "y"), "Y": (kVK_ANSI_Y, true, "y"),
        "z": (kVK_ANSI_Z, false, "z"), "Z": (kVK_ANSI_Z, true, "z"),
        "0": (kVK_ANSI_0, false, "0"), ")": (kVK_ANSI_0, true, "0"),
        "1": (kVK_ANSI_1, false, "1"), "!": (kVK_ANSI_1, true, "1"),
        "2": (kVK_ANSI_2, false, "2"), "@": (kVK_ANSI_2, true, "2"),
        "3": (kVK_ANSI_3, false, "3"), "#": (kVK_ANSI_3, true, "3"),
        "4": (kVK_ANSI_4, false, "4"), "$": (kVK_ANSI_4, true, "4"),
        "5": (kVK_ANSI_5, false, "5"), "%": (kVK_ANSI_5, true, "5"),
        "6": (kVK_ANSI_6, false, "6"), "^": (kVK_ANSI_6, true, "6"),
        "7": (kVK_ANSI_7, false, "7"), "&": (kVK_ANSI_7, true, "7"),
        "8": (kVK_ANSI_8, false, "8"), "*": (kVK_ANSI_8, true, "8"),
        "9": (kVK_ANSI_9, false, "9"), "(": (kVK_ANSI_9, true, "9"),
        "-": (kVK_ANSI_Minus, false, "-"), "_": (kVK_ANSI_Minus, true, "-"),
        "=": (kVK_ANSI_Equal, false, "="), "+": (kVK_ANSI_Equal, true, "="),
        "[": (kVK_ANSI_LeftBracket, false, "["), "{": (kVK_ANSI_LeftBracket, true, "["),
        "]": (kVK_ANSI_RightBracket, false, "]"), "}": (kVK_ANSI_RightBracket, true, "]"),
        "\\": (kVK_ANSI_Backslash, false, "\\"), "|": (kVK_ANSI_Backslash, true, "\\"),
        ";": (kVK_ANSI_Semicolon, false, ";"), ":": (kVK_ANSI_Semicolon, true, ";"),
        "'": (kVK_ANSI_Quote, false, "'"), "\"": (kVK_ANSI_Quote, true, "'"),
        ",": (kVK_ANSI_Comma, false, ","), "<": (kVK_ANSI_Comma, true, ","),
        ".": (kVK_ANSI_Period, false, "."), ">": (kVK_ANSI_Period, true, "."),
        "/": (kVK_ANSI_Slash, false, "/"), "?": (kVK_ANSI_Slash, true, "/"),
        "`": (kVK_ANSI_Grave, false, "`"), "~": (kVK_ANSI_Grave, true, "`"),
    ]
}

@MainActor
final class ClipboardTyper {
    private var typingTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    var isTyping: Bool { typingTask != nil }

    func cancel() {
        generation &+= 1
        typingTask?.cancel()
        typingTask = nil
    }

    func type(_ text: String, into view: VZVirtualMachineView, window: NSWindow) -> Result<Void, ClipboardTypingError> {
        cancel()
        switch ClipboardKeystrokeEncoder.encode(text) {
        case .failure(let error):
            return .failure(error)
        case .success(let keystrokes):
            generation &+= 1
            let token = generation
            typingTask = Task { @MainActor [weak self, weak view, weak window] in
                defer {
                    if self?.generation == token {
                        self?.typingTask = nil
                    }
                }
                // Give window activation a brief moment so the guest receives the very first character.
                try? await Task.sleep(for: .milliseconds(40))
                for stroke in keystrokes {
                    guard !Task.isCancelled,
                          self?.generation == token,
                          let view,
                          let window,
                          NSApp.isActive,
                          window.isKeyWindow,
                          window.isVisible else { break }
                    Self.deliver(stroke, to: view, windowNumber: window.windowNumber)
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
            return .success(())
        }
    }

    static func deliver(_ stroke: ClipboardKeystroke, to view: VZVirtualMachineView, windowNumber: Int) {
        let timestamp = ProcessInfo.processInfo.systemUptime
        // The VM keyboard needs a physical modifier transition, not just flags on the character.
        let flags: NSEvent.ModifierFlags = stroke.needsShift
            ? [.shift, .init(rawValue: UInt(NX_DEVICELSHIFTKEYMASK))] : []
        func setShift(_ pressed: Bool) {
            guard stroke.needsShift, let event = NSEvent.keyEvent(
                with: .flagsChanged, location: .zero, modifierFlags: pressed ? flags : [],
                timestamp: pressed ? timestamp : timestamp + 0.002, windowNumber: windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(kVK_Shift)
            ) else { return }
            view.flagsChanged(with: event)
        }
        setShift(true)
        defer { setShift(false) }
        if let down = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: timestamp,
            windowNumber: windowNumber,
            context: nil,
            characters: stroke.characters,
            charactersIgnoringModifiers: stroke.charactersIgnoringModifiers,
            isARepeat: false,
            keyCode: stroke.keyCode
        ) {
            view.keyDown(with: down)
        }
        if let up = NSEvent.keyEvent(
            with: .keyUp,
            location: .zero,
            modifierFlags: flags,
            timestamp: timestamp + 0.002,
            windowNumber: windowNumber,
            context: nil,
            characters: stroke.characters,
            charactersIgnoringModifiers: stroke.charactersIgnoringModifiers,
            isARepeat: false,
            keyCode: stroke.keyCode
        ) {
            view.keyUp(with: up)
        }
    }
}
