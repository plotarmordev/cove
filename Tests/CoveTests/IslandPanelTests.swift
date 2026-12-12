import AppKit
import Testing
@testable import Cove

@MainActor private final class IslandOccupancy {
    var windows: [[String: Any]] = []
}

@MainActor @Test func overlayPassesOutsideClicksAndYieldsImmediatelyToALiveActivity() throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = CoveModel(defaults: defaults)
    model.showIsland = false
    model.autoHideForCapture = true
    let occupancy = IslandOccupancy()
    let island = IslandController(model: model, openSettings: {}, systemIslandUsage: { zone, autoHide in
        autoHide && SystemIslandUsage.hasOverlappingWindow(occupancy.windows, zone: zone, displayWidth: 1512,
                                                            ownPID: 1, isSystemProcess: { _ in true })
            ? .systemActivity : nil
    })
    defer { island.close() }
    let geometry = try #require(island.geometry)
    #expect(!island.isVisible)
    model.showIsland = true
    try #require(island.isVisible)
    let window = try #require(NSApp.windows.first { $0 is IslandPanel && $0.childWindows?.isEmpty == false })
    let stage = window.frame
    let pinned = geometry.open
    island.show()
    #expect(island.expanded)
    #expect(window.frame == stage)
    island.setVisibleSize(pinned.size)
    let host = try #require(window.contentView)
    let outside = NSPoint(x: stage.minX + 1, y: stage.minY + 1)
    #expect(host.hitTest(window.convertPoint(fromScreen: outside)) == nil)
    island.collapse()
    #expect(window.frame == stage)
    island.show()
    occupancy.windows = [systemWindow("WidgetRenderer_Activities",
                                     bounds: geometry.closed.insetBy(dx: 20, dy: 5))]
    island.syncVisibility()
    #expect(!island.isVisible && !island.expanded && window.ignoresMouseEvents)
    #expect(island.autoHideReason == .systemActivity)
    island.show()
    #expect(!island.expanded)
    occupancy.windows = [systemWindow("WidgetRenderer_Activities",
                                     bounds: geometry.closed.insetBy(dx: 20, dy: 5), onScreen: false)]
    island.syncVisibility()
    #expect(island.isVisible && window.frame == stage)
    #expect(island.autoHideReason == nil)
    model.showIsland = false
    #expect(!island.isVisible)
}

@MainActor @Test func showIslandRestoresTheOnScreenPillAfterStartingHidden() throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(false, forKey: "showIsland")
    let model = CoveModel(defaults: defaults)
    let island = IslandController(model: model, openSettings: {}, systemIslandUsage: { _, _ in nil })
    defer { island.close() }
    let layout = try #require(island.geometry)
    let window = try #require(NSApp.windows.first { $0 is IslandPanel && $0.childWindows?.isEmpty == false })

    #expect(!window.isVisible)
    model.showIsland = true
    #expect(window.isVisible && window.alphaValue == 1)
    #expect(window.frame.contains(layout.closed))
    #expect(NSScreen.screens.contains { $0.frame.contains(layout.closed) })
    model.showIsland = false
    #expect(!window.isVisible)
    model.showIsland = true
    #expect(window.isVisible && window.alphaValue == 1 && !island.expanded)
}

@MainActor @Test(arguments: [SystemIslandUsage.Reason.microphone, .camera])
func captureAutoHideIsIndependentOfShowIsland(_ reason: SystemIslandUsage.Reason) throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = CoveModel(defaults: defaults)
    @MainActor final class LiveReasonBox {
        var value: SystemIslandUsage.Reason
        init(_ value: SystemIslandUsage.Reason) { self.value = value }
    }
    let liveReason = LiveReasonBox(reason)
    let island = IslandController(model: model, openSettings: {}, systemIslandUsage: { _, autoHide in
        autoHide ? liveReason.value : nil
    })
    defer { island.close() }

    // Auto-hide is opt-in and OFF by default: active mic/camera never hides Cove.
    #expect(model.showIsland && !model.autoHideForCapture)
    #expect(island.isVisible && island.autoHideReason == nil)
    model.autoHideForCapture = true
    #expect(!island.isVisible && island.autoHideReason == reason)
    model.autoHideForCapture = false
    #expect(island.isVisible && island.autoHideReason == nil)
    model.showIsland = false
    #expect(!island.isVisible && island.autoHideReason == nil)
    model.showIsland = true
    #expect(island.isVisible && !model.autoHideForCapture)
    model.autoHideForCapture = true
    #expect(!island.isVisible && island.autoHideReason == reason && model.showIsland)

    // System HUD/activity overlap is gated behind the same opt-in toggle.
    liveReason.value = .systemActivity
    model.autoHideForCapture = false
    #expect(island.isVisible && island.autoHideReason == nil)
    let restored = CoveModel(defaults: defaults)
    #expect(restored.showIsland && !restored.autoHideForCapture)
}
