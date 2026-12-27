import Darwin
import Foundation
import os

enum LumeCLIStatus: Equatable, Sendable {
    case checking
    case missing
    case incompatible(version: String)
    case ready(executable: URL, version: String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var executableURL: URL? {
        if case .ready(let url, _) = self { return url }
        return nil
    }

    var versionString: String? {
        switch self {
        case .ready(_, let version), .incompatible(let version): version
        case .checking, .missing: nil
        }
    }
}

struct LumeVersion: Equatable, Comparable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    var description: String { "\(major).\(minor).\(patch)" }

    /// Cove requires Lume 0.7.2 or newer within the 0.7 series.
    var isSupported: Bool {
        major == 0 && minor == 7 && patch >= 2
    }

    init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    init?(parsing raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.lowercased().hasPrefix("lume ") {
            text = String(text.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        }
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text = String(text.dropFirst())
        }
        let segments = text.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3 else { return nil }
        var values: [Int] = []
        values.reserveCapacity(3)
        for segment in segments {
            guard !segment.isEmpty, segment.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Int(segment) else { return nil }
            values.append(number)
        }
        self.major = values[0]
        self.minor = values[1]
        self.patch = values[2]
    }

    static func < (lhs: LumeVersion, rhs: LumeVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

protocol LumeCLIDetecting: Sendable {
    func detect() async -> LumeCLIStatus
}

struct LumeCLIDetector: LumeCLIDetecting, Sendable {
    static let installCommand = #"/bin/bash -c "$(curl -fsSL https://cua.ai/lume/install.sh)""#
    static let docsURL = URL(string: "https://cua.ai/docs/lume")!
    static let minimumSupportedVersion = "0.7.2"

    static func searchRoots(
        home: String = FileManager.default.homeDirectoryForCurrentUser.path,
        pathEnvironment: String = ProcessInfo.processInfo.environment["PATH"] ?? ""
    ) -> [String] {
        let standard = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        let fromPath = pathEnvironment
            .split(separator: ":")
            .map(String.init)
            .filter { $0.hasPrefix("/") }
        var seen: Set<String> = []
        var result: [String] = []
        for root in standard + fromPath where seen.insert(root).inserted {
            result.append(root)
        }
        return result
    }

    static func findExecutable(in roots: [String] = searchRoots()) -> URL? {
        let manager = FileManager.default
        for root in roots {
            let candidate = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("lume")
            if manager.isExecutableFile(atPath: candidate.path),
               (try? candidate.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false {
                return candidate
            }
        }
        return nil
    }

    static func parseVersion(_ raw: String) -> LumeVersion? {
        LumeVersion(parsing: raw)
    }

    static func isSupportedVersion(_ raw: String) -> Bool {
        parseVersion(raw)?.isSupported == true
    }

    static func status(forExecutable executable: URL?, versionOutput: String?) -> LumeCLIStatus {
        guard let executable else { return .missing }
        let trimmed = (versionOutput ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = parseVersion(trimmed) else {
            return .incompatible(version: trimmed.isEmpty ? "unknown" : trimmed)
        }
        return parsed.isSupported
            ? .ready(executable: executable, version: parsed.description)
            : .incompatible(version: parsed.description)
    }

    func detect() async -> LumeCLIStatus {
        guard let executable = Self.findExecutable() else { return .missing }
        let output = await Self.readVersion(at: executable, timeoutSeconds: 4)
        return Self.status(forExecutable: executable, versionOutput: output)
    }

    private static func readVersion(at executable: URL, timeoutSeconds: Int) async -> String? {
        let box = ProvisioningProcessBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    let process = Process()
                    process.executableURL = executable
                    process.arguments = ["--version"]
                    var env = ProcessInfo.processInfo.environment
                    env["LUME_TELEMETRY_ENABLED"] = "0"
                    process.environment = env
                    process.standardInput = FileHandle.nullDevice
                    let pipe = Pipe()
                    process.standardOutput = pipe
                    process.standardError = pipe
                    do {
                        guard !box.isInterrupted else {
                            continuation.resume(returning: nil)
                            return
                        }
                        try process.run()
                    } catch {
                        continuation.resume(returning: nil)
                        return
                    }
                    box.didStart(process)
                    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                    timer.schedule(deadline: .now() + .seconds(timeoutSeconds), leeway: .milliseconds(250))
                    timer.setEventHandler { box.interrupt() }
                    timer.activate()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    timer.cancel()
                    let interrupted = box.didFinish()
                    guard !interrupted, process.terminationStatus == 0 else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: String(decoding: data, as: UTF8.self))
                }
            }
        } onCancel: {
            DispatchQueue.global(qos: .utility).async { box.interrupt() }
        }
    }
}

