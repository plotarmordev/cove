import Foundation
import Virtualization

struct VMResourceLimits {
    enum Preset: String, CaseIterable {
        case light = "Light", balanced = "Balanced", max = "Max"
    }

    static let bytesPerGB: UInt64 = 1 << 30
    static let host = VMResourceLimits(
        hostCores: ProcessInfo.processInfo.processorCount,
        hostMemory: ProcessInfo.processInfo.physicalMemory,
        maxGuestMemory: VZVirtualMachineConfiguration.maximumAllowedMemorySize
    )

    let cores: ClosedRange<Int>
    let memoryGB: [Int]

    init(hostCores: Int, hostMemory: UInt64, maxGuestMemory: UInt64) {
        cores = 2...max(2, hostCores - 2)
        let guestBudget = hostMemory / 4 * 3 + hostMemory % 4 * 3 / 4
        let limit = Int(min(maxGuestMemory, guestBudget) / Self.bytesPerGB) / 2 * 2
        memoryGB = Array(stride(from: 4, through: min(32, limit), by: 2))
            + Array(stride(from: 36, through: limit, by: 4))
            + (limit > 32 && limit % 4 != 0 ? [limit] : [])
    }

    func allocation(for preset: Preset) -> (cores: Int, memoryGB: Int)? {
        guard let maxMemory = memoryGB.last else { return nil }
        switch preset {
        case .light:
            return (max(2, (cores.upperBound + 2) / 4), memoryGB.last { $0 <= min(8, max(4, maxMemory / 6)) }!)
        case .balanced:
            return (max(2, (cores.upperBound + 2) / 2), memoryGB.last { $0 <= max(8, maxMemory / 3) }!)
        case .max:
            return (cores.upperBound, maxMemory)
        }
    }
}

struct VMDisplaySetting: Codable, Equatable, Sendable {
    let resolution: Resolution
    let isAutomatic: Bool
}

struct VMConfigChanges: Codable, Equatable, Sendable {
    var cpuCount: Int?
    var memorySize: UInt64?
    var display: VMDisplaySetting?

    var isEmpty: Bool { cpuCount == nil && memorySize == nil && display == nil }

    func merging(_ changes: Self) -> Self {
        Self(cpuCount: changes.cpuCount ?? cpuCount, memorySize: changes.memorySize ?? memorySize,
             display: changes.display ?? display)
    }
}
