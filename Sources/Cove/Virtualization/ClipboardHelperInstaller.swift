import Foundation
import os

/// Parses macOS vmnet's `/var/db/dhcpd_leases` file to discover a VM's local `192.168.64.x` IP
/// from its configured MAC address without requiring any privileges or background daemon.
enum DHCPLeaseLookup {
    static let defaultLeasePath = "/var/db/dhcpd_leases"

    static func normalizeMAC(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        var normalized: [String] = []
        normalized.reserveCapacity(6)
        for part in parts {
            guard (1...2).contains(part.count),
                  part.allSatisfy({ $0.isHexDigit }) else { return nil }
            normalized.append(part.count == 1 ? "0\(part)" : String(part))
        }
        return normalized.joined(separator: ":")
    }

    static func discoverIP(forMAC mac: String, leasePath: String = defaultLeasePath) -> String? {
        guard let contents = try? String(contentsOfFile: leasePath, encoding: .utf8) else { return nil }
        return ipAddress(forMAC: mac, leaseFileContents: contents)
    }

    static func ipAddress(forMAC mac: String, leaseFileContents: String, now: Date = .now) -> String? {
        guard let targetMAC = normalizeMAC(mac) else { return nil }
        return parseEntries(leaseFileContents)
            .filter { $0.mac == targetMAC && $0.expiration > now }
            .max(by: { $0.expiration < $1.expiration })?
            .ip
    }

    private struct LeaseEntry {
        let ip: String
        let mac: String
        let expiration: Date
    }

    private static func parseEntries(_ contents: String) -> [LeaseEntry] {
        var entries: [LeaseEntry] = []
        var current: [String: String]?
        for rawLine in contents.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line == "{" {
                current = [:]
            } else if line == "}" {
                if let dict = current, let entry = makeEntry(from: dict) {
                    entries.append(entry)
                }
                current = nil
            } else if current != nil, let eq = line.firstIndex(of: "=") {
                let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
                let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                current?[key] = value
            }
        }
        return entries
    }

    private static func makeEntry(from dict: [String: String]) -> LeaseEntry? {
        guard let ip = dict["ip_address"], !ip.isEmpty,
              let hw = dict["hw_address"],
              let mac = extractMAC(fromHWAddress: hw),
              let leaseHex = dict["lease"] else {
            return nil
        }
        let cleanedHex = leaseHex.lowercased().hasPrefix("0x") ? String(leaseHex.dropFirst(2)) : leaseHex
        guard let epoch = UInt64(cleanedHex, radix: 16) else { return nil }
        return LeaseEntry(ip: ip, mac: mac, expiration: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }

    /// Handles both standard `1,<mac>` Ethernet leases and `ff,<duid...mac>` DHCPv4-over-DUID entries.
    private static func extractMAC(fromHWAddress raw: String) -> String? {
        let parts = raw.split(separator: ",", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let payload = String(parts[1]).trimmingCharacters(in: .whitespaces)
        if let direct = normalizeMAC(payload) {
            return direct
        }
        let octets = payload.split(separator: ":", omittingEmptySubsequences: false)
        guard octets.count >= 6 else { return nil }
        return normalizeMAC(octets.suffix(6).joined(separator: ":"))
    }
}

enum ClipboardInstallerError: LocalizedError, Equatable, Sendable {
    case invalidSSHTarget
    case missingBundledHelper
    case sharedFolderNotConfigured
    case sharedFolderReadOnly
    case conflictingFile(String)
    case sshFailed(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .invalidSSHTarget:
            "Enter a valid SSH target (for example, lume@192.168.64.5 or an SSH config alias)."
        case .missingBundledHelper:
            "Bundled clipboard helper files are only available inside Cove.app."
        case .sharedFolderNotConfigured:
            "Select a Shared Folder for this VM first, then try again."
        case .sharedFolderReadOnly:
            "Switch Shared Folder access to Read & Write to copy the installer, or install over SSH."
        case .conflictingFile(let name):
            "Cannot overwrite existing folder or symlink ‘\(name)’ in the Shared Folder."
        case .sshFailed(let message):
            message
        case .timedOut:
            "SSH installation timed out. Check that Remote Login is enabled in the guest."
        }
    }
}