enum InitialBoxOS: String, CaseIterable, Identifiable, Equatable, Sendable {
    case macOS = "macOS"
    case linux = "Linux"

    var id: String { rawValue }

    var lumeArgument: String {
        switch self {
        case .macOS: "macOS"
        case .linux: "linux"
        }
    }

    var defaultDiskGB: Int {
        switch self {
        case .macOS: 64
        case .linux: 32
        }
    }

    var minimumDiskGB: Int {
        switch self {
        case .macOS: 40
        case .linux: 20
        }
    }

    var diskOptionsGB: [Int] {
        switch self {
        case .macOS: [50, 64, 100, 128]
        case .linux: [24, 32, 50, 80]
        }
    }

    var defaultImageReference: String {
        switch self {
        case .macOS: "macos-sequoia-vanilla:latest"
        case .linux: "ubuntu-noble-vanilla:latest"
        }
    }

    var symbolName: String {
        switch self {
        case .macOS: "desktopcomputer"
        case .linux: "terminal"
        }
    }
}

enum InitialBoxMode: Equatable, Hashable, Sendable {
    case createFresh
    case pullImage(reference: String)

    var isPullImage: Bool {
        if case .pullImage = self { return true }
        return false
    }
}

enum InitialBoxModeKind: String, CaseIterable, Identifiable, Sendable {
    case createFresh = "Fresh Install"
    case pullImage = "Pull Image"

    var id: String { rawValue }
}

enum InitialBoxValidationError: LocalizedError, Equatable, Sendable {
    case emptyName
    case invalidName
    case duplicateName(String)
    case emptyImageReference
    case invalidImageReference
    case invalidDiskSize(minimumGB: Int, maximumGB: Int)
    case diskTooSmall(minimumGB: Int)
    case diskTooLarge(maximumGB: Int)
    case invalidCPUCount(ClosedRange<Int>)
    case invalidMemoryGB(minimumGB: Int, maximumGB: Int)
    case unsupportedHostResources

    var errorDescription: String? {
        switch self {
        case .emptyName:
            "Enter a name for your sandbox."
        case .invalidName:
            "Use letters, numbers, hyphens, or underscores. Names cannot start with ‘.’ or ‘-’ or include slashes or colons."
        case .duplicateName(let name):
            "A sandbox named ‘\(name)’ already exists."
        case .emptyImageReference:
            "Enter an image reference to pull, such as macos-sequoia-vanilla:latest."
        case .invalidImageReference:
            "Image references cannot start with ‘-’ or contain spaces."
        case .invalidDiskSize(let minimum, let maximum):
            "Enter a whole disk size between \(minimum) and \(maximum) GB."
        case .diskTooSmall(let minimum):
            "Disk size must be at least \(minimum) GB."
        case .diskTooLarge(let maximum):
            "Disk size must be \(maximum) GB or less."
        case .invalidCPUCount(let range):
            "CPU cores must be between \(range.lowerBound) and \(range.upperBound)."
        case .invalidMemoryGB(let minimum, let maximum):
            "Memory must be between \(minimum) and \(maximum) GB."
        case .unsupportedHostResources:
            "This Mac does not have enough available memory to create a sandbox."
        }
    }
}

struct InitialBoxSpec: Equatable, Sendable {
    static let defaultDisplay = Resolution(1512, 982)!
    static let maximumDiskGB = 2000

    var name: String
    var os: InitialBoxOS
    var mode: InitialBoxMode
    var cpuCount: Int
    var memoryGB: Int
    var diskGB: Int
    var display: Resolution
    var unattendedPreset: String?

    init(
        name: String = "sandbox-1",
        os: InitialBoxOS = .macOS,
        mode: InitialBoxMode = .createFresh,
        cpuCount: Int? = nil,
        memoryGB: Int? = nil,
        diskGB: Int? = nil,
        limits: VMResourceLimits = .host,
        display: Resolution = InitialBoxSpec.defaultDisplay,
        unattendedPreset: String? = nil
    ) {
        let balanced = limits.allocation(for: .balanced)
        self.name = name
        self.os = os
        self.mode = mode
        self.cpuCount = cpuCount ?? balanced?.cores ?? limits.cores.lowerBound
        self.memoryGB = memoryGB ?? balanced?.memoryGB ?? limits.memoryGB.first ?? 4
        self.diskGB = diskGB ?? os.defaultDiskGB
        self.display = display
        self.unattendedPreset = unattendedPreset
    }

