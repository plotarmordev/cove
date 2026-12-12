import os
import Foundation

enum LumeService {
    enum ExternalAction: String {
        case attach, stop
    }

    static func perform(_ action: ExternalAction, on id: VMID, directory: LumeVMDirectory) async throws {
        guard let executable = detectExecutable() else { throw NativeVMError.missingLume }
        let version = try await installedVersion(at: executable)
        guard isSupportedVersion(version) else { throw NativeVMError.incompatibleLume }
        guard directory.status(configReadable: true) == .external else { throw NativeVMError.locked }
        let options = action == .attach ? ["--display", "native"] : ["--timeout", "15"]
        _ = try await invoke(executable, [action.rawValue, "--storage=\(directory.url.deletingLastPathComponent().path)"]
                              + options + ["--", id.name], timeout: 55)
    }

    /// Locates the `lume` CLI binary in standard user/Homebrew directories and `PATH`.
    static func detectExecutable() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let roots = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        for root in roots + path.split(separator: ":").filter({ $0.hasPrefix("/") }).map(String.init) {
            let candidate = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("lume")
            if FileManager.default.isExecutableFile(atPath: candidate.path),
               (try? candidate.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false { return candidate }
        }
        return nil
    }

    /// Runs `lume --version` and returns the trimmed version output.
    static func installedVersion(at executable: URL) async throws -> String {
        let output = try await invoke(executable, ["--version"], timeout: 4)
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns whether a reported Lume version string is supported by Cove (0.7.2+ in the 0.7 series).
    static func isSupportedVersion(_ version: String) -> Bool {
        let tokens = version.split(whereSeparator: \.isWhitespace)
        let raw: Substring
        switch tokens.count {
        case 1:
            raw = tokens[0]
        case 2 where tokens[0].lowercased() == "lume":
            raw = tokens[1]
        default:
            return false
        }
        let normalized = raw.first == "v" || raw.first == "V" ? raw.dropFirst() : raw
        let segments = normalized.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3,
              segments.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0 >= "0" && $0 <= "9" } }),
              let major = Int(segments[0]),
              let minor = Int(segments[1]),
              let patch = Int(segments[2]) else {
            return false
        }
        return major == 0 && minor == 7 && patch >= 2
    }

    private static func invoke(_ executable: URL, _ args: [String], timeout: Int) async throws -> Data {
        let invocation = LumeInvocation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    let process = Process()
                    process.executableURL = executable
                    process.arguments = args
                    var environment = ProcessInfo.processInfo.environment
                    environment["LUME_TELEMETRY_ENABLED"] = "0"
                    process.environment = environment
                    process.standardInput = FileHandle.nullDevice
                    process.standardError = FileHandle.nullDevice
                    let output = Pipe()
                    process.standardOutput = output
                    let verb = args[0]
                    do {
                        try invocation.checkCancellation()
                        try process.run()
                    } catch is CancellationError {
                        continuation.resume(throwing: CancellationError())
                        return
                    } catch {
                        continuation.resume(throwing: NativeVMError.command(verb))
                        return
                    }
                    invocation.didStart(process)
                    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                    timer.schedule(deadline: .now() + .seconds(timeout), leeway: .milliseconds(500))
                    timer.setEventHandler { invocation.interrupt(.timedOut) }
                    timer.activate()
                    // Drain while Lume runs so a large VM list cannot block on a full pipe.
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    timer.cancel()
                    switch invocation.didFinish() {
                    case .cancelled: continuation.resume(throwing: CancellationError())
                    case .timedOut: continuation.resume(throwing: NativeVMError.timedOut(verb))
                    case nil where process.terminationStatus != 0:
                        continuation.resume(throwing: NativeVMError.command(verb))
                    case nil: continuation.resume(returning: data)
                    }
                }
            }
        } onCancel: {
            DispatchQueue.global(qos: .utility).async { invocation.interrupt(.cancelled) }
        }
    }
}

private final class LumeInvocation: Sendable {
    enum Interruption { case cancelled, timedOut }
    private struct State: Sendable {
        var process: Process?
        var interruption: Interruption?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func checkCancellation() throws {
        if state.withLock({ $0.interruption != nil }) { throw CancellationError() }
    }

    func didStart(_ process: Process) {
        state.withLock {
            $0.process = process
            if $0.interruption != nil, process.isRunning { process.terminate() }
        }
    }

    func interrupt(_ reason: Interruption) {
        state.withLock {
            guard $0.interruption == nil else { return }
            $0.interruption = reason
            if let process = $0.process, process.isRunning { process.terminate() }
        }
    }

    func didFinish() -> Interruption? {
        state.withLock {
            $0.process = nil
            return $0.interruption
        }
    }
}
