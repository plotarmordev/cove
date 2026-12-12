import AppKit
import CoreMediaIO

@MainActor enum SystemIslandUsage {
    enum Reason: String {
        case microphone = "Microphone active"
        case camera = "Camera active"
        case systemActivity = "System activity"
    }

    /// Capture metadata only. The app does not open cameras or read window titles or pixels.
    static func reason(over pill: CGRect, autoHideForCapture: Bool) -> Reason? {
        guard autoHideForCapture else { return nil }
        if MicrophoneUsage.isActive() { return .microphone }
        if cameraActive() { return .camera }
        guard let primary = NSScreen.screens.first,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: pill.midX, y: pill.midY)) }),
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let zone = CGRect(x: pill.minX, y: primary.frame.maxY - pill.maxY, width: pill.width, height: pill.height)
        return reason(autoHide: autoHideForCapture, microphone: false, camera: false, windows: windows,
                      zone: zone, displayWidth: screen.frame.width,
                      ownPID: ProcessInfo.processInfo.processIdentifier, isSystemProcess: isSystemProcess)
    }

    /// Pure core: Auto-hide is opt-in; when it is OFF Cove never yields to system windows,
    /// including Dynamic Island activities a swipe leaves registered after they hide.
    static func reason(autoHide: Bool, microphone: Bool, camera: Bool, windows: [[String: Any]],
                       zone: CGRect, displayWidth: CGFloat, ownPID: Int32,
                       isSystemProcess: (Int32) -> Bool) -> Reason? {
        guard autoHide else { return nil }
        if microphone { return .microphone }
        if camera { return .camera }
        return hasOverlappingWindow(windows, zone: zone, displayWidth: displayWidth,
                                    ownPID: ownPID, isSystemProcess: isSystemProcess) ? .systemActivity : nil
    }

    static func hasOverlappingWindow(_ windows: [[String: Any]], zone: CGRect, displayWidth: CGFloat,
                                     ownPID: Int32, isSystemProcess: (Int32) -> Bool) -> Bool {
        for window in windows {
            guard let ownerPID = window[kCGWindowOwnerPID as String] as? Int32, ownerPID != ownPID,
                  let owner = window[kCGWindowOwnerName as String] as? String,
                  owners.contains(owner),
                  window[kCGWindowIsOnscreen as String] as? Bool == true,
                  let layer = window[kCGWindowLayer as String] as? Int,
                  let alpha = window[kCGWindowAlpha as String] as? Double, alpha >= 0.1,
                  let rawBounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let bounds = CGRect(dictionaryRepresentation: rawBounds as CFDictionary) else { continue }
            if overlaps(zone: zone, window: bounds, layer: layer, displayWidth: displayWidth),
               isSystemProcess(ownerPID) { return true }
        }
        return false
    }

    // General system UI owners also keep persistent top-level windows in the menu bar.
    // Only yield on overlap to processes known to host transient activities and HUDs.
    private static let owners: Set<String> = [
        "OSDUIHelper", "LiveActivities", "LiveActivitiesAgent", "liveactivitiesd",
        "NowPlaying", "NowPlayingUIService", "nowplayingd", "WidgetRenderer_Activities"
    ]

    private static func isSystemProcess(_ pid: Int32) -> Bool {
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let length = path.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard length > 0 else { return false }
        let executable = String(decoding: path.prefix(Int(length)).prefix { $0 != 0 }, as: UTF8.self)
        return executable.hasPrefix("/System/Library/") || executable.hasPrefix("/usr/libexec/")
    }

    static func overlaps(zone: CGRect, window: CGRect, layer: Int, displayWidth: CGFloat) -> Bool {
        let overlap = zone.intersection(window)
        // Ignore zero-layer windows and full-width menu-bar/desktop chrome.
        return layer > 0 && window.width < 0.8 * displayWidth && overlap.width >= 8 && overlap.height >= 8
    }

    private static func cameraActive() -> Bool {
        var list = address(kCMIOHardwarePropertyDevices)
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr,
              size >= MemoryLayout<CMIOObjectID>.stride else { return false }
        let stride = MemoryLayout<CMIOObjectID>.stride
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / stride)
        var used: UInt32 = 0
        let result = devices.withUnsafeMutableBytes {
            CMIOObjectGetPropertyData(system, &list, 0, nil, UInt32($0.count), &used, $0.baseAddress!)
        }
        guard result == noErr else { return false }
        var streams = address(kCMIODevicePropertyStreams, scope: kCMIODevicePropertyScopeInput)
        var running = address(kCMIODevicePropertyDeviceIsRunningSomewhere)
        var transport = address(kCMIODevicePropertyTransportType)
        var alive = address(kCMIODevicePropertyDeviceIsAlive)
        for device in devices.prefix(Int(used) / stride) {
            var bytes: UInt32 = 0
            guard CMIOObjectGetPropertyDataSize(device, &streams, 0, nil, &bytes) == noErr, bytes > 0,
                  read(device, &transport).map(MicrophoneUsage.isLocalCaptureTransport) == true,
                  read(device, &alive) == 1 else { continue }
            if read(device, &running) == 1 { return true }
        }
        return false
    }

    private static func read(_ device: CMIOObjectID, _ property: inout CMIOObjectPropertyAddress) -> UInt32? {
        var value: UInt32 = 0
        var used: UInt32 = 0
        return CMIOObjectGetPropertyData(device, &property, 0, nil, 4, &used, &value) == noErr ? value : nil
    }

    private static func address(_ selector: Int, scope: Int = kCMIOObjectPropertyScopeGlobal) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: UInt32(selector), mScope: UInt32(scope),
                                 mElement: UInt32(kCMIOObjectPropertyElementMain))
    }
}