    /// Parses a user-typed disk size string (e.g. `"64"`, `" 128 GB "`) into a positive whole GB count.
    static func parseDiskGB(_ raw: String) -> Int? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasSuffix("gb") {
            trimmed = String(trimmed.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        guard let value = Int(trimmed), value > 0 else { return nil }
        return value
    }

    var normalizedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `lume create --os linux` creates a blank ARM64 EFI disk that needs an installer ISO mounted on first boot.
    var requiresInstallerMount: Bool {
        os == .linux && !mode.isPullImage
    }

    func validate(existingNames: Set<String>, limits: VMResourceLimits = .host) -> InitialBoxValidationError? {
        let candidate = normalizedName
        guard !candidate.isEmpty else { return .emptyName }
        guard VMID.validName(candidate),
              candidate.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return .invalidName
        }
        if existingNames.contains(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame }) {
            return .duplicateName(candidate)
        }
        switch mode {
        case .createFresh:
            guard let minMemory = limits.memoryGB.first, let maxMemory = limits.memoryGB.last else {
                return .unsupportedHostResources
            }
            guard limits.cores.contains(cpuCount) else {
                return .invalidCPUCount(limits.cores)
            }
            guard (minMemory...maxMemory).contains(memoryGB) else {
                return .invalidMemoryGB(minimumGB: minMemory, maximumGB: maxMemory)
            }
            guard diskGB >= os.minimumDiskGB else {
                return .diskTooSmall(minimumGB: os.minimumDiskGB)
            }
            guard diskGB <= Self.maximumDiskGB else {
                return .diskTooLarge(maximumGB: Self.maximumDiskGB)
            }
        case .pullImage(let rawRef):
            let ref = rawRef.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ref.isEmpty else { return .emptyImageReference }
            guard !ref.hasPrefix("-"),
                  ref.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  ref.rangeOfCharacter(from: .controlCharacters) == nil else {
                return .invalidImageReference
            }
        }
        return nil
    }
}

enum LumeProvisioningError: LocalizedError, Equatable, Sendable {
    case missingLume
    case incompatibleLume(String)
    case validation(InitialBoxValidationError)
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .missingLume:
            "Lume was not found on this Mac. Install Lume and check again."
        case .incompatibleLume(let version):
            "Lume \(version) is not supported. Cove requires Lume \(LumeCLIDetector.minimumSupportedVersion) or newer in the 0.7 series."
        case .validation(let error):
            error.errorDescription
        case .cancelled:
            "Sandbox creation was cancelled."
        case .failed(let message):
            message
        }
    }
}

enum LumeProvisioningCommand {
    /// Builds exact Lume 0.7.2 CLI arguments for creating or pulling a sandbox.
    static func arguments(
        for spec: InitialBoxSpec,
        limits: VMResourceLimits = .host,
        storageRoot: URL = NativeVMStore().root
    ) throws -> [String] {
        if let issue = spec.validate(existingNames: [], limits: limits) {
            throw LumeProvisioningError.validation(issue)
        }
        let name = spec.normalizedName
        switch spec.mode {
        case .pullImage(let rawReference):
            let imageRef = rawReference.trimmingCharacters(in: .whitespacesAndNewlines)
            return ["pull", imageRef, name, "--storage", storageRoot.path]
        case .createFresh:
            var args = [
                "create", name,
                "--os", spec.os.lumeArgument,
                "--cpu", "\(spec.cpuCount)",
                "--memory", "\(spec.memoryGB)GB",
                "--disk-size", "\(spec.diskGB)GB",
                "--display", "\(spec.display)",
            ]
            if spec.os == .macOS {
                args += ["--ipsw", "latest"]
            }
            args += ["--storage", storageRoot.path]
            if spec.os == .macOS,
               let preset = spec.unattendedPreset?.trimmingCharacters(in: .whitespacesAndNewlines),
               !preset.isEmpty {
                args += ["--unattended", preset]
            }
            return args
        }
    }
}

struct LumeProgressUpdate: Equatable, Sendable {
    let fraction: Double?
    let phase: String?
    let rawLine: String
}

enum LumeProgressParser {
    private static let ansiPattern = "\u{001B}\\[[0-9;?]*[ -/]*[@-~]"
    private static let percentagePattern = #"(?<![0-9.])(\d{1,3}(?:\.\d+)?)\s*%"#
    private static let barPattern = #"\[[=#>\-\.\s█▓▒░━╸╺]+\]"#
    private static let spinnerPrefixCharacters = CharacterSet(charactersIn: "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏|/\\-•· ")

