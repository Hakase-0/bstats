import Foundation

struct SystemSnapshot {
    // CPU
    var cpuUsage: Double = 0                    // Overall %
    var perCoreUsage: [Double] = []             // Per-core %
    var cpuTemperature: Double = 0              // Celsius
    var coreClusterTypes: [String] = []         // "P" or "E" per core
    var coreClusterIds: [Int] = []              // cluster ID per core
    var perCoreFreqPct: [Double] = []            // per-core avg frequency as % of max
    var thermalPressure: ThermalPressure = .nominal
    var topCPUProcesses: [ProcessCPUInfo] = []
    var cpuCoreCount: Int = 0
    var cpuPerfCoreCount: Int = 0
    var cpuEffCoreCount: Int = 0

    // Memory
    var memoryUsed: UInt64 = 0                  // Bytes
    var memoryTotal: UInt64 = 0                 // Bytes
    var memoryPressure: Double = 0              // %
    var memoryWired: UInt64 = 0
    var memoryActive: UInt64 = 0
    var memoryInactive: UInt64 = 0
    var memoryCompressed: UInt64 = 0
    var memoryFree: UInt64 = 0
    var memoryPurgeable: UInt64 = 0
    var swapUsed: UInt64 = 0
    var topMemoryProcesses: [ProcessMemoryInfo] = []

    // GPU
    var gpuUsage: Double = 0                    // %
    var gpuTemperature: Double = 0              // Celsius
    var gpuMemoryUsed: UInt64 = 0               // Bytes (unified memory allocated to GPU)
    var gpuMemoryTotal: UInt64 = 0
    var gpuCoreCount: Int = 0
    var gpuFamily: String = ""
    var topGPUProcesses: [GPUProcessInfo] = []
    var displayFPS: Double = 0                  // Current display refresh rate (Hz)

    // MLX
    var mlxProcesses: [MLXProcessInfo] = []
    var mlxTotalGPUMemory: UInt64 = 0           // Bytes used by MLX processes
    var mlxActive: Bool = false

    // Thermal / Fans
    var fanSpeeds: [FanReading] = []
    var ssdTemperature: Double = 0

    // Network
    var downloadRate: Double = 0                // Bytes/sec
    var uploadRate: Double = 0                  // Bytes/sec
    var activeNetwork: ActiveNetwork?       // nil = not connected
    var ipAddresses: [IPAddressInfo] = []
    var topNetworkProcesses: [NetworkProcessInfo] = []

    // Battery
    var batteryLevel: Double = 0                // %
    var isCharging: Bool = false
    var isPluggedIn: Bool = false
    var isFullyCharged: Bool = false

    /// Plugged in but intentionally not charging (charge limit / Optimized
    /// Battery Charging / Low Power hold) — and not simply full.
    var isChargeOnHold: Bool {
        isPluggedIn && !isCharging && !isFullyCharged && batteryLevel < 99.5
    }
    var cycleCount: Int = 0
    var batteryHealth: Double = 0               // %
    var timeRemaining: TimeInterval = 0         // Seconds until empty
    var timeToCharge: TimeInterval = 0          // Seconds until full
    var wattage: Double = 0                     // Current power draw

    // Power (watts)
    var systemPower: Double = 0          // SMC PSTR — whole system
    var adapterPower: Double = 0         // SMC PDTR — charger input
    var batteryPower: Double = 0         // SMC PPBR — out of the battery
    var cpuPower: Double = 0             // IOReport CPU, or sum of per-app measured CPU
    var gpuPower: Double = 0             // IOReport GPU Energy
    var anePower: Double = 0             // IOReport ANE (Neural Engine)
    var dramPower: Double = 0            // IOReport DRAM
    var powerHistory: [Double] = []
    var appPower: [AppPowerInfo] = []

    // Disk
    var diskUsed: UInt64 = 0
    var diskTotal: UInt64 = 0
    var diskReadRate: Double = 0                // Bytes/sec
    var diskWriteRate: Double = 0               // Bytes/sec

