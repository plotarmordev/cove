import Foundation
import os
import Testing
@testable import Cove

// MARK: - Test Doubles

private final class MockLumeDetector: LumeCLIDetecting, Sendable {
    private let statuses: OSAllocatedUnfairLock<[LumeCLIStatus]>

    init(_ sequence: [LumeCLIStatus]) {
        self.statuses = OSAllocatedUnfairLock(initialState: sequence)
    }

    func detect() async -> LumeCLIStatus {
        statuses.withLock { list in
            guard list.count > 1 else { return list.first ?? .missing }
            return list.removeFirst()
        }
    }
}

private final class MockProvisioningRunner: LumeProvisioningRunning, Sendable {
    enum Behavior: Sendable {
        case succeed(updates: [LumeProgressUpdate])
        case fail(Error)
        case hangUntilCancelled
        case hangUntilCancelledWithTeardown(Duration)
    }

    struct Invocation: Equatable, Sendable {
        let executable: URL
        let arguments: [String]
    }

    private let behavior: Behavior
    private let recorded = OSAllocatedUnfairLock(initialState: [Invocation]())

    init(_ behavior: Behavior) {
        self.behavior = behavior
    }

    var invocations: [Invocation] {
        recorded.withLock { $0 }
    }

    func run(
        executable: URL, spec: InitialBoxSpec, limits: VMResourceLimits, storageRoot: URL,
        onProgress: @escaping @Sendable (LumeProgressUpdate) -> Void
    ) async throws {
        let arguments = try LumeProvisioningCommand.arguments(for: spec, limits: limits, storageRoot: storageRoot)
        recorded.withLock { $0.append(Invocation(executable: executable, arguments: arguments)) }
        switch behavior {
        case .succeed(let updates):
            for update in updates {
                onProgress(update)
            }
        case .fail(let error):
            throw error
        case .hangUntilCancelled:
            while !Task.isCancelled {
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CancellationError()
        case .hangUntilCancelledWithTeardown(let delay):
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(15))
            }
            let ms = Int(delay.components.seconds * 1000) + Int(delay.components.attoseconds / 1_000_000_000_000_000)
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(ms)) {
                    continuation.resume()
                }
            }
            throw LumeProvisioningError.cancelled
        }
    }
}

private let sampleLimits = VMResourceLimits(
    hostCores: 16,
    hostMemory: 128 * VMResourceLimits.bytesPerGB,
    maxGuestMemory: 128 * VMResourceLimits.bytesPerGB
)

private let sampleStorage = URL(fileURLWithPath: "/tmp/cove-test-lume", isDirectory: true)
private let sampleLumeExecutable = URL(fileURLWithPath: "/opt/homebrew/bin/lume")

// MARK: - Lume Version & Detection Tests

@Test(arguments: ["0.7.2", "0.7.3", "0.7.15", "  0.7.2\n", "v0.7.4", "lume 0.7.2\n"])
func supportedLumeVersionsPassCompatibilityCheck(_ raw: String) {
    #expect(LumeCLIDetector.isSupportedVersion(raw))
    let status = LumeCLIDetector.status(forExecutable: sampleLumeExecutable, versionOutput: raw)
    #expect(status.isReady)
    #expect(status.executableURL == sampleLumeExecutable)
}

@Test(arguments: ["0.7.1", "0.7.0", "0.6.9", "0.8.0", "1.0.0"])
func outOfRangeLumeVersionsAreMarkedIncompatible(_ raw: String) {
    #expect(!LumeCLIDetector.isSupportedVersion(raw))
    let status = LumeCLIDetector.status(forExecutable: sampleLumeExecutable, versionOutput: raw)
    #expect(status == .incompatible(version: raw))
}

