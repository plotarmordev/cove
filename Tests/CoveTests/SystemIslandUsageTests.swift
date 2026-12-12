import AppKit
import CoreAudio
import Testing
@testable import Cove

@MainActor @Test func systemIslandBoundsDistinguishAHUDFromPersistentMenuChrome() {
    let zone = CGRect(x: 600, y: 3, width: 264, height: 36)
    #expect(SystemIslandUsage.overlaps(zone: zone, window: CGRect(x: 750, y: 0, width: 80, height: 25),
                                       layer: 25, displayWidth: 1500))
    #expect(!SystemIslandUsage.overlaps(zone: zone, window: CGRect(x: 0, y: 0, width: 1500, height: 40),
                                        layer: 25, displayWidth: 1500))
    #expect(!SystemIslandUsage.overlaps(zone: zone, window: CGRect(x: 1100, y: 0, width: 80, height: 25),
                                        layer: 25, displayWidth: 1500))
    #expect(!SystemIslandUsage.overlaps(zone: zone, window: CGRect(x: 750, y: 0, width: 80, height: 25),
                                        layer: 0, displayWidth: 1500))
}

func systemWindow(_ owner: String, bounds: CGRect, layer: Int = 25, alpha: Double = 1,
                  onScreen: Bool = true) -> [String: Any] {
    [
        kCGWindowOwnerPID as String: Int32(42),
        kCGWindowOwnerName as String: owner,
        kCGWindowBounds as String: bounds.dictionaryRepresentation,
        kCGWindowLayer as String: layer,
        kCGWindowAlpha as String: alpha,
        kCGWindowIsOnscreen as String: onScreen,
    ]
}

@MainActor @Test(arguments: [
    ("WidgetRenderer_Activities", true),
    ("WidgetRenderer_Widgets", false),
    ("ControlCenter", false),
    ("WindowServer", false),
    ("WindowManager", false),
    ("FakeWidgetRenderer_Activities", false),
    ("WidgetRenderer", false),
])
func onlyVisibleTransientSystemWindowsCanCoverTheIsland(_ owner: String, matches: Bool) {
    let zone = CGRect(x: 687.5, y: 6, width: 137, height: 36)
    let hit = systemWindow(owner, bounds: CGRect(x: 710, y: 5, width: 95, height: 25))
    let offCenter = systemWindow(owner, bounds: CGRect(x: 1110, y: 5, width: 95, height: 25))
    #expect(SystemIslandUsage.hasOverlappingWindow([hit], zone: zone, displayWidth: 1512,
                                                   ownPID: 1, isSystemProcess: { _ in true }) == matches)
    #expect(!SystemIslandUsage.hasOverlappingWindow([offCenter], zone: zone, displayWidth: 1512,
                                                    ownPID: 1, isSystemProcess: { _ in true }))
    #expect(!SystemIslandUsage.hasOverlappingWindow([hit], zone: zone, displayWidth: 1512,
                                                    ownPID: 42, isSystemProcess: { _ in true }))
    #expect(!SystemIslandUsage.hasOverlappingWindow([hit], zone: zone, displayWidth: 1512,
                                                    ownPID: 1, isSystemProcess: { _ in false }))
    let hidden = systemWindow(owner, bounds: CGRect(x: 710, y: 5, width: 95, height: 25), onScreen: false)
    let fading = systemWindow(owner, bounds: CGRect(x: 710, y: 5, width: 95, height: 25), alpha: 0.01)
    #expect(!SystemIslandUsage.hasOverlappingWindow([hidden, fading], zone: zone, displayWidth: 1512,
                                                    ownPID: 1, isSystemProcess: { _ in true }))
}

@MainActor @Test func autoHideOffNeverHidesForAnySystemActivity() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    // Both fresh installs and users stuck on either legacy preference start off.
    #expect(!CoveModel(defaults: defaults).autoHideForCapture)
    defaults.set(true, forKey: "autoHide")
    defaults.set(true, forKey: "autoHideForCapture")
    let migrated = CoveModel(defaults: defaults)
    #expect(!migrated.autoHideForCapture)
    migrated.autoHideForCapture = true
    #expect(CoveModel(defaults: defaults).autoHideForCapture)
    migrated.autoHideForCapture = false
    #expect(!CoveModel(defaults: defaults).autoHideForCapture)

    let zone = CGRect(x: 687.5, y: 6, width: 137, height: 36)
    let hit = systemWindow("WidgetRenderer_Activities", bounds: CGRect(x: 710, y: 5, width: 95, height: 25))
    // Even with overlapping LiveActivity/WidgetRenderer windows, mic, or camera: always nil when OFF.
    for microphone in [true, false] {
        for camera in [true, false] {
            #expect(SystemIslandUsage.reason(autoHide: false, microphone: microphone, camera: camera,
                                             windows: [hit], zone: zone, displayWidth: 1512, ownPID: 1,
                                             isSystemProcess: { _ in true }) == nil)
        }
    }
    // The live entry point also returns nil immediately when OFF, before any window scan.
    #expect(SystemIslandUsage.reason(over: zone, autoHideForCapture: false) == nil)
}

@MainActor @Test func autoHideOnStillDetectsMicCameraAndSystemOverlap() {
    let zone = CGRect(x: 687.5, y: 6, width: 137, height: 36)
    let hit = systemWindow("LiveActivities", bounds: CGRect(x: 710, y: 5, width: 95, height: 25))
    #expect(SystemIslandUsage.reason(autoHide: true, microphone: true, camera: true,
                                     windows: [hit], zone: zone, displayWidth: 1512, ownPID: 1,
                                     isSystemProcess: { _ in true }) == .microphone)
    #expect(SystemIslandUsage.reason(autoHide: true, microphone: false, camera: true,
                                     windows: [hit], zone: zone, displayWidth: 1512, ownPID: 1,
                                     isSystemProcess: { _ in true }) == .camera)
    #expect(SystemIslandUsage.reason(autoHide: true, microphone: false, camera: false,
                                     windows: [hit], zone: zone, displayWidth: 1512, ownPID: 1,
                                     isSystemProcess: { _ in true }) == .systemActivity)
    #expect(SystemIslandUsage.reason(autoHide: true, microphone: false, camera: false,
                                     windows: [], zone: zone, displayWidth: 1512, ownPID: 1,
                                     isSystemProcess: { _ in true }) == nil)
}

@Test(arguments: [
    (kAudioDeviceTransportTypeBuiltIn, true),
    (kAudioDeviceTransportTypeUSB, true),
    (kAudioDeviceTransportTypeVirtual, false),
    (kAudioDeviceTransportTypeAggregate, false),
    (kAudioDeviceTransportTypeBluetooth, false),
    (kAudioDeviceTransportTypeBluetoothLE, false),
    (kAudioDeviceTransportTypeContinuityCaptureWireless, false),
    (kAudioDeviceTransportTypeContinuityCaptureWired, false),
    (kAudioDeviceTransportTypeUnknown, false),
])
func captureAutoHideRejectsAmbiguousDeviceTransports(_ transport: UInt32, capturesLocally: Bool) {
    #expect(MicrophoneUsage.isLocalCaptureTransport(transport) == capturesLocally)
}
