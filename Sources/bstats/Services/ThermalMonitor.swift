import Foundation
import IOKit

struct ThermalInfo {
    var cpuTemp: Double
    var gpuTemp: Double
    var ssdTemp: Double
    var fans: [FanReading]
    var pressure: ThermalPressure
}

/// Reads thermal sensors and fan speeds via IOKit SMC access.
///
/// Apple Silicon stores `flt ` values in little-endian byte order.
/// The two-step SMC protocol (getKeyInfo → readKey) is required.
/// Struct must be exactly 80 bytes to match the kernel's SMCParamStruct.
class ThermalMonitor {
    private var connection: io_connect_t = 0
    private var isConnected = false
    /// Key → type/size from getKeyInfo. Static per machine, so each read after the
    /// first is a single SMC call instead of two. Guarded by keyInfoLock (the poll
    /// queue and the fan controller both read through this monitor).
    private var keyInfoCache: [UInt32: SMCKeyInfoStruct] = [:]
    private let keyInfoLock = NSLock()

    init() {
        openConnection()
    }

    deinit {
        if isConnected {
            IOServiceClose(connection)
        }
    }

    func read() -> ThermalInfo {
        let cpuTemp = readCPUTemperature()
        let gpuTemp = readGPUTemperature()
        let ssdTemp = readSSDTemperature()
        let fans = readFanSpeeds()
        let pressure = readThermalPressure()

        return ThermalInfo(
            cpuTemp: cpuTemp,
            gpuTemp: gpuTemp,
            ssdTemp: ssdTemp,
            fans: fans,
            pressure: pressure
        )
    }

    // MARK: - Connection