@Test(arguments: ["", "   ", "\n", "0.7", "0.7.2.1", "0.7.2-beta", "not-a-version", "-0.7.2"])
func malformedLumeVersionsAreRejected(_ raw: String) {
    #expect(LumeCLIDetector.parseVersion(raw) == nil)
    #expect(!LumeCLIDetector.isSupportedVersion(raw))
    let status = LumeCLIDetector.status(forExecutable: sampleLumeExecutable, versionOutput: raw)
    if case .incompatible = status {
        #expect(true)
    } else {
        Issue.record("Expected .incompatible for malformed version \(raw.debugDescription), got \(status)")
    }
}

@Test func missingExecutableMapsToMissingStatusAndSearchRootsOrder() {
    #expect(LumeCLIDetector.status(forExecutable: nil, versionOutput: "0.7.2") == .missing)
    let roots = LumeCLIDetector.searchRoots(
        home: "/Users/example",
        pathEnvironment: "relative/bin:/opt/homebrew/bin:/custom/bin:/usr/local/bin"
    )
    #expect(roots == ["/Users/example/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/custom/bin"])
    #expect(LumeCLIDetector.installCommand == #"/bin/bash -c "$(curl -fsSL https://cua.ai/lume/install.sh)""#)
    #expect(LumeCLIDetector.docsURL.absoluteString == "https://cua.ai/docs/lume")
}

// MARK: - CLI Argument Builder Tests

@Test func macOSFreshCommandBuildsExactLumeArgumentsWithAndWithoutUnattended() throws {
    let baseSpec = InitialBoxSpec(
        name: "sandbox-1",
        os: .macOS,
        mode: .createFresh,
        cpuCount: 8,
        memoryGB: 32,
        diskGB: 64,
        limits: sampleLimits,
        display: try #require(Resolution(1512, 982)),
        unattendedPreset: nil
    )
    let baseArgs = try LumeProvisioningCommand.arguments(
        for: baseSpec,
        limits: sampleLimits,
        storageRoot: sampleStorage
    )
    #expect(baseArgs == [
        "create", "sandbox-1",
        "--os", "macOS",
        "--cpu", "8",
        "--memory", "32GB",
        "--disk-size", "64GB",
        "--display", "1512x982",
        "--ipsw", "latest",
        "--storage", "/tmp/cove-test-lume",
    ])

    var unattendedSpec = baseSpec
    unattendedSpec.cpuCount = 4
    unattendedSpec.memoryGB = 8
    unattendedSpec.diskGB = 100
    unattendedSpec.unattendedPreset = "sequoia"
    let unattendedArgs = try LumeProvisioningCommand.arguments(
        for: unattendedSpec,
        limits: sampleLimits,
        storageRoot: sampleStorage
    )
    #expect(unattendedArgs == [
        "create", "sandbox-1",
        "--os", "macOS",
        "--cpu", "4",
        "--memory", "8GB",
        "--disk-size", "100GB",
        "--display", "1512x982",
        "--ipsw", "latest",
        "--storage", "/tmp/cove-test-lume",
        "--unattended", "sequoia",
    ])
}

@Test func linuxFreshCommandOmitsIPSWAndUnattendedFlags() throws {
    let spec = InitialBoxSpec(
        name: "linux-box",
        os: .linux,
        mode: .createFresh,
        cpuCount: 14,
        memoryGB: 96,
        diskGB: 50,
        limits: sampleLimits,
        display: try #require(Resolution(1920, 1200)),
        unattendedPreset: "tahoe"
    )
    let args = try LumeProvisioningCommand.arguments(
        for: spec,
        limits: sampleLimits,
        storageRoot: sampleStorage
    )
    #expect(args == [
        "create", "linux-box",
        "--os", "linux",
        "--cpu", "14",
        "--memory", "96GB",
        "--disk-size", "50GB",
        "--display", "1920x1200",
        "--storage", "/tmp/cove-test-lume",
    ])
}

