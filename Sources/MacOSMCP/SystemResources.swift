import Darwin
import Foundation
import IOKit.ps

enum SystemResources {
    static func snapshot(sampleDurationMilliseconds: Int) async -> SystemResourcesSnapshot {
        let firstCPUSample = cpuTicks()
        try? await Task.sleep(for: .milliseconds(sampleDurationMilliseconds))
        let secondCPUSample = cpuTicks()

        return SystemResourcesSnapshot(
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            uptimeSeconds: ProcessInfo.processInfo.systemUptime,
            thermalState: thermalStateName(ProcessInfo.processInfo.thermalState),
            lowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled,
            hardware: hardwareSnapshot(),
            cpu: cpuSnapshot(
                first: firstCPUSample,
                second: secondCPUSample,
                sampleDurationMilliseconds: sampleDurationMilliseconds
            ),
            memory: memorySnapshot(),
            disk: diskSnapshot(),
            battery: batterySnapshot()
        )
    }

    private static func hardwareSnapshot() -> HardwareSnapshot {
        let processInfo = ProcessInfo.processInfo
        return HardwareSnapshot(
            modelIdentifier: sysctlString("hw.model"),
            chip: sysctlString("machdep.cpu.brand_string"),
            physicalMemoryBytes: processInfo.physicalMemory,
            processorCount: processInfo.processorCount,
            activeProcessorCount: processInfo.activeProcessorCount
        )
    }

    private static func cpuSnapshot(
        first: CPUTicks?,
        second: CPUTicks?,
        sampleDurationMilliseconds: Int
    ) -> CPUUsageSnapshot {
        var loadAverages = [Double](repeating: 0, count: 3)
        let loadAverageCount = getloadavg(&loadAverages, 3)
        let validLoads = loadAverageCount > 0

        guard let first, let second else {
            return .init(
                sampleDurationMilliseconds: sampleDurationMilliseconds,
                totalUsagePercent: nil,
                userPercent: nil,
                systemPercent: nil,
                nicePercent: nil,
                idlePercent: nil,
                loadAverage1Minute: validLoads ? loadAverages[0] : nil,
                loadAverage5Minutes: loadAverageCount >= 2 ? loadAverages[1] : nil,
                loadAverage15Minutes: loadAverageCount >= 3 ? loadAverages[2] : nil
            )
        }

        let user = second.user &- first.user
        let system = second.system &- first.system
        let nice = second.nice &- first.nice
        let idle = second.idle &- first.idle
        let total = user + system + nice + idle

        guard total > 0 else {
            return .init(
                sampleDurationMilliseconds: sampleDurationMilliseconds,
                totalUsagePercent: nil,
                userPercent: nil,
                systemPercent: nil,
                nicePercent: nil,
                idlePercent: nil,
                loadAverage1Minute: validLoads ? loadAverages[0] : nil,
                loadAverage5Minutes: loadAverageCount >= 2 ? loadAverages[1] : nil,
                loadAverage15Minutes: loadAverageCount >= 3 ? loadAverages[2] : nil
            )
        }

        func percentage(_ ticks: UInt64) -> Double {
            Double(ticks) / Double(total) * 100
        }

        return .init(
            sampleDurationMilliseconds: sampleDurationMilliseconds,
            totalUsagePercent: percentage(user + system + nice),
            userPercent: percentage(user),
            systemPercent: percentage(system),
            nicePercent: percentage(nice),
            idlePercent: percentage(idle),
            loadAverage1Minute: validLoads ? loadAverages[0] : nil,
            loadAverage5Minutes: loadAverageCount >= 2 ? loadAverages[1] : nil,
            loadAverage15Minutes: loadAverageCount >= 3 ? loadAverages[2] : nil
        )
    }

    private static func memorySnapshot() -> MemoryUsageSnapshot {
        let total = ProcessInfo.processInfo.physicalMemory
        var pageSize: vm_size_t = 0
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )

