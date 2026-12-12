import Testing
@testable import Cove

@Test func macBookProAllowsUpToFourteenCoresAndNinetySixGB() throws {
    let gb = VMResourceLimits.bytesPerGB
    let limits = VMResourceLimits(hostCores: 16, hostMemory: 128 * gb, maxGuestMemory: 128 * gb)
    #expect(limits.cores == 2...14)
    #expect(limits.memoryGB == Array(stride(from: 4, through: 32, by: 2)) + Array(stride(from: 36, through: 96, by: 4)))
    let light = try #require(limits.allocation(for: .light))
    let balanced = try #require(limits.allocation(for: .balanced))
    let max = try #require(limits.allocation(for: .max))
    #expect(light.cores == 4 && light.memoryGB == 8)
    #expect(balanced.cores == 8 && balanced.memoryGB == 32)
    #expect(max.cores == 14 && max.memoryGB == 96)
}

@Test func smallerHostAndVirtualizationCapLeaveRoomForMacOS() throws {
    let gb = VMResourceLimits.bytesPerGB
    let limits = VMResourceLimits(hostCores: 8, hostMemory: 16 * gb, maxGuestMemory: 128 * gb)
    #expect(limits.cores == 2...6)
    #expect(limits.memoryGB == [4, 6, 8, 10, 12])
    let light = try #require(limits.allocation(for: .light))
    let balanced = try #require(limits.allocation(for: .balanced))
    let max = try #require(limits.allocation(for: .max))
    #expect(light.cores == 2 && light.memoryGB == 4)
    #expect(balanced.cores == 4 && balanced.memoryGB == 8)
    #expect(max.cores == 6 && max.memoryGB == 12)
    let capped = VMResourceLimits(hostCores: 2, hostMemory: 128 * gb, maxGuestMemory: 39 * gb - 1)
    #expect(capped.cores == 2...2)
    #expect(capped.memoryGB.suffix(3) == [32, 36, 38])
}