@Test func pullImageCommandBuildsExactLumePullArguments() throws {
    let spec = InitialBoxSpec(
        name: "sequoia-clean",
        os: .macOS,
        mode: .pullImage(reference: "macos-sequoia-vanilla:latest")
    )
    let args = try LumeProvisioningCommand.arguments(
        for: spec,
        limits: sampleLimits,
        storageRoot: sampleStorage
    )
    #expect(args == [
        "pull", "macos-sequoia-vanilla:latest", "sequoia-clean",
        "--storage", "/tmp/cove-test-lume",
    ])
}

// MARK: - Name & Spec Validation Tests

@Test(arguments: ["", "   "])
func emptySandboxNameFailsValidation(_ name: String) {
    let spec = InitialBoxSpec(name: name)
    #expect(spec.validate(existingNames: [], limits: sampleLimits) == .emptyName)
}

@Test(arguments: ["--force", ".hidden", "../escape", "a/b", "a\\b", "repo:tag", "bad\0name", "two words"])
func invalidSandboxNameFailsValidation(_ name: String) {
    let spec = InitialBoxSpec(name: name)
    #expect(spec.validate(existingNames: [], limits: sampleLimits) == .invalidName)
}

@Test func duplicateExistingVMNameIsRejectedCaseInsensitively() {
    let spec = InitialBoxSpec(name: "Sandbox-1")
    #expect(spec.validate(existingNames: ["sandbox-1", "linux-1"], limits: sampleLimits) == .duplicateName("Sandbox-1"))
}

@Test func pullImageReferenceValidationRejectsEmptyFlagsAndSpaces() {
    #expect(InitialBoxSpec(name: "sandbox-1", mode: .pullImage(reference: "  "))
        .validate(existingNames: [], limits: sampleLimits) == .emptyImageReference)
    #expect(InitialBoxSpec(name: "sandbox-1", mode: .pullImage(reference: "--storage"))
        .validate(existingNames: [], limits: sampleLimits) == .invalidImageReference)
    #expect(InitialBoxSpec(name: "sandbox-1", mode: .pullImage(reference: "bad image:latest"))
        .validate(existingNames: [], limits: sampleLimits) == .invalidImageReference)
    #expect(InitialBoxSpec(name: "sandbox-1", mode: .pullImage(reference: "macos-sequoia-vanilla:latest"))
        .validate(existingNames: [], limits: sampleLimits) == nil)
}

// MARK: - Progress Parser & Error Summary Tests

@Test func progressParserExtractsPercentagesPhasesAndStripsANSI() throws {
    let rawAnsi = "\u{001B}[32m[====>   ] 42.5% Downloading macOS IPSW\u{001B}[0m"
    #expect(LumeProgressParser.stripANSI(rawAnsi) == "[====>   ] 42.5% Downloading macOS IPSW")
    let ansi = try #require(LumeProgressParser.parse(line: rawAnsi))
    #expect(ansi.fraction == 0.425)
    #expect(ansi.phase == "Downloading macOS IPSW")

    let plainPct = try #require(LumeProgressParser.parse(line: "Progress: 100%"))
    #expect(plainPct.fraction == 1.0)
    #expect(plainPct.phase == "Progress")

    let clamped = try #require(LumeProgressParser.parse(line: "Downloading 150%"))
    #expect(clamped.fraction == 1.0)

    let phaseOnly = try #require(LumeProgressParser.parse(line: "⠋ Initializing APFS disk image…"))
    #expect(phaseOnly.fraction == nil)
    #expect(phaseOnly.phase == "Initializing APFS disk image…")

    #expect(LumeProgressParser.parse(line: "") == nil)
    #expect(LumeProgressParser.parse(line: "   \r  ") == nil)
    #expect(LumeProgressParser.parse(line: "--------") == nil)
    #expect(LumeProgressParser.parse(line: "[=====>   ]") == nil)
}