enum ClipboardHelperInstaller {
    static let sharedFolderScriptName = "Install-Cove-Clipboard.command"

    static func validateSSHTarget(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
            return nil
        }
        return trimmed
    }

    static func suggestedSSHTarget(forMAC mac: String?, leasePath: String = DHCPLeaseLookup.defaultLeasePath) -> String? {
        guard let mac, let ip = DHCPLeaseLookup.discoverIP(forMAC: mac, leasePath: leasePath) else { return nil }
        return "lume@\(ip)"
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func installCommand(forTarget target: String, bundleResourcesURL: URL? = Bundle.main.resourceURL) -> String {
        let cleanTarget = validateSSHTarget(target) ?? "user@sandbox-ip"
        let scriptPath: String
        if let url = bundleResourcesURL?.appendingPathComponent("install-cove-clipd"),
           FileManager.default.isExecutableFile(atPath: url.path) {
            scriptPath = url.path
        } else {
            scriptPath = "/Applications/Cove.app/Contents/Resources/install-cove-clipd"
        }
        return "\(shellQuote(scriptPath)) \(shellQuote(cleanTarget))"
    }

    /// Runs the bundled `install-cove-clipd` script non-interactively over SSH.
    static func installOverSSH(
        target rawTarget: String,
        bundleResourcesURL: URL? = Bundle.main.resourceURL,
        timeoutSeconds: Int = 20
    ) async throws {
        guard let target = validateSSHTarget(rawTarget) else {
            throw ClipboardInstallerError.invalidSSHTarget
        }
        guard let scriptURL = bundleResourcesURL?.appendingPathComponent("install-cove-clipd"),
              let binaryURL = bundleResourcesURL?.appendingPathComponent("cove-clipd"),
              FileManager.default.isExecutableFile(atPath: scriptURL.path),
              FileManager.default.isExecutableFile(atPath: binaryURL.path) else {
            throw ClipboardInstallerError.missingBundledHelper
        }

        try await runNonInteractiveScript(scriptURL: scriptURL, target: target, timeoutSeconds: timeoutSeconds)
    }

    /// Copies `cove-clipd` and a double-clickable `.command` installer into the VM's shared folder
    /// so guests without SSH enabled can install Clipboard Sync in one double-click from Finder.
    static func stageInSharedFolder(
        _ folder: VMSharedFolder?,
        bundleResourcesURL: URL? = Bundle.main.resourceURL
    ) throws -> URL {
        guard let folder else { throw ClipboardInstallerError.sharedFolderNotConfigured }
        guard !folder.readOnly else { throw ClipboardInstallerError.sharedFolderReadOnly }
        try folder.checkAvailable()
        guard let binaryURL = bundleResourcesURL?.appendingPathComponent("cove-clipd"),
              FileManager.default.isExecutableFile(atPath: binaryURL.path) else {
            throw ClipboardInstallerError.missingBundledHelper
        }

        let destBinary = folder.url.appendingPathComponent("cove-clipd")
        let scriptURL = folder.url.appendingPathComponent(sharedFolderScriptName)
        try ensureReplaceableRegularFile(at: destBinary, name: "cove-clipd")
        try ensureReplaceableRegularFile(at: scriptURL, name: sharedFolderScriptName)

        let binaryData = try Data(contentsOf: binaryURL)
        try binaryData.write(to: destBinary, options: .atomic)
        try makeExecutable(at: destBinary)

        let scriptContents = """
        #!/bin/sh
        # Installs and loads Cove's clipboard sync agent inside this macOS guest.
        set -eu
        here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
        domain="gui/$(id -u)"
        label="com.cove.clipd"
        bin="$HOME/.local/bin/cove-clipd"
        plist="$HOME/Library/LaunchAgents/$label.plist"
        mkdir -p "$(dirname "$bin")" "$(dirname "$plist")"
        cp -f "$here/cove-clipd" "$bin"
        chmod 755 "$bin"
        codesign --verify --strict "$bin"
        plutil -create xml1 "$plist"
        plutil -insert Label -string "$label" "$plist"
        plutil -insert ProgramArguments -array "$plist"
        plutil -insert ProgramArguments.0 -string "$bin" "$plist"
        plutil -insert LimitLoadToSessionType -string Aqua "$plist"
        plutil -insert KeepAlive -bool YES "$plist"
        plutil -insert ThrottleInterval -integer 10 "$plist"
        if launchctl print "$domain/$label" >/dev/null 2>&1; then
            launchctl bootout "$domain/$label" || true
        fi
        launchctl bootstrap "$domain" "$plist"
        echo "Cove Clipboard Sync installed and running. You can close this window."
        """
        try Data(scriptContents.utf8).write(to: scriptURL, options: .atomic)
        try makeExecutable(at: scriptURL)
        return scriptURL
    }

    static func makeExecutable(at url: URL) throws {
        // A writable guest can replace the file with a symlink after the atomic write.
        guard lchmod(url.path, 0o755) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func ensureReplaceableRegularFile(at url: URL, name: String) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw ClipboardInstallerError.conflictingFile(name)
        }
    }

    static func friendlySSHError(from rawStderr: String, exitCode: Int32) -> String {
        let lower = rawStderr.lowercased()
        if lower.contains("permission denied") || lower.contains("publickey") || lower.contains("password") {
            return "SSH login needs key auth or a password. Use Copy Command in Terminal or Copy to Shared Folder."
        }
        if lower.contains("host key verification failed") || lower.contains("authenticity of host") {
            return "Accept the guest SSH host key once in Terminal, or use Copy to Shared Folder."
        }
        if lower.contains("connection refused") {
            return "SSH connection refused. Turn on Remote Login in the guest, or use Copy to Shared Folder."
        }
        if lower.contains("operation timed out") || lower.contains("no route to host") || lower.contains("could not resolve") {
            return "Could not reach the guest over SSH. Check the IP or use Copy to Shared Folder."
        }
        let firstLine = rawStderr
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        return firstLine ?? "Clipboard helper installation failed (exit code \(exitCode))."
    }

    private static func runNonInteractiveScript(scriptURL: URL, target: String, timeoutSeconds: Int) async throws {
        let state = OSAllocatedUnfairLock(initialState: (process: nil as Process?, timedOut: false))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = [scriptURL.path, target]
                var env = ProcessInfo.processInfo.environment
                env["SSH_ASKPASS_REQUIRE"] = "never"
                env["DISPLAY"] = ""
                process.environment = env
                process.standardInput = FileHandle.nullDevice
                let stderrPipe = Pipe()
                process.standardOutput = FileHandle.nullDevice
                process.standardError = stderrPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: ClipboardInstallerError.sshFailed(error.localizedDescription))
                    return
                }
                state.withLock { $0.process = process }

                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                timer.schedule(deadline: .now() + .seconds(timeoutSeconds))
                timer.setEventHandler {
                    state.withLock {
                        $0.timedOut = true
                        if let p = $0.process, p.isRunning { p.terminate() }
                    }
                }
                timer.activate()

                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timer.cancel()

                let didTimeOut = state.withLock {
                    $0.process = nil
                    return $0.timedOut
                }
                if didTimeOut {
                    continuation.resume(throwing: ClipboardInstallerError.timedOut)
                } else if process.terminationStatus != 0 {
                    let text = String(decoding: errData, as: UTF8.self)
                    continuation.resume(throwing: ClipboardInstallerError.sshFailed(
                        friendlySSHError(from: text, exitCode: process.terminationStatus)
                    ))
                } else {
                    continuation.resume()
                }
            }
        }
    }
}