    // History (sparkline data)
    var cpuHistory: [Double] = []
    var gpuHistory: [Double] = []
    var cpuTempHistory: [Double] = []           // Celsius
    var gpuTempHistory: [Double] = []           // Celsius
    var fanHistories: [[Double]] = []           // RPM, one history per fan
    var memoryHistory: [Double] = []
    var networkDownHistory: [Double] = []
    var networkUpHistory: [Double] = []

    // Bluetooth
    var bluetoothDevices: [BluetoothDeviceInfo] = []

    var timestamp: Date = Date()
}

enum ThermalPressure: String {
    case nominal = "Nominal"
    case fair = "Fair"
    case serious = "Serious"
    case critical = "Critical"
}

struct FanReading {
    var id: Int
    var currentRPM: Int
    var targetRPM: Int
    var maxRPM: Int
}

/// The network connection traffic currently goes through.
struct ActiveNetwork: Equatable {
    enum Kind { case wifi, wired, vpn }

    var kind: Kind
    var name: String             // Wi-Fi network name if readable, else the service name ("Wi-Fi")
    var interface: String        // BSD name, e.g. "en0"

    var icon: String {
        switch kind {
        case .wifi:  return "wifi"
        case .wired: return "cable.connector"
        case .vpn:   return "network.badge.shield.half.filled"
        }
    }

    /// "Wi-Fi · en0", without repeating the kind when it's already the name.
    var detail: String {
        let label: String
        switch kind {
        case .wifi:  label = "Wi-Fi"
        case .wired: label = "Wired"
        case .vpn:   label = "VPN"
        }
        return label == name ? interface : "\(label) · \(interface)"
    }
}

struct NetworkProcessInfo: Identifiable {
    var id: String { name }
    var name: String
    var downloadRate: Double     // Bytes/sec
    var uploadRate: Double       // Bytes/sec
}

struct GPUProcessInfo: Identifiable {
    var id: pid_t { pid }
    var pid: pid_t
    var name: String
    var gpuUsage: Double            // GPU time % over the polling interval
    var memoryFootprint: UInt64     // physical memory footprint (bytes)
}

struct ProcessCPUInfo: Identifiable {
    var id: pid_t { pid }
    var pid: pid_t
    var name: String
    var cpuUsage: Double            // % (can exceed 100 on multi-core)
    var threadCount: Int
}

struct IPAddressInfo: Identifiable {
    var id: String { "\(interface):\(address)" }
    var interface: String           // e.g. "en0"
    var address: String             // e.g. "192.168.1.42"
    var isIPv6: Bool
}

struct ProcessMemoryInfo: Identifiable {
    var id: pid_t { pid }
    var pid: pid_t
    var name: String
    var memory: UInt64              // Resident memory in bytes
}

enum BluetoothDeviceCategory: String {
    case keyboard = "Keyboard"
    case mouse = "Mouse"
    case trackpad = "Trackpad"
    case headphones = "Headphones"
    case gamepad = "Gamepad"
    case other = "Other"

    var icon: String {
        switch self {
        case .keyboard:   return "keyboard"
        case .mouse:      return "computermouse"
        case .trackpad:   return "rectangle.and.hand.point.up.left"
        case .headphones: return "headphones"
        case .gamepad:    return "gamecontroller"
        case .other:      return "dot.radiowaves.right"
        }
    }
}

struct BluetoothDeviceInfo: Identifiable {
    var id: String { address }
    var name: String
    var address: String
    var category: BluetoothDeviceCategory
    var isConnected: Bool
    var batteryLevel: Int?       // 0-100, nil if unknown
    var rssi: Int?               // signal strength
}

struct MLXProcessInfo {
    var pid: pid_t
    var name: String
    var gpuMemory: UInt64                       // Bytes
    var modelName: String?                      // Detected model name if available
    var tokensPerSecond: Double?                // If inferable from process
}

extension Double {
    /// Per-process usage, which can exceed 100% (multiple cores / GPU queues).
    var processPercent: String { String(format: "%.1f%%", self) }
}

extension Double {
    /// Graph axis label: rounded up to a whole percent.
    var graphAxisPercent: String {
        let up = (self - 1e-9).rounded(.up)   // tolerance keeps exact integers (42.0 → 42)
        return String(format: "%.0f%%", max(up, 0))
    }
}