@Test func provisioningRunnerStreamsOutputDisablesTelemetryAndCancelsCleanly() async throws {
    let runner = LumeProvisioningRunner()
    let shell = URL(fileURLWithPath: "/bin/sh")
    let updates = OSAllocatedUnfairLock(initialState: [LumeProgressUpdate]())

    try await runner.run(
        executable: shell,
        arguments: ["-c", #"printf 'telemetry=%s\nDownloading 25%%\rDownloading 80%%\nDone 100%%\n' "$LUME_TELEMETRY_ENABLED""#]
    ) { update in
        updates.withLock { $0.append(update) }
    }

    let captured = updates.withLock { $0 }
    #expect(captured.contains { $0.rawLine == "telemetry=0" })
    #expect(captured.contains { $0.fraction == 0.25 && $0.phase == "Downloading" })
    #expect(captured.contains { $0.fraction == 0.80 && $0.phase == "Downloading" })
    #expect(captured.contains { $0.fraction == 1.0 && $0.phase == "Done" })

    // Non-zero exit summarizes stderr cleanly without stack traces.
    do {
        try await runner.run(
            executable: shell,
            arguments: ["-c", "echo 'Error: no space left on device' >&2; echo '0 lume 0x0000000104a8c320 main + 12' >&2; exit 1"]
        ) { _ in }
        Issue.record("Expected runner to throw on non-zero exit")
    } catch let error as LumeProvisioningError {
        if case .failed(let message) = error {
            #expect(message.lowercased().contains("disk space"))
            #expect(!message.contains("0x0000"))
        } else {
            Issue.record("Expected .failed error, got \(error)")
        }
    }

    // Cancelling the task terminates the child process cleanly.
    let task = Task {
        try await runner.run(executable: shell, arguments: ["-c", "sleep 30"]) { _ in }
    }
    try await Task.sleep(for: .milliseconds(80))
    task.cancel()
    do {
        try await task.value
        Issue.record("Expected cancelled task to throw")
    } catch LumeProvisioningError.cancelled {
        #expect(true)
    } catch is CancellationError {
        #expect(true)
    }
}

@Test func errorSummarizerHidesStackTracesAndProducesReadableGuidance() {
    let stackLines = [
        "Error: image manifest unknown for bad-ref:latest",
        "Fatal error: unexpectedly found nil",
        "0   lume   0x0000000104a8c320 main + 124",
        "1   dyld   0x000000019b2c1000 start + 2476",
    ]
    let summary = LumeProgressParser.summarizeError(exitCode: 1, recentLines: stackLines)
    #expect(!summary.contains("0x0000"))
    #expect(!summary.contains("Fatal error"))
    #expect(summary.lowercased().contains("image reference"))

    let genericStackOnly = [
        "Fatal error: boom at Foo.swift:42",
        "0   lume   0x0000000104a8c320 main + 124",
    ]
    let fallback = LumeProgressParser.summarizeError(exitCode: 2, recentLines: genericStackOnly)
    #expect(fallback.contains("status 2"))
    #expect(!fallback.contains("Foo.swift"))
}

// MARK: - InitialBoxModel State Transition Tests

@MainActor @Test func missingLumeRechecksToReadyAndRunsCreationToCompletion() async throws {
    let detector = MockLumeDetector([.missing, .ready(executable: sampleLumeExecutable, version: "0.7.2")])
    let runner = MockProvisioningRunner(.succeed(updates: [
        LumeProgressUpdate(fraction: 0.25, phase: "Downloading macOS IPSW", rawLine: "25% Downloading macOS IPSW"),
        LumeProgressUpdate(fraction: 0.90, phase: "Finalizing VM", rawLine: "90% Finalizing VM"),
    ]))

    var copiedText: String?
    var terminalOpened = false
    var createdIDs: [VMID] = []
    var startedIDs: [VMID] = []

    let model = InitialBoxModel(
        detector: detector,
        runner: runner,
        existingNames: { [] },
        limits: sampleLimits,
        storageRoot: sampleStorage,
        copyToPasteboard: { copiedText = $0 },
        openTerminal: { terminalOpened = true },
        onBoxCreated: { createdIDs.append($0) },
        onStartAndOpen: { startedIDs.append($0) }
    )

    #expect(model.lumeStatus == .checking)
    #expect(model.isFirstBox)
    #expect(model.windowTitle == "Create Your First Sandbox")
    #expect(model.name == "sandbox-1")

    await model.checkLume()
    #expect(model.lumeStatus == .missing)
    #expect(!model.canCreate)

    model.copyInstallCommand()
    #expect(copiedText == LumeCLIDetector.installCommand)
    #expect(model.copiedInstallCommand)

    model.openTerminalApp()
    #expect(terminalOpened)

    await model.checkLume()
    #expect(model.lumeStatus == .ready(executable: sampleLumeExecutable, version: "0.7.2"))
    #expect(model.canCreate)

    await model.runCreation()
    #expect(model.phase == .completed(VMID(name: "sandbox-1")))
    #expect(model.progress == 1.0)
    #expect(createdIDs == [VMID(name: "sandbox-1")])
    #expect(runner.invocations.count == 1)
    #expect(runner.invocations[0].executable == sampleLumeExecutable)
    #expect(runner.invocations[0].arguments.prefix(4) == ["create", "sandbox-1", "--os", "macOS"])

    model.startAndOpenCreatedBox()
    #expect(startedIDs == [VMID(name: "sandbox-1")])
}

@MainActor @Test func creationFailureTransitionsToFailedAndRecoversToSetup() async {
    let detector = MockLumeDetector([.ready(executable: sampleLumeExecutable, version: "0.7.3")])
    let runner = MockProvisioningRunner(.fail(LumeProvisioningError.failed("Not enough free disk space.")))
    var callbackFired = false

    let model = InitialBoxModel(
        detector: detector,
        runner: runner,
        limits: sampleLimits,
        storageRoot: sampleStorage,
        onBoxCreated: { _ in callbackFired = true }
    )

    await model.checkLume()
    await model.runCreation()

    #expect(model.phase == .failed("Not enough free disk space."))
    #expect(!callbackFired)

    model.resetAfterError()
    #expect(model.phase == .setup)
    #expect(model.canCreate)
}

@MainActor @Test func cancellingActiveCreationReturnsCleanlyToSetup() async {
    let detector = MockLumeDetector([.ready(executable: sampleLumeExecutable, version: "0.7.2")])
    let runner = MockProvisioningRunner(.hangUntilCancelled)
    var callbackFired = false

    let model = InitialBoxModel(
        detector: detector,
        runner: runner,
        limits: sampleLimits,
        storageRoot: sampleStorage,
        onBoxCreated: { _ in callbackFired = true }
    )

    await model.checkLume()
    model.createSandbox()
    try? await Task.sleep(for: .milliseconds(50))
    #expect(model.phase == .creating)

    model.cancelCreation()
    try? await Task.sleep(for: .milliseconds(50))
    #expect(model.phase == .setup)
    #expect(model.progress == nil)
    #expect(!callbackFired)
}

@MainActor @Test func switchingOSUpdatesDiskDefaultAndExistingNamesPickUniqueSuggestion() {
    let model = InitialBoxModel(
        existingNames: { ["sandbox-1", "sandbox-2"] },
        limits: sampleLimits,
        hasExistingBoxes: true
    )

    #expect(!model.isFirstBox)
    #expect(model.windowTitle == "Create Sandbox")
    #expect(model.validationError == .duplicateName("sandbox-1"))

    model.selectUniqueDefaultName()
    #expect(model.name == "sandbox-3")
    #expect(model.validationError == nil)

    #expect(model.diskGB == 64)
    model.os = .linux
    #expect(model.diskGB == 32)
    #expect(model.unattendedPreset == nil)
    model.os = .macOS
    #expect(model.diskGB == 64)
}

// MARK: - First-Run Prompt Gate Tests

@MainActor @Test func firstRunPromptTriggersOnceWhenStoreIsEmptyAndNeverRepeats() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let model = CoveModel(defaults: defaults, store: NativeVMStore(root: root))
    var gate = InitialBoxPromptGate()

    // While initial scan has not completed, gate waits without consuming the launch check.
    #expect(model.isLoading)
    let beforeScan = gate.shouldPresentOnLaunch(isLoading: model.isLoading, hasNoVMs: model.hasNoVMs)
    #expect(!beforeScan)
    #expect(!gate.hasEvaluatedLaunch)

    // First refresh against an empty store triggers the prompt exactly once.
    await model.refresh()
    #expect(model.hasNoVMs)
    let onFirstEmptyScan = gate.shouldPresentOnLaunch(isLoading: model.isLoading, hasNoVMs: model.hasNoVMs)
    #expect(onFirstEmptyScan)
    #expect(gate.hasEvaluatedLaunch)

    // Subsequent refreshes never re-open the wizard automatically.
    await model.refresh()
    let onRepeatScan = gate.shouldPresentOnLaunch(isLoading: model.isLoading, hasNoVMs: model.hasNoVMs)
    #expect(!onRepeatScan)
}

