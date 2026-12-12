import CoveClipboard
import Darwin
import Foundation
import os

@MainActor
final class ClipboardAgent {
    // Matches VZVirtioConsoleDeviceSerialPortConfiguration's single legacy port.
    private let path = "/dev/cu.virtio"
    private let log = Logger(subsystem: "com.cove.clipd", category: "serial")
    private var session: GuestClipboard?
    private var lastError: Int32?

    func connect() {
        do {
            let device = try openRawClipboardTTY(path)
            lastError = nil
            log.notice("Connected to \(self.path, privacy: .public)")
            let channel = ClipboardChannel(reading: device, writing: device)
            session = GuestClipboard(channel: channel) { [weak self] in
                guard let self else { return }
                self.session = nil
                self.log.notice("Serial port disconnected; retrying")
                self.retry()
            }
        } catch {
            let code = (error as? POSIXError)?.code.rawValue
            if code != lastError {
                log.error("Cannot open \(self.path, privacy: .public): errno \(code ?? 0)")
                lastError = code
            }
            retry()
        }
    }

    private func retry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(3)) { [weak self] in self?.connect() }
    }
}

let agent = ClipboardAgent()
agent.connect()
RunLoop.main.add(Port(), forMode: .default)
withExtendedLifetime(agent) { RunLoop.main.run() }
