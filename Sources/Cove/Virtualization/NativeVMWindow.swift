import AppKit
import Virtualization

@MainActor
final class NativeVMWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let view: VZVirtualMachineView
    var onKeyChange: ((Bool) -> Void)?
    private let typer = ClipboardTyper()

    init(
        title: String,
        machine: VZVirtualMachine,
        resolution: Resolution,
        automaticDisplay: Bool,
        captureSystemKeys: Bool = false
    ) {
        let screen = NSScreen.main
        let scale = screen?.backingScaleFactor ?? 1
        let display = NSSize(width: Double(resolution.width) / scale, height: Double(resolution.height) / scale)
        let available = screen?.visibleFrame.size ?? display
        let fit = min(1, available.width * 0.9 / display.width, available.height * 0.8 / display.height)
        let frame = NSRect(x: 0, y: 0, width: display.width * fit, height: display.height * fit)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        view = VZVirtualMachineView(frame: frame)
        super.init()
        view.virtualMachine = machine
        view.capturesSystemKeys = captureSystemKeys
        view.automaticallyReconfiguresDisplay = automaticDisplay
        window.contentView = view
        window.title = title
        window.backgroundColor = .black
        window.delegate = self
        window.collectionBehavior = .fullScreenPrimary
        window.isReleasedWhenClosed = false
        window.center()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(applicationDidBecomeActive(_:)),
                           name: NSApplication.didBecomeActiveNotification, object: NSApp)
        center.addObserver(self, selector: #selector(applicationDidResignActive(_:)),
                           name: NSApplication.didResignActiveNotification, object: NSApp)
    }

    func setCaptureSystemKeys(_ enabled: Bool) {
        view.capturesSystemKeys = enabled
    }

    func typeClipboardText(_ text: String) -> Result<Void, ClipboardTypingError> {
        show()
        return typer.type(text, into: view, window: window)
    }

    func show() {
        NSApp.activate()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        syncFocus()
    }

    func windowDidBecomeKey(_ notification: Notification) { syncFocus() }
    func windowDidResignKey(_ notification: Notification) {
        typer.cancel()
        onKeyChange?(false)
    }

    @objc private func applicationDidBecomeActive(_ notification: Notification) { syncFocus() }
    @objc private func applicationDidResignActive(_ notification: Notification) {
        typer.cancel()
        onKeyChange?(false)
    }

    private func syncFocus() {
        onKeyChange?(NSApp.isActive && window.isKeyWindow && window.isVisible)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        typer.cancel()
        onKeyChange?(false)
        sender.orderOut(nil)
        return false
    }

    func close() {
        typer.cancel()
        NotificationCenter.default.removeObserver(self)
        view.virtualMachine = nil
        window.delegate = nil
        window.close()
    }
}