@MainActor @Test func firstRunPromptNeverTriggersWhenVMsAlreadyExist() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = NativeVMStore(root: root)
    let vm = try store.directory(for: VMID(name: "sandbox-1"))
    try FileManager.default.createDirectory(at: vm.url, withIntermediateDirectories: true)
    try Data(#"{"os":"macOS","cpuCount":4,"memorySize":8589934592,"display":"1512x982"}"#.utf8).write(to: vm.config)
    try Data([1]).write(to: vm.disk)
    try Data([2]).write(to: vm.nvram)

    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let model = CoveModel(defaults: defaults, store: store)
    var gate = InitialBoxPromptGate()

    await model.refresh()
    #expect(!model.hasNoVMs)
    let withExistingVM = gate.shouldPresentOnLaunch(isLoading: model.isLoading, hasNoVMs: model.hasNoVMs)
    #expect(!withExistingVM)
    #expect(gate.hasEvaluatedLaunch)

    // Even if all VMs are later removed, the launch-only gate stays closed.
    try FileManager.default.removeItem(at: vm.url)
    await model.refresh()
    #expect(model.hasNoVMs)
    let afterRemoval = gate.shouldPresentOnLaunch(isLoading: model.isLoading, hasNoVMs: model.hasNoVMs)
    #expect(!afterRemoval)
}