    static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: ansiPattern, with: "", options: .regularExpression)
    }

    static func parse(line rawLine: String) -> LumeProgressUpdate? {
        let cleaned = stripANSI(rawLine)
            .replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if isDecorativeNoise(cleaned) { return nil }

        let fraction = extractFraction(from: cleaned)
        let phase = extractPhase(from: cleaned)
        guard fraction != nil || phase != nil else { return nil }
        return LumeProgressUpdate(fraction: fraction, phase: phase, rawLine: cleaned)
    }

    static func summarizeError(exitCode: Int32, recentLines: [String]) -> String {
        let cleaned = recentLines
            .map { stripANSI($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !isDecorativeNoise($0) && !isStackTraceLine($0) }

        let joined = cleaned.joined(separator: " ").lowercased()
        if joined.contains("already exists") {
            return "A sandbox with that name already exists in Lume storage."
        }
        if joined.contains("no space left") || joined.contains("disk full") || joined.contains("insufficient space") {
            return "Not enough free disk space to create this sandbox."
        }
        if joined.contains("could not resolve host")
            || joined.contains("network is unreachable")
            || joined.contains("offline")
            || joined.contains("timed out")
            || joined.contains("connection refused") {
            return "Network connection failed while downloading the sandbox image. Check your internet connection and try again."
        }
        if joined.contains("manifest unknown") || joined.contains("not found") && joined.contains("image") {
            return "Could not find that image reference. Verify the image name and tag and try again."
        }
        if joined.contains("permission denied") {
            return "Lume could not write to its storage directory due to a permissions error."
        }

        if let errorLine = cleaned.last(where: { $0.lowercased().hasPrefix("error:") }) {
            let trimmed = String(errorLine.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                return clampMessage(trimmed)
            }
        }
        if let lastUseful = cleaned.last {
            return clampMessage(lastUseful)
        }
        return "Lume exited with status \(exitCode). Try again or run the command in Terminal for details."
    }

    private static func extractFraction(from text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: percentagePattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let numberRange = Range(match.range(at: 1), in: text),
              let percent = Double(text[numberRange]) else { return nil }
        return min(1.0, max(0.0, percent / 100.0))
    }

    private static func extractPhase(from text: String) -> String? {
        var working = text.replacingOccurrences(of: barPattern, with: " ", options: .regularExpression)
        working = working.replacingOccurrences(of: percentagePattern, with: " ", options: .regularExpression)
        working = working
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        working = working.trimmingCharacters(in: spinnerPrefixCharacters)
        working = working.trimmingCharacters(in: CharacterSet(charactersIn: ":- "))
        guard !working.isEmpty, !isDecorativeNoise(working) else { return nil }
        return clampMessage(working, limit: 120)
    }

    private static func isDecorativeNoise(_ text: String) -> Bool {
        let stripped = text.trimmingCharacters(in: CharacterSet(charactersIn: "=-_*~#.|\\/[]()⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏█▓▒░━╸╺ "))
        return stripped.isEmpty
    }

    private static func isStackTraceLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        if lower.hasPrefix("fatal error:")
            || lower.hasPrefix("stack dump")
            || lower.hasPrefix("thread ")
            || lower.hasPrefix("backtrace")
            || lower.hasPrefix("assertion failed")
            || lower.contains("0x0000")
            || lower.contains(".swift:") {
            return true
        }
        // Mach-O backtrace frame: e.g. "0   lume   0x104..."
        if line.range(of: #"^\d+\s+\S+\s+0x[0-9a-fA-F]+"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func clampMessage(_ text: String, limit: Int = 180) -> String {
        guard text.count > limit else { return text }
        let idx = text.index(text.startIndex, offsetBy: limit - 1)
        return String(text[..<idx]).trimmingCharacters(in: .whitespaces) + "…"
    }
}

protocol LumeProvisioningRunning: Sendable {
    func run(
        executable: URL, spec: InitialBoxSpec, limits: VMResourceLimits, storageRoot: URL,
        onProgress: @escaping @Sendable (LumeProgressUpdate) -> Void
    ) async throws
}

