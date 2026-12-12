import Testing
import Virtualization
@testable import Cove

@MainActor
@Test func macOSUsesOnlyNativeTrackpadAndLinuxKeepsUSBPointer() {
    let macOS = VZVirtualMachineConfiguration()
    macOS.platform = VZMacPlatformConfiguration()
    NativeVZEngine.configureInput(in: macOS)
    #expect(macOS.pointingDevices.count == 1)
    #expect(macOS.pointingDevices.first is VZMacTrackpadConfiguration)

    let linux = VZVirtualMachineConfiguration()
    linux.platform = VZGenericPlatformConfiguration()
    NativeVZEngine.configureInput(in: linux)
    #expect(linux.pointingDevices.count == 1)
    #expect(linux.pointingDevices.first is VZUSBScreenCoordinatePointingDeviceConfiguration)
}