// MARK: - Review Fix Regression Tests

@MainActor @Test func cancellingWaitsForProcessCleanupBeforeAllowingRetry() async throws {
    let detector = MockLumeDetector([.ready(executable: sampleLumeExecutable, version: "0.7.2")])
    let runner = MockProvisioningRunner(.hangUntilCancelledWithTeardown(.milliseconds(120)))
    let model = InitialBoxModel(
        detector: detector,
        runner: runner,
        limits: sampleLimits,
        storageRoot: sampleStorage
    )

    await model.checkLume()
    model.createSandbox()
    try await Task.sleep(for: .milliseconds(40))
    #expect(model.phase == .creating)

    model.cancelCreation()
    #expect(model.isCancelling)
    #expect(model.statusLine == "Cancelling…")
    #expect(model.phase == .creating)
    #expect(!model.canCreate)

    // Attempted retry during teardown must not launch an overlapping process.
    model.createSandbox()
    #expect(runner.invocations.count == 1)

    try await Task.sleep(for: .milliseconds(220))
    #expect(model.phase == .setup)
    #expect(!model.isCancelling)
    #expect(model.canCreate)
}

@MainActor @Test func linuxFreshInstallRequiresInstallerMountAndBlocksDirectStart() async {
    #expect(InitialBoxSpec(name: "linux-1", os: .linux, mode: .createFresh).requiresInstallerMount)
    #expect(!InitialBoxSpec(name: "linux-1", os: .linux, mode: .pullImage(reference: "ubuntu-noble-vanilla:latest")).requiresInstallerMount)
    #expect(!InitialBoxSpec(name: "mac-1", os: .macOS, mode: .createFresh).requiresInstallerMount)

    var copied: String?
    var started = false
    let model = InitialBoxModel(
        detector: MockLumeDetector([.ready(executable: sampleLumeExecutable, version: "0.7.2")]),
        runner: MockProvisioningRunner(.succeed(updates: [])),
        limits: sampleLimits,
        storageRoot: sampleStorage,
        copyToPasteboard: { copied = $0 },
        onStartAndOpen: { _ in started = true }
    )
    model.name = "linux-box"
    model.os = .linux
    model.modeKind = .createFresh

    await model.checkLume()
    await model.runCreation()

    #expect(model.phase == .completed(VMID(name: "linux-box")))
    #expect(model.createdSpecRequiresInstallerMount)
    #expect(!model.canStartCreatedBox)
    #expect(!model.startAndOpenCreatedBox())
    #expect(!started)

    model.copyLinuxMountCommand(for: VMID(name: "linux-box"))
    #expect(copied == "lume run linux-box --mount /path/to/linux-arm64.iso")
}

