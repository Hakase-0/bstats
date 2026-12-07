import Foundation
import IOKit.ps

struct BatteryInfo {
    var level: Double           // 0-100
    var isCharging: Bool
    var isPluggedIn: Bool = false    // On AC power (may be charging, held, or full)
    var isFullyCharged: Bool = false
    var cycleCount: Int
    var health: Double          // 0-100 (max capacity / design capacity)
    var timeRemaining: TimeInterval  // Seconds until empty (discharging)
    var timeToCharge: TimeInterval   // Seconds until full (charging)
    var wattage: Double         // Current power draw in watts
}

class BatteryMonitor {

    func read() -> BatteryInfo {
        var info = BatteryInfo(level: 0, isCharging: false, cycleCount: 0,
                               health: 100, timeRemaining: 0, timeToCharge: 0, wattage: 0)

        // Use IOKit Power Sources API
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              let firstSource = sources.first,
              let desc = IOPSGetPowerSourceDescription(snapshot, firstSource)?.takeUnretainedValue() as? [String: Any]
        else {
            return info
        }

        if let capacity = desc[kIOPSCurrentCapacityKey] as? Int,
           let maxCapacity = desc[kIOPSMaxCapacityKey] as? Int, maxCapacity > 0 {
            info.level = Double(capacity) / Double(maxCapacity) * 100.0
        }

        if let charging = desc[kIOPSIsChargingKey] as? Bool {
            info.isCharging = charging
        }
        if let state = desc[kIOPSPowerSourceStateKey] as? String {
            info.isPluggedIn = state == kIOPSACPowerValue
        }
        if let charged = desc[kIOPSIsChargedKey] as? Bool {
            info.isFullyCharged = charged
        }

        // Time remaining on battery
        let timeToEmpty = IOPSGetTimeRemainingEstimate()
        if timeToEmpty > 0 {
            info.timeRemaining = timeToEmpty  // Already in seconds
        } else if let tte = desc[kIOPSTimeToEmptyKey] as? Int, tte > 0 {
            // Fallback: read from power source description (in minutes)
            info.timeRemaining = TimeInterval(tte * 60)
        }

        // Time to full charge (in minutes from IOKit power source description)
        if let timeToFull = desc[kIOPSTimeToFullChargeKey] as? Int, timeToFull > 0 {
            info.timeToCharge = TimeInterval(timeToFull * 60)  // Convert minutes → seconds
        }

        // For deeper battery info (cycle count, health, wattage), use IOKit registry
        let deepInfo = readDeepBatteryInfo()
        info.cycleCount = deepInfo.cycleCount
        info.health = deepInfo.health
        info.wattage = deepInfo.wattage

        return info
    }

    private struct DeepBatteryInfo {
        var cycleCount: Int = 0
        var health: Double = 100
        var wattage: Double = 0
    }

    private func readDeepBatteryInfo() -> DeepBatteryInfo {
        var result = DeepBatteryInfo()

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return result }
        defer { IOObjectRelease(service) }

        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = properties?.takeRetainedValue() as? [String: Any] else {
            return result
        }

        // Cycle count
        if let cycles = dict["CycleCount"] as? Int {
            result.cycleCount = cycles
        }

        // Battery health: MaxCapacity / DesignCapacity
        if let maxCap = dict["AppleRawMaxCapacity"] as? Int,
           let designCap = dict["DesignCapacity"] as? Int, designCap > 0 {
            result.health = Double(maxCap) / Double(designCap) * 100.0
        }

        // Current wattage: Voltage * Amperage / 1,000,000
        if let voltage = dict["Voltage"] as? Int,        // mV
           let amperage = dict["Amperage"] as? Int {      // mA (negative = discharging)
            result.wattage = abs(Double(voltage) * Double(amperage)) / 1_000_000.0
        }

        return result
    }
}
