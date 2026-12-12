import CoreAudio

/// HAL activity metadata only: no audio streams, microphone access, or TCC request.
enum MicrophoneUsage {
    static func isActive() -> Bool {
        let system = AudioObjectID(kAudioObjectSystemObject)
        for process in objects(system, selector: kAudioHardwarePropertyProcessObjectList) {
            guard value(process, kAudioProcessPropertyIsRunningInput) == 1 else { continue }
            for device in objects(process, selector: kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput) {
                guard let transport = value(device, kAudioDevicePropertyTransportType),
                      isLocalCaptureTransport(transport), value(device, kAudioDevicePropertyDeviceIsAlive) == 1 else { continue }
                return true
            }
        }
        return false
    }

    // Prefer missing an ambiguous capture to hiding for loopback, aggregates, headset
    // monitoring, or a Continuity device that stays marked active after use.
    static func isLocalCaptureTransport(_ transport: UInt32) -> Bool {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypePCI,
             kAudioDeviceTransportTypeFireWire, kAudioDeviceTransportTypeThunderbolt: true
        default: false
        }
    }

    private static func objects(_ id: AudioObjectID, selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> ArraySlice<AudioObjectID> {
        var property = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var bytes: UInt32 = 0
        let stride = MemoryLayout<AudioObjectID>.stride
        guard AudioObjectGetPropertyDataSize(id, &property, 0, nil, &bytes) == noErr, bytes >= stride else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(bytes) / stride)
        let result = ids.withUnsafeMutableBytes {
            bytes = UInt32($0.count)
            return AudioObjectGetPropertyData(id, &property, 0, nil, &bytes, $0.baseAddress!)
        }
        return result == noErr ? ids.prefix(Int(bytes) / stride) : []
    }

    private static func value(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var property = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var result: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &property, 0, nil, &size, &result) == noErr ? result : nil
    }
}