@MainActor @Test func startAndOpenWaitsWhenHostModelIsBusy() async {
    let busy = OSAllocatedUnfairLock(initialState: true)
    var startedIDs: [VMID] = []
    let model = InitialBoxModel(
        detector: MockLumeDetector([.ready(executable: sampleLumeExecutable, version: "0.7.2")]),
        runner: MockProvisioningRunner(.succeed(updates: [])),
        limits: sampleLimits,
        storageRoot: sampleStorage,
        canStartCreatedBox: { !busy.withLock { $0 } },
        onStartAndOpen: { startedIDs.append($0) }
    )

    await model.checkLume()
    await model.runCreation()

    #expect(model.phase == .completed(VMID(name: "sandbox-1")))
    #expect(!model.canStartCreatedBox)
    #expect(!model.startAndOpenCreatedBox())
    #expect(startedIDs.isEmpty)

    busy.withLock { $0 = false }
    #expect(model.canStartCreatedBox)
    #expect(model.startAndOpenCreatedBox())
    #expect(startedIDs == [VMID(name: "sandbox-1")])
}

// MARK: - CPU/RAM Sliders & Custom Disk GB Tests

@Test func customDiskGBParserAcceptsCleanIntegersAndRejectsInvalidInput() {
    #expect(InitialBoxSpec.parseDiskGB("64") == 64)
    #expect(InitialBoxSpec.parseDiskGB("  250 ") == 250)
    #expect(InitialBoxSpec.parseDiskGB("128GB") == 128)
    #expect(InitialBoxSpec.parseDiskGB("96 gb") == 96)

    #expect(InitialBoxSpec.parseDiskGB("") == nil)
    #expect(InitialBoxSpec.parseDiskGB("   ") == nil)
    #expect(InitialBoxSpec.parseDiskGB("0") == nil)
    #expect(InitialBoxSpec.parseDiskGB("-50") == nil)
    #expect(InitialBoxSpec.parseDiskGB("64.5") == nil)
    #expect(InitialBoxSpec.parseDiskGB("abc") == nil)
    #expect(InitialBoxSpec.parseDiskGB("64 TB") == nil)
    #expect(InitialBoxSpec.parseDiskGB("99999999999999999999999") == nil)
}