    private func openConnection() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }

        if IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS {
            isConnected = true
        }
    }

    // MARK: - Two-Step SMC Read

    private func readSMCKey(_ key: String) -> (dataType: UInt32, dataSize: UInt32, bytes: SMCBytes)? {
        guard isConnected else { return nil }
        let keyCode = fourCC(key)

        var input = SMCParamStruct()
        var output = SMCParamStruct()
        input.key = keyCode
        let inSize = MemoryLayout<SMCParamStruct>.size
        var outSize = MemoryLayout<SMCParamStruct>.size

        // Step 1: getKeyInfo (cached after the first successful lookup)
        keyInfoLock.lock()
        let cachedInfo = keyInfoCache[keyCode]
        keyInfoLock.unlock()
        let keyInfo: SMCKeyInfoStruct
        if let cachedInfo {
            keyInfo = cachedInfo
        } else {
            input.data8 = kSMCGetKeyInfo
            guard IOConnectCallStructMethod(connection, kSMCHandleYMCCommand,
                                            &input, inSize, &output, &outSize) == KERN_SUCCESS,
                  output.result == 0 else {
                return nil
            }
            keyInfo = output.keyInfo
            keyInfoLock.lock()
            keyInfoCache[keyCode] = keyInfo
            keyInfoLock.unlock()
        }

        // Step 2: readKey with keyInfo from step 1
        input.keyInfo = keyInfo
        input.data8 = kSMCReadKey

        outSize = MemoryLayout<SMCParamStruct>.size
        guard IOConnectCallStructMethod(connection, kSMCHandleYMCCommand,
                                        &input, inSize, &output, &outSize) == KERN_SUCCESS else {
            return nil
        }

        return (dataType: keyInfo.dataType, dataSize: keyInfo.dataSize, bytes: output.bytes)
    }

    // MARK: - Float Parsing

    /// Parse a temperature float from SMC bytes.
    /// Apple Silicon returns `flt ` in little-endian; Intel in big-endian.
    private func parseFloat(_ b: SMCBytes, dataType: UInt32, dataSize: UInt32) -> Double? {
        if dataType == fourCC("flt ") && dataSize == 4 {
            #if arch(arm64)
            // Apple Silicon: little-endian float
            let bits = UInt32(b.0) | UInt32(b.1) << 8 | UInt32(b.2) << 16 | UInt32(b.3) << 24
            #else
            // Intel: big-endian float
            let bits = UInt32(b.0) << 24 | UInt32(b.1) << 16 | UInt32(b.2) << 8 | UInt32(b.3)
            #endif
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil
        } else if dataType == fourCC("sp78") && dataSize >= 2 {
            let raw = Int16(b.0) << 8 | Int16(b.1)
            return Double(raw) / 256.0
        } else if dataType == fourCC("sp87") && dataSize >= 2 {
            let raw = Int16(b.0) << 8 | Int16(b.1)
            return Double(raw) / 128.0
        }
        return nil
    }

    // MARK: - Temperature Keys

    /// The key that answered last time for each key list (keyed by its first key),
    /// so routine reads cost one SMC call instead of probing the whole list.
    private var workingKey: [String: String] = [:]

    /// Try multiple keys in order, return first valid temperature reading
    private func readTemp(keys: [String]) -> Double {
        let listID = keys.first ?? ""
        if let key = workingKey[listID],
           let result = readSMCKey(key),
           let temp = parseFloat(result.bytes, dataType: result.dataType, dataSize: result.dataSize),
           temp > 0 && temp < 150 {
            return temp
        }
        for key in keys {
            guard let result = readSMCKey(key),
                  let temp = parseFloat(result.bytes, dataType: result.dataType, dataSize: result.dataSize),
                  temp > 0 && temp < 150 else { continue }
            workingKey[listID] = key
            return temp
        }
        return 0
    }

    /// Just the CPU and GPU temperatures — two SMC reads, cheap enough to run
    /// every couple of seconds for the temperature graphs.
    func readChipTemps() -> (cpu: Double, gpu: Double) {
        (readCPUTemperature(), readGPUTemperature())
    }

    /// Current RPM of the first `count` fans — one SMC read each.
    func readFanCurrentRPMs(count: Int) -> [Int?] {
        (0..<count).map { readFanRPM(key: "F\($0)Ac") }
    }

    private func readCPUTemperature() -> Double {
        // Key names vary across Apple Silicon generations:
        //   M1/M2:   Tp09 (E-cluster avg), Tp0T (P-cluster avg), Tp01-Tp08 (cores) — sp78 format
        //   M2/M3:   Tp0C (package), Tp01-Tp0y (cores) — flt format
        //   M4/M5:   Tp0C (package), Tp00-Tp0y (cores), Tp0m, Tp0p — flt format
        //   Intel:   Tc0p (proximity), TC0P, TC0D (die)
        return readTemp(keys: [
            // M1/M2 averaged cluster temps (most stable single reading)
            "Tp09", "Tp0T",
            // M2+ package temp
            "Tp0C",
            // Individual core sensors (present on all M-series)
            "Tp01", "Tp02", "Tp05", "Tp06",
            // M4/M5 additional sensors
            "Tp00", "Tp04", "Tp08", "Tp0m", "Tp0p",
            // Intel fallbacks
            "Tc0p", "Tc0c", "TC0P", "TC0D", "TC0E", "TC0F",
        ])
    }

    private func readGPUTemperature() -> Double {
        // GPU temp keys by generation:
        //   M1/M2:   Tg0p (GPU proximity) — sp78 format
        //   M3:      Tg08, Tg0C, etc. (per-core GPU) — flt format
        //   M4/M5:   Tg08, Tg0C, Tg0O, Tg0R, many Tg* — flt format
        //   Intel:   TG0P, TG0D
        return readTemp(keys: [
            // M1/M2 single GPU proximity sensor
            "Tg0p",
            // M3/M4/M5 per-core GPU sensors
            "Tg08", "Tg0C", "Tg0O", "Tg0R", "Tg0U", "Tg0X",
            // Intel fallbacks
            "TG0P", "TG0D",
        ])
    }

    private func readSSDTemperature() -> Double {
        // SSD/NAND temp keys (fairly consistent across generations):
        //   All M-series: TH0a, TH0x (NAND controller)
        //   M4/M5:        TH0b (second controller)
        //   Some models:  Ts0P (SSD proximity)
        return readTemp(keys: [
            "TH0a", "TH0x", "TH0b",
            "Ts0P", "Ts00",
        ])
    }

    // MARK: - Fan Speeds

    private func readFanSpeeds() -> [FanReading] {
        var fans: [FanReading] = []

        for i in 0..<4 {
            guard let actual = readFanRPM(key: "F\(i)Ac") else { break }
            let target = readFanRPM(key: "F\(i)Tg") ?? actual
            let max = readFanRPM(key: "F\(i)Mx") ?? 6000
            fans.append(FanReading(id: i, currentRPM: actual, targetRPM: target, maxRPM: max))
        }

        return fans
    }

    func readFanRPM(key: String) -> Int? {
        guard let result = readSMCKey(key) else { return nil }

        let b = result.bytes
        if result.dataType == fourCC("fpe2") && result.dataSize >= 2 {
            let raw = UInt16(b.0) << 8 | UInt16(b.1)
            return Int(raw >> 2)
        } else if result.dataType == fourCC("flt ") && result.dataSize == 4 {
            #if arch(arm64)
            let bits = UInt32(b.0) | UInt32(b.1) << 8 | UInt32(b.2) << 16 | UInt32(b.3) << 24
            #else
            let bits = UInt32(b.0) << 24 | UInt32(b.1) << 16 | UInt32(b.2) << 8 | UInt32(b.3)
            #endif
            return Int(Float(bitPattern: bits))
        }
        return nil
    }

    // MARK: - Thermal Pressure

    private func readThermalPressure() -> ThermalPressure {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .nominal
        }
    }

    // MARK: - SMC Write (for fan control)

    /// Write a value to an SMC key. Used for setting fan target RPM.
    func writeSMCKey(_ key: String, fpe2Value: UInt16) -> Bool {
        guard isConnected else { return false }
        let keyCode = fourCC(key)

        // Step 1: getKeyInfo
        var input = SMCParamStruct()
        var output = SMCParamStruct()
        input.key = keyCode
        input.data8 = kSMCGetKeyInfo

        let inSize = MemoryLayout<SMCParamStruct>.size
        var outSize = MemoryLayout<SMCParamStruct>.size

        guard IOConnectCallStructMethod(connection, kSMCHandleYMCCommand,
                                        &input, inSize, &output, &outSize) == KERN_SUCCESS,
              output.result == 0 else {
            return false
        }

        // Step 2: writeKey
        input.keyInfo = output.keyInfo
        input.data8 = kSMCWriteKey

        // fpe2 format: value << 2 stored big-endian in first 2 bytes
        let encoded = fpe2Value << 2
        input.bytes.0 = UInt8((encoded >> 8) & 0xFF)
        input.bytes.1 = UInt8(encoded & 0xFF)

        outSize = MemoryLayout<SMCParamStruct>.size
        let result = IOConnectCallStructMethod(connection, kSMCHandleYMCCommand,
                                               &input, inSize, &output, &outSize)
        return result == KERN_SUCCESS
    }

    /// Write a float value (flt format) to an SMC key. Used on Apple Silicon.
    func writeSMCKeyFloat(_ key: String, value: Float) -> Bool {
        guard isConnected else { return false }
        let keyCode = fourCC(key)

        var input = SMCParamStruct()
        var output = SMCParamStruct()
        input.key = keyCode
        input.data8 = kSMCGetKeyInfo

        let inSize = MemoryLayout<SMCParamStruct>.size
        var outSize = MemoryLayout<SMCParamStruct>.size

        guard IOConnectCallStructMethod(connection, kSMCHandleYMCCommand,
                                        &input, inSize, &output, &outSize) == KERN_SUCCESS,
              output.result == 0 else {
            return false
        }

        input.keyInfo = output.keyInfo
        input.data8 = kSMCWriteKey

        let bits = value.bitPattern
        #if arch(arm64)
        // Apple Silicon: little-endian float
        input.bytes.0 = UInt8(bits & 0xFF)
        input.bytes.1 = UInt8((bits >> 8) & 0xFF)
        input.bytes.2 = UInt8((bits >> 16) & 0xFF)
        input.bytes.3 = UInt8((bits >> 24) & 0xFF)
        #else
        // Intel: big-endian float
        input.bytes.0 = UInt8((bits >> 24) & 0xFF)
        input.bytes.1 = UInt8((bits >> 16) & 0xFF)
        input.bytes.2 = UInt8((bits >> 8) & 0xFF)
        input.bytes.3 = UInt8(bits & 0xFF)
        #endif

        outSize = MemoryLayout<SMCParamStruct>.size
        let result = IOConnectCallStructMethod(connection, kSMCHandleYMCCommand,
                                               &input, inSize, &output, &outSize)
        return result == KERN_SUCCESS
    }

    /// Set fan to manual mode (1) or auto mode (0).
    /// Key: F{i}Md where i is the fan index.
    func setFanMode(fanIndex: Int, manual: Bool) -> Bool {
        guard isConnected else { return false }
        let key = "F\(fanIndex)Md"
        let keyCode = fourCC(key)

        var input = SMCParamStruct()
        var output = SMCParamStruct()
        input.key = keyCode
        input.data8 = kSMCGetKeyInfo

        let inSize = MemoryLayout<SMCParamStruct>.size
        var outSize = MemoryLayout<SMCParamStruct>.size

        guard IOConnectCallStructMethod(connection, kSMCHandleYMCCommand,
                                        &input, inSize, &output, &outSize) == KERN_SUCCESS,
              output.result == 0 else {
            return false
        }

        input.keyInfo = output.keyInfo
        input.data8 = kSMCWriteKey
        input.bytes.0 = manual ? 1 : 0

        outSize = MemoryLayout<SMCParamStruct>.size
        let result = IOConnectCallStructMethod(connection, kSMCHandleYMCCommand,
                                               &input, inSize, &output, &outSize)
        return result == KERN_SUCCESS
    }

    /// Set target RPM for a fan. Reads the key's data type first, then writes
    /// in the correct format (fpe2 for Intel, flt for Apple Silicon).
    func setFanTargetRPM(fanIndex: Int, rpm: Int) -> Bool {
        guard isConnected else { return false }
        let key = "F\(fanIndex)Tg"
        let keyCode = fourCC(key)

        // Step 1: getKeyInfo to determine the data type
        var input = SMCParamStruct()
        var output = SMCParamStruct()
        input.key = keyCode
        input.data8 = kSMCGetKeyInfo

        let inSize = MemoryLayout<SMCParamStruct>.size
        var outSize = MemoryLayout<SMCParamStruct>.size

        guard IOConnectCallStructMethod(connection, kSMCHandleYMCCommand,
                                        &input, inSize, &output, &outSize) == KERN_SUCCESS,
              output.result == 0 else {
            return false
        }

        let dataType = output.keyInfo.dataType

        // Step 2: write using the correct format
        input.keyInfo = output.keyInfo
        input.data8 = kSMCWriteKey

        if dataType == fourCC("flt ") {
            // Apple Silicon: little-endian float
            let bits = Float(rpm).bitPattern
            #if arch(arm64)
            input.bytes.0 = UInt8(bits & 0xFF)
            input.bytes.1 = UInt8((bits >> 8) & 0xFF)
            input.bytes.2 = UInt8((bits >> 16) & 0xFF)
            input.bytes.3 = UInt8((bits >> 24) & 0xFF)
            #else
            input.bytes.0 = UInt8((bits >> 24) & 0xFF)
            input.bytes.1 = UInt8((bits >> 16) & 0xFF)
            input.bytes.2 = UInt8((bits >> 8) & 0xFF)
            input.bytes.3 = UInt8(bits & 0xFF)
            #endif
        } else {
            // Intel: fpe2 format (14.2 fixed point, big-endian)
            let encoded = UInt16(rpm) << 2
            input.bytes.0 = UInt8((encoded >> 8) & 0xFF)
            input.bytes.1 = UInt8(encoded & 0xFF)
        }

        outSize = MemoryLayout<SMCParamStruct>.size
        let result = IOConnectCallStructMethod(connection, kSMCHandleYMCCommand,
                                               &input, inSize, &output, &outSize)
        return result == KERN_SUCCESS
    }

    /// Read the fan count from SMC key "FNum" — authoritative on all Macs.
    func readFanCount() -> Int {
        guard isConnected else { return 0 }
        let keyCode = fourCC("FNum")

        var input = SMCParamStruct()
        var output = SMCParamStruct()

        // Get key info
        input.key = keyCode
        input.data8 = kSMCGetKeyInfo
        let inSize = MemoryLayout<SMCParamStruct>.size
        var outSize = MemoryLayout<SMCParamStruct>.size

        guard IOConnectCallStructMethod(connection, kSMCHandleYMCCommand,
                                        &input, inSize, &output, &outSize) == KERN_SUCCESS,
              output.result == 0 else {
            return 0
        }

        // Read value
        input.keyInfo = output.keyInfo
        input.data8 = kSMCReadKey
        outSize = MemoryLayout<SMCParamStruct>.size

        guard IOConnectCallStructMethod(connection, kSMCHandleYMCCommand,
                                        &input, inSize, &output, &outSize) == KERN_SUCCESS,
              output.result == 0 else {
            return 0
        }

        // FNum is typically a ui8 (1 byte) or ui16 (2 bytes)
        return Int(output.bytes.0)
    }

    /// Read an SMC power key in watts (Apple Silicon `flt `), e.g.
    /// PSTR = total system power, PDTR = power-adapter input, PPBR = battery.
    /// Readable without root. Returns nil if the key doesn't exist on this Mac.
    func readPowerWatts(_ key: String) -> Double? {
        guard let r = readSMCKey(key),
              let w = parseFloat(r.bytes, dataType: r.dataType, dataSize: r.dataSize),
              w.isFinite, w >= 0, w < 2000 else { return nil }
        return w
    }

    /// Get the maximum RPM for a fan.
    func getFanMaxRPM(fanIndex: Int) -> Int {
        return readFanRPM(key: "F\(fanIndex)Mx") ?? 6000
    }

    /// Get the minimum RPM for a fan.
    func getFanMinRPM(fanIndex: Int) -> Int {
        return readFanRPM(key: "F\(fanIndex)Mn") ?? 0
    }
}

// MARK: - SMC Constants

private let kSMCHandleYMCCommand: UInt32 = 2
private let kSMCGetKeyInfo: UInt8 = 9
private let kSMCReadKey: UInt8 = 5
private let kSMCWriteKey: UInt8 = 6

// MARK: - SMC Struct (exactly 80 bytes to match kernel's SMCParamStruct)

private typealias SMCBytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                              UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                              UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                              UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)

private struct SMCParamStruct {
    var key: UInt32 = 0
    var vers = SMCVersionStruct()
    var _pad0: UInt16 = 0
    var pLimitData = SMCPLimitStruct()
    var keyInfo = SMCKeyInfoStruct()
    var _pad1: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
                           0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
}

private struct SMCVersionStruct {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

private struct SMCPLimitStruct {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

private struct SMCKeyInfoStruct {
    var dataSize: UInt32 = 0    // kernel uses natural_t (UInt32), NOT IOByteCount
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
}

// MARK: - Helpers

private func fourCC(_ str: String) -> UInt32 {
    let bytes = Array(str.utf8)
    guard bytes.count >= 4 else { return 0 }
    return UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 |
           UInt32(bytes[2]) << 8 | UInt32(bytes[3])
}
