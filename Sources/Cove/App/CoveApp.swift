import AppKit
import SwiftUI

@main
struct CoveApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = CoveDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class CoveDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model = CoveModel()
    private let onboarding = InitialBoxWindowController()
    private var initialBoxPromptGate = InitialBoxPromptGate()
    private var island: IslandController?
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var popover: NSPopover?
    private var appearanceObserver: NSKeyValueObservation?
    private var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        island = IslandController(model: model, openSettings: { [weak self] in self?.showSettings() },
                                  openCreateSandbox: { [weak self] in self?.showCreateSandbox() },
                                  onEnableIsland: { [weak self] in self?.popover?.close() })
        setupStatusItem()
        setupMenus()
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(self, selector: #selector(sleepChanged(_:)), name: name, object: nil)
        }
        updateStatusIcon()
        trackStatusIcon()
        appearanceObserver = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateStatusIcon() }
        }
        model.startPolling()
        Task { [weak self] in
            guard let self else { return }
            await model.refresh()
            if initialBoxPromptGate.shouldPresentOnLaunch(isLoading: model.isLoading, hasNoVMs: model.hasNoVMs) {
                showCreateSandbox()
            }
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) { island?.reposition() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openFromDock()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        guard !model.isBusy else {
            return .terminateCancel
        }
        let creation = onboarding.cancelIfRunning()
        guard model.hasGuests || creation != nil else { return .terminateNow }
        terminating = true
        Task {
            do {
                await creation?.value
                try await model.stopAll()
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                terminating = false
                model.recordError(error)
                sender.reply(toApplicationShouldTerminate: false)
                showSettings()
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        onboarding.close()
        model.stopPolling()
        island?.close()
    }

    @objc private func sleepChanged(_ notification: Notification) {
        let system = notification.name == NSWorkspace.willSleepNotification || notification.name == NSWorkspace.didWakeNotification
        let sleeping = notification.name == NSWorkspace.willSleepNotification || notification.name == NSWorkspace.screensDidSleepNotification
        model.setSleeping(sleeping, source: system ? .system : .display)
        island?.syncVisibility()
    }

    @objc private func openFromDock() {
        if model.status == .running {
            island?.collapse()
            model.openDesktop()
            return
        }
        Task {
            await model.refresh()
            if model.status.canOpen {
                model.openDesktop { self.island?.collapse() }
            } else if model.hasNoVMs {
                showCreateSandbox()
            } else if island?.isVisible == true {
                island?.show()
            } else {
                showSettings()
            }
        }
    }

    @objc private func showIsland() {
        if island?.isVisible == true { island?.show() } else { showSettings() }
    }

    @objc private func showCreateSandbox() {
        island?.collapse()
        popover?.close()
        onboarding.show(for: model) { [weak self] id in
            _ = self?.model.selectAndStart(id)
        }
    }

    @objc private func typeClipboardIntoVM() {
        model.typeClipboardIntoFocusedVM { [weak self] in
            self?.island?.collapse()
            self?.popover?.close()
        }
    }

    @objc private func showSettings() {
        guard let island else { return }
        island.collapse()
        popover?.close()
        if settingsWindow == nil {
            let content = CoveSettings(island: island)
            let window = NSWindow(contentViewController: NSHostingController(rootView: content))
            window.styleMask = [.titled, .closable]
            window.title = "Cove Settings"
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func togglePopover() {
        if let popover, popover.isShown {
            popover.close()
            return
        }
        guard let button = statusItem?.button, let island, let layout = island.geometry else { return }
        island.collapse()
        Task { await model.refresh() }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: MenuBarPopoverContent(
            island: island, layout: layout, close: { [weak self] in self?.popover?.close() }))
        popover.contentSize = NSSize(width: layout.open.width, height: layout.open.height)
        self.popover = popover
        island.popoverActive = true
        island.refreshPreview()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate()
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        popover = nil
        island?.popoverActive = false
        island?.refreshPreview()
    }

    private func updateStatusIcon() {
        statusItem?.button?.image = MenuBarIcon.make(running: model.status.canOpen, dark: MenuBarIcon.menuBarIsDark)
    }

    private func trackStatusIcon() {
        withObservationTracking {
            _ = model.status
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.updateStatusIcon()
                self?.trackStatusIcon()
            }
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.setAccessibilityLabel("Cove")
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        statusItem = item
    }

    private func setupMenus() {
        let bar = NSMenu()
        let item = NSMenuItem()
        let cove = NSMenu(title: "Cove")
        cove.addItem(withTitle: "About Cove",
                     action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                     keyEquivalent: "")
        cove.addItem(.separator())
        for (title, action, key) in [
            ("Show Cove", #selector(showIsland), ""),
            ("New Sandbox…", #selector(showCreateSandbox), "n"),
            ("Open / Focus VM", #selector(openFromDock), ""),
            ("Settings…", #selector(showSettings), ",")
        ] {
            let command = cove.addItem(withTitle: title, action: action, keyEquivalent: key)
            command.target = self
        }
        cove.addItem(.separator())
        cove.addItem(withTitle: "Quit Cove", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = cove
        bar.addItem(item)
        let edit = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        for (title, action, key) in [("Cut", #selector(NSText.cut(_:)), "x"),
                                     ("Copy", #selector(NSText.copy(_:)), "c"),
                                     ("Paste", #selector(NSText.paste(_:)), "v"),
                                     ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            editMenu.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        editMenu.addItem(.separator())
        let typeClip = editMenu.addItem(withTitle: "Type Clipboard into Sandbox",
                                        action: #selector(typeClipboardIntoVM),
                                        keyEquivalent: "V")
        typeClip.keyEquivalentModifierMask = [.command, .shift]
        typeClip.target = self
        edit.submenu = editMenu
        bar.addItem(edit)
        let windows = NSMenu(title: "Window")
        windows.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windows.addItem(.separator())
        let fullScreen = windows.addItem(withTitle: "Enter Full Screen",
                                         action: #selector(NSWindow.toggleFullScreen(_:)),
                                         keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        let windowMenu = NSMenuItem()
        windowMenu.submenu = windows
        bar.addItem(windowMenu)
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }
}