        let pageSizeResult = host_page_size(mach_host_self(), &pageSize)
        let statisticsResult = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }

        guard pageSizeResult == KERN_SUCCESS, statisticsResult == KERN_SUCCESS else {
            return .init(
                totalBytes: total,
                usedBytes: nil,
                availableBytes: nil,
                freeBytes: nil,
                activeBytes: nil,
                inactiveBytes: nil,
                wiredBytes: nil,
                compressedBytes: nil,
                usedPercent: nil,
                definition: "Memory statistics were unavailable."
            )
        }

        let pageBytes = UInt64(pageSize)
        let free = UInt64(statistics.free_count) * pageBytes
        let active = UInt64(statistics.active_count) * pageBytes
        let inactive = UInt64(statistics.inactive_count) * pageBytes
        let speculative = UInt64(statistics.speculative_count) * pageBytes
        let purgeable = UInt64(statistics.purgeable_count) * pageBytes
        let wired = UInt64(statistics.wire_count) * pageBytes
        let compressed = UInt64(statistics.compressor_page_count) * pageBytes
        let used = min(total, active + wired + compressed)
        let available = min(total, free + inactive + speculative + purgeable)

        return .init(
            totalBytes: total,
            usedBytes: used,
            availableBytes: available,
            freeBytes: free,
            activeBytes: active,
            inactiveBytes: inactive,
            wiredBytes: wired,
            compressedBytes: compressed,
            usedPercent: total > 0 ? Double(used) / Double(total) * 100 : nil,
            definition: "usedBytes is active + wired + compressed memory; availableBytes includes free, inactive, speculative, and purgeable pages."
        )
    }

    private static func diskSnapshot() -> DiskUsageSnapshot {
        do {
            let attributes = try FileManager.default.attributesOfFileSystem(forPath: "/")
            let total = (attributes[.systemSize] as? NSNumber)?.uint64Value
            let free = (attributes[.systemFreeSize] as? NSNumber)?.uint64Value
            let used = total.flatMap { total in free.map { total - min(total, $0) } }

            return .init(
                mountPoint: "/",
                totalBytes: total,
                usedBytes: used,
                freeBytes: free,
                usedPercent: total.flatMap { total in
                    guard total > 0, let used else { return nil }
                    return Double(used) / Double(total) * 100
                },
                error: nil
            )
        } catch {
            return .init(
                mountPoint: "/",
                totalBytes: nil,
                usedBytes: nil,
                freeBytes: nil,
                usedPercent: nil,
                error: error.localizedDescription
            )
        }
    }

    private static func batterySnapshot() -> BatterySnapshot {
        let powerSourcesInfo = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let powerSources = IOPSCopyPowerSourcesList(powerSourcesInfo).takeRetainedValue()
            as [CFTypeRef]

        guard let source = powerSources.first,
              let description = IOPSGetPowerSourceDescription(powerSourcesInfo, source)
                .takeUnretainedValue() as? [String: Any]
        else {
            return .init(
                present: false,
                name: nil,
                chargePercent: nil,
                isCharging: nil,
                isFullyCharged: nil,
                powerSource: nil,
                timeToEmptyMinutes: nil,
                timeToFullChargeMinutes: nil
            )
        }

        let currentCapacity = (description[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue
        let maximumCapacity = (description[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue
        let percentage = currentCapacity.flatMap { current in
            maximumCapacity.flatMap { maximum in
                maximum > 0 ? current / maximum * 100 : nil
            }
        }
        let isCharging = (description[kIOPSIsChargingKey] as? NSNumber)?.boolValue

        return .init(
            present: (description[kIOPSIsPresentKey] as? NSNumber)?.boolValue ?? true,
            name: description[kIOPSNameKey] as? String,
            chargePercent: percentage,
            isCharging: isCharging,
            isFullyCharged: (description[kIOPSIsChargedKey] as? NSNumber)?.boolValue,
            powerSource: description[kIOPSPowerSourceStateKey] as? String,
            timeToEmptyMinutes: isCharging == true
                ? nil
                : positiveMinutes(description[kIOPSTimeToEmptyKey]),
            timeToFullChargeMinutes: isCharging == true
                ? positiveMinutes(description[kIOPSTimeToFullChargeKey])
                : nil
        )
    }

    private static func positiveMinutes(_ value: Any?) -> Int? {
        guard let minutes = (value as? NSNumber)?.intValue, minutes >= 0 else {
            return nil
        }
        return minutes
    }

    private static func cpuTicks() -> CPUTicks? {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &load) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }

        guard result == KERN_SUCCESS else { return nil }
        return .init(
            user: UInt64(load.cpu_ticks.0),
            system: UInt64(load.cpu_ticks.1),
            idle: UInt64(load.cpu_ticks.2),
            nice: UInt64(load.cpu_ticks.3)
        )
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }

        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func thermalStateName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}

private struct CPUTicks {
    let user: UInt64
    let system: UInt64
    let idle: UInt64
    let nice: UInt64
}

struct SystemResourcesSnapshot: Codable, Sendable {
    let capturedAt: String
    let operatingSystem: String
    let uptimeSeconds: Double
    let thermalState: String
    let lowPowerModeEnabled: Bool
    let hardware: HardwareSnapshot
    let cpu: CPUUsageSnapshot
    let memory: MemoryUsageSnapshot
    let disk: DiskUsageSnapshot
    let battery: BatterySnapshot
}

struct HardwareSnapshot: Codable, Sendable {
    let modelIdentifier: String?
    let chip: String?
    let physicalMemoryBytes: UInt64
    let processorCount: Int
    let activeProcessorCount: Int
}

struct CPUUsageSnapshot: Codable, Sendable {
    let sampleDurationMilliseconds: Int
    let totalUsagePercent: Double?
    let userPercent: Double?
    let systemPercent: Double?
    let nicePercent: Double?
    let idlePercent: Double?
    let loadAverage1Minute: Double?
    let loadAverage5Minutes: Double?
    let loadAverage15Minutes: Double?
}

struct MemoryUsageSnapshot: Codable, Sendable {
    let totalBytes: UInt64
    let usedBytes: UInt64?
    let availableBytes: UInt64?
    let freeBytes: UInt64?
    let activeBytes: UInt64?
    let inactiveBytes: UInt64?
    let wiredBytes: UInt64?
    let compressedBytes: UInt64?
    let usedPercent: Double?
    let definition: String
}

struct DiskUsageSnapshot: Codable, Sendable {
    let mountPoint: String
    let totalBytes: UInt64?
    let usedBytes: UInt64?
    let freeBytes: UInt64?
    let usedPercent: Double?
    let error: String?
}

struct BatterySnapshot: Codable, Sendable {
    let present: Bool
    let name: String?
    let chargePercent: Double?
    let isCharging: Bool?
    let isFullyCharged: Bool?
    let powerSource: String?
    let timeToEmptyMinutes: Int?
    let timeToFullChargeMinutes: Int?
}