@Test func cpuMemoryAndDiskBoundsAreEnforcedPerOSAndHostHardware() {
    // Out-of-bounds CPU and memory fail cleanly.
    let badCPU = InitialBoxSpec(name: "sandbox-1", os: .macOS, cpuCount: 99, memoryGB: 16, diskGB: 64, limits: sampleLimits)
    #expect(badCPU.validate(existingNames: [], limits: sampleLimits) == .invalidCPUCount(sampleLimits.cores))

    let badRAM = InitialBoxSpec(name: "sandbox-1", os: .macOS, cpuCount: 6, memoryGB: 512, diskGB: 64, limits: sampleLimits)
    #expect(badRAM.validate(existingNames: [], limits: sampleLimits) == .invalidMemoryGB(minimumGB: 4, maximumGB: 96))

    // macOS requires >= 40 GB; Linux requires >= 20 GB; both cap at 2000 GB.
    let smallMac = InitialBoxSpec(name: "sandbox-1", os: .macOS, cpuCount: 6, memoryGB: 16, diskGB: 39, limits: sampleLimits)
    #expect(smallMac.validate(existingNames: [], limits: sampleLimits) == .diskTooSmall(minimumGB: 40))

    let validMac = InitialBoxSpec(name: "sandbox-1", os: .macOS, cpuCount: 6, memoryGB: 16, diskGB: 40, limits: sampleLimits)
    #expect(validMac.validate(existingNames: [], limits: sampleLimits) == nil)

    let smallLinux = InitialBoxSpec(name: "linux-1", os: .linux, cpuCount: 4, memoryGB: 8, diskGB: 19, limits: sampleLimits)
    #expect(smallLinux.validate(existingNames: [], limits: sampleLimits) == .diskTooSmall(minimumGB: 20))

    let validLinux = InitialBoxSpec(name: "linux-1", os: .linux, cpuCount: 4, memoryGB: 8, diskGB: 20, limits: sampleLimits)
    #expect(validLinux.validate(existingNames: [], limits: sampleLimits) == nil)

    let hugeDisk = InitialBoxSpec(name: "sandbox-1", os: .macOS, cpuCount: 6, memoryGB: 16, diskGB: 2500, limits: sampleLimits)
    #expect(hugeDisk.validate(existingNames: [], limits: sampleLimits) == .diskTooLarge(maximumGB: 2000))
}

@MainActor @Test func modelSlidersAndCustomTypedDiskUpdateCommandAndValidation() async throws {
    let runner = MockProvisioningRunner(.succeed(updates: []))
    let model = InitialBoxModel(
        detector: MockLumeDetector([.ready(executable: sampleLumeExecutable, version: "0.7.2")]),
        runner: runner,
        limits: sampleLimits,
        storageRoot: sampleStorage
    )
    await model.checkLume()

    // Defaults start at balanced host-sized values.
    #expect(model.cpuCount == 8)
    #expect(model.memoryGB == 32)
    #expect(model.diskGBText == "64")

    // Sliding memory index clamps safely to host bounds.
    model.memorySliderIndex = 999
    #expect(model.memoryGB == 96)
    model.memorySliderIndex = -5
    #expect(model.memoryGB == 4)

    // Invalid custom disk text blocks creation and reports inline disk error.
    model.diskGBText = "not-a-number"
    #expect(!model.canCreate)
    #expect(model.diskValidationMessage != nil)
    await model.runCreation()
    if case .failed = model.phase {
        #expect(true)
    } else {
        Issue.record("Expected failed phase for non-numeric disk size, got \(model.phase)")
    }
    #expect(runner.invocations.isEmpty)

    // Recover and verify OS switching preserves explicitly chosen sizes (even 64 GB).
    model.resetAfterError()
    model.diskGBText = "64"
    model.os = .linux
    #expect(model.diskGBText == "64")
    model.os = .macOS
    #expect(model.diskGBText == "64")

    // Pass custom slider + typed disk values straight to Lume CLI.
    model.cpuCount = 10
    model.memoryGB = 24
    model.diskGBText = "180"
    #expect(model.canCreate)
    #expect(model.diskValidationMessage == nil)

    // Switching OS preserves a valid custom typed disk size >= new OS minimum.
    model.os = .linux
    #expect(model.diskGBText == "180")
    model.os = .macOS
    #expect(model.diskGBText == "180")

    await model.runCreation()
    let args = try #require(runner.invocations.first?.arguments)
    #expect(args.contains("--cpu"))
    #expect(args.contains("10"))
    #expect(args.contains("--memory"))
    #expect(args.contains("24GB"))
    #expect(args.contains("--disk-size"))
    #expect(args.contains("180GB"))
}