struct LumeProvisioningRunner: LumeProvisioningRunning, Sendable {
    func run(
        executable: URL, spec: InitialBoxSpec, limits: VMResourceLimits, storageRoot: URL,
        onProgress: @escaping @Sendable (LumeProgressUpdate) -> Void
    ) async throws {
        func provision(in root: URL) async throws {
            let arguments = try LumeProvisioningCommand.arguments(for: spec, limits: limits, storageRoot: root)
            try await run(executable: executable, arguments: arguments, onProgress: onProgress)
        }
        guard spec.mode == .createFresh else { return try await provision(in: storageRoot) }

        // Lume writes a provisioning marker before installation and leaves it behind on SIGTERM.
        // Stage privately so cancellation never has to delete a VM by its user-chosen name.
        let manager = FileManager.default
        let target = try NativeVMStore(root: storageRoot).directory(for: VMID(name: spec.normalizedName))
        guard !manager.fileExists(atPath: target.url.path) else {
            throw InitialBoxValidationError.duplicateName(spec.normalizedName)
        }
        let stage = storageRoot.appendingPathComponent(".cove-create-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        try manager.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: stage) }

        try await provision(in: stage)
        try Task.checkCancellation()
        let created = stage.appendingPathComponent(spec.normalizedName, isDirectory: true)
        guard renamex_np(created.path, target.url.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw InitialBoxValidationError.duplicateName(spec.normalizedName) }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func run(
        executable: URL,
        arguments: [String],
        onProgress: @escaping @Sendable (LumeProgressUpdate) -> Void
    ) async throws {
        let box = ProvisioningProcessBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = executable
                    process.arguments = arguments
                    var env = ProcessInfo.processInfo.environment
                    env["LUME_TELEMETRY_ENABLED"] = "0"
                    process.environment = env
                    process.standardInput = FileHandle.nullDevice

                    let outputPipe = Pipe()
                    process.standardOutput = outputPipe
                    process.standardError = outputPipe

                    do {
                        if box.isInterrupted {
                            continuation.resume(throwing: LumeProvisioningError.cancelled)
                            return
                        }
                        try process.run()
                    } catch {
                        continuation.resume(throwing: LumeProvisioningError.failed(
                            "Cove could not launch Lume at \(executable.path)."
                        ))
                        return
                    }

                    box.didStart(process)
                    // Close the parent's write end so availableData observes EOF when the child exits.
                    try? outputPipe.fileHandleForWriting.close()

                    let reader = outputPipe.fileHandleForReading
                    var buffer = Data()
                    var recentLines: [String] = []

                    func emitLine(_ raw: String) {
                        let cleaned = LumeProgressParser.stripANSI(raw)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !cleaned.isEmpty {
                            recentLines.append(cleaned)
                            if recentLines.count > 25 { recentLines.removeFirst() }
                        }
                        if let update = LumeProgressParser.parse(line: raw) {
                            onProgress(update)
                        }
                    }

                    while true {
                        let chunk = reader.availableData
                        if chunk.isEmpty { break }
                        buffer.append(chunk)
                        while let splitIndex = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                            let lineData = buffer.subdata(in: buffer.startIndex..<splitIndex)
                            buffer.removeSubrange(buffer.startIndex...splitIndex)
                            if !lineData.isEmpty {
                                emitLine(String(decoding: lineData, as: UTF8.self))
                            }
                        }
                    }
                    if !buffer.isEmpty {
                        emitLine(String(decoding: buffer, as: UTF8.self))
                    }

                    process.waitUntilExit()
                    let interrupted = box.didFinish()
                    if interrupted {
                        continuation.resume(throwing: LumeProvisioningError.cancelled)
                    } else if process.terminationStatus != 0 {
                        let summary = LumeProgressParser.summarizeError(
                            exitCode: process.terminationStatus,
                            recentLines: recentLines
                        )
                        continuation.resume(throwing: LumeProvisioningError.failed(summary))
                    } else {
                        continuation.resume()
                    }
                }
            }
        } onCancel: {
            DispatchQueue.global(qos: .userInitiated).async { box.interrupt() }
        }
    }
}

private final class ProvisioningProcessBox: Sendable {
    private struct State: Sendable {
        var process: Process?
        var interrupted = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var isInterrupted: Bool {
        state.withLock { $0.interrupted }
    }

    func didStart(_ process: Process) {
        let shouldStop: Bool = state.withLock {
            $0.process = process
            return $0.interrupted
        }
        if shouldStop {
            terminateCleanly(process)
        }
    }

    func interrupt() {
        let running: Process? = state.withLock {
            guard !$0.interrupted else { return nil }
            $0.interrupted = true
            return $0.process
        }
        if let running {
            terminateCleanly(running)
        }
    }

    func didFinish() -> Bool {
        state.withLock {
            $0.process = nil
            return $0.interrupted
        }
    }

    private func terminateCleanly(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(2)) {
            if process.isRunning, pid > 0 {
                kill(pid, SIGKILL)
            }
        }
    }
}
