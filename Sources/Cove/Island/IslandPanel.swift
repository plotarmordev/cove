import AppKit
import CoreGraphics
import Virtualization
import Darwin
import Observation
import SwiftUI

@MainActor
final class IslandPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        hidesOnDeactivate = false
        isFloatingPanel = true
        // AppKit sets the window to .floating when isFloatingPanel becomes true.
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isMovableByWindowBackground = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        animationBehavior = .none
        isReleasedWhenClosed = false
        title = "Cove Island"
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class IslandHost<Content: View>: NSHostingView<Content> {
    private var pill = NSRect.zero
    private var outline = CGMutablePath() as CGPath

    func track(_ pill: NSRect, shape: UnevenRoundedRectangle) {
        self.pill = pill
        outline = shape.path(in: NSRect(origin: .zero, size: pill.size)).cgPath
    }

    func contains(_ point: NSPoint) -> Bool {
        pill.contains(point) && outline.contains(NSPoint(x: point.x - pill.minX, y: pill.maxY - point.y))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, let window,
              contains(window.convertPoint(toScreen: superview.convert(point, to: nil))) else { return nil }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor @Observable
final class IslandController {
    let model: CoveModel
    let openSettings: @MainActor () -> Void
    let openCreateSandbox: @MainActor () -> Void
    private let panel = IslandPanel()
    private let shadow = IslandPanel()
    @ObservationIgnored private var dwell: Task<Void, Never>?
    @ObservationIgnored private var outsideMonitor: Any?
    @ObservationIgnored private var insideMonitor: Any?
    @ObservationIgnored private var previewID: VMID?
    @ObservationIgnored private var localPointer: Any?
    @ObservationIgnored private var globalPointer: Any?
    @ObservationIgnored private var privacyTimer: Timer?
    @ObservationIgnored private var visibleSize: CGSize?
    private let systemIslandUsage: @MainActor (CGRect, Bool) -> SystemIslandUsage.Reason?
    private var host: IslandHost<IslandView>? { panel.contentView as? IslandHost<IslandView> }
    private var isPinned = false
    private var isHovered = false
    private(set) var geometry: IslandGeometry?
    private(set) var expanded = false
    private(set) var preview: VZVirtualMachineView?
    private(set) var autoHideReason: SystemIslandUsage.Reason?
    var isVisible: Bool { panel.isVisible }
    var popoverActive = false

    private static let proLEDModels: Set<String> = ["Mac17,10", "Mac17,11", "Mac17,12", "Mac17,13"]
    private static let modelID: String = {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return "" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "" }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }()

    init(model: CoveModel, openSettings: @escaping @MainActor () -> Void,
         openCreateSandbox: @escaping @MainActor () -> Void = {},
         systemIslandUsage: @escaping @MainActor (CGRect, Bool) -> SystemIslandUsage.Reason? = SystemIslandUsage.reason,
         onEnableIsland: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.openSettings = openSettings
        self.openCreateSandbox = openCreateSandbox
        self.systemIslandUsage = systemIslandUsage
        let content = IslandHost(rootView: IslandView(island: self))
        content.sizingOptions = []
        panel.contentView = content
        let shadowContent = NSHostingView(rootView: IslandShadow(island: self))
        shadowContent.sizingOptions = []
        shadowContent.setAccessibilityElement(false)
        shadow.contentView = shadowContent
        // AppKit hitTest cannot forward to another app. Keep visual bleed out of the hit window.
        shadow.ignoresMouseEvents = true
        panel.addChildWindow(shadow, ordered: .below)
        model.onIslandPreferenceChange = { [weak self] preference in
            guard let self else { return }
            switch preference {
            case .visibility:
                if self.model.showIsland { onEnableIsland() }
                self.syncVisibility()
            case .privacy:
                self.syncVisibility()
            case .calibration:
                self.reposition()
            }
        }
        reposition()
    }

    func reposition() {
        let screens = NSScreen.screens.map { screen -> IslandScreen in
            let display = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            let builtIn = display.map { CGDisplayIsBuiltin($0) != 0 } ?? false
            return IslandScreen(frame: screen.frame,
                                safeTop: screen.safeAreaInsets.top, left: screen.auxiliaryTopLeftArea,
                                right: screen.auxiliaryTopRightArea, scale: screen.backingScaleFactor,
                                isPROLED: builtIn && Self.proLEDModels.contains(Self.modelID))
        }
        guard let screen = screens.first(where: { $0.isPROLED || $0.safeTop > 0 })
            ?? screens.first(where: { $0.frame == NSScreen.main?.frame }) ?? screens.first else {
            geometry = nil
            syncVisibility()
            return
        }
        let next = IslandGeometry(screen: screen, calibration: model.calibration)
        if geometry != next {
            visibleSize = nil
            geometry = next
        }
        let frame = next.stage
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            shadow.setFrame(frame, display: true)
        }
        updateTracking()
        syncVisibility()
    }

    func syncVisibility() {
        guard model.showIsland, model.isAwake, let geometry else {
            privacyTimer?.invalidate()
            privacyTimer = nil
            autoHideReason = nil
            hide()
            return
        }
        if !model.autoHideForCapture {
            privacyTimer?.invalidate()
            privacyTimer = nil
        } else if privacyTimer == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncVisibility() }
            }
            timer.tolerance = 0.05
            RunLoop.main.add(timer, forMode: .common)
            privacyTimer = timer
        }
        let reason = model.autoHideForCapture ? systemIslandUsage(geometry.closed, true) : nil
        if autoHideReason != reason { autoHideReason = reason }
        guard reason == nil else { hide(); return }
        guard !panel.isVisible else { return }
        updateTracking()
        panel.orderFrontRegardless()
        let handler: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePointer() }
        }
        globalPointer = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: handler)
        localPointer = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
            handler(event)
            return event
        }
        updatePointer()
    }

    private func hide() {
        guard panel.isVisible else { return }
        if let localPointer { NSEvent.removeMonitor(localPointer) }
        if let globalPointer { NSEvent.removeMonitor(globalPointer) }
        localPointer = nil
        globalPointer = nil
        isHovered = false
        visibleSize = nil
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
        collapse()
    }

    func hover(_ hovering: Bool) {
        guard hovering != isHovered else { return }
        isHovered = hovering
        refreshPreview()
        dwell?.cancel()
        guard panel.isVisible, !isPinned, expanded != hovering else { return }
        dwell = Task {
            try? await Task.sleep(for: hovering ? Theme.hoverDelay : Theme.exitDelay)
            if !Task.isCancelled { setExpanded(hovering) }
        }
    }

    func tap() {
        if isPinned { collapse() } else { show() }
    }

    func show() {
        guard panel.isVisible else { return }
        dwell?.cancel()
        if !isPinned {
            isPinned = true
            panel.makeKeyAndOrderFront(nil)
            monitorPin()
        }
        setExpanded(true)
    }

    func collapse() {
        dwell?.cancel()
        if isPinned {
            isPinned = false
            if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
            if let insideMonitor { NSEvent.removeMonitor(insideMonitor) }
            outsideMonitor = nil
            insideMonitor = nil
            if panel.isKeyWindow { panel.resignKey() }
        }
        setExpanded(false)
    }

    func close() {
        model.onIslandPreferenceChange = nil
        privacyTimer?.invalidate()
        privacyTimer = nil
        hide()
        panel.removeChildWindow(shadow)
        shadow.orderOut(nil)
        shadow.contentView = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }

    private func setExpanded(_ value: Bool) {
        guard expanded != value else { return }
        let animation = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? Theme.reducedMotion
            : value ? Theme.expandSpring : Theme.collapseSpring
        if panel.isVisible {
            withAnimation(animation, completionCriteria: .removed) {
                expanded = value
            } completion: { [weak self] in
                guard let self, self.expanded == value, self.panel.isVisible, let geometry = self.geometry else { return }
                self.setVisibleSize(value ? geometry.open.size : geometry.closed.size)
            }
        } else {
            expanded = value
        }
        refreshPreview()
        updateTracking()
    }

    func refreshPreview() {
        let id = (expanded && isHovered) || popoverActive ? model.previewVM : nil
        guard id != previewID else { return }
        preview?.virtualMachine = nil
        previewID = id
        preview = id.flatMap { model.makePreview(for: $0) }
    }

    func setVisibleSize(_ size: CGSize) {
        visibleSize = size
        updateTracking()
    }

    private func updateTracking() {
        guard let geometry, let host else { return }
        let size = visibleSize ?? (expanded ? geometry.open.size : geometry.closed.size)
        let expansion = (size.height - geometry.closed.height) / (geometry.open.height - geometry.closed.height)
        let rect = NSRect(x: geometry.open.midX - size.width / 2, y: geometry.open.maxY - size.height,
                          width: size.width, height: size.height)
        host.track(rect, shape: islandShape(geometry, expansion: min(1, max(0, expansion))))
        if panel.isVisible { updatePointer() }
    }

    private func updatePointer() {
        let inside = host?.contains(NSEvent.mouseLocation) == true
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        hover(inside)
    }

    private func monitorPin() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated { self?.collapse() }
        }
        insideMonitor = NSEvent.addLocalMonitorForEvents(matching: [clicks, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53, event.window == self.panel {
                    self.collapse()
                    return nil
                }
            } else if event.window != self.panel {
                self.collapse()
            }
            return event
        }
    }
}
