/// bstats-fan-helper: A minimal root-privileged helper that performs SMC writes for fan control.
/// Communicates via a Unix domain socket. Launched with admin privileges by the main app.
/// Usage: bstats-fan-helper --socket /path/to/socket

import Foundation
import IOKit

// MARK: - SMC Interface

private let kSMCHandleYMCCommand: UInt32 = 2
private let kSMCGetKeyInfo: UInt8 = 9
private let kSMCReadKey: UInt8 = 5
private let kSMCWriteKey: UInt8 = 6

// MUST match the kernel's SMCParamStruct exactly — layout is critical
private typealias SMCBytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                              UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                              UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                              UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)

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
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
}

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

private func fourCC(_ s: String) -> UInt32 {
    var result: UInt32 = 0
    for (i, c) in s.utf8.enumerated() where i < 4 {
        result |= UInt32(c) << UInt32((3 - i) * 8)
    }
    return result
}

private var smcConnection: io_connect_t = 0

private func openSMC() -> Bool {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
    guard service != 0 else { return false }
    defer { IOObjectRelease(service) }
    return IOServiceOpen(service, mach_task_self_, 0, &smcConnection) == KERN_SUCCESS
}

private func closeSMC() {
    if smcConnection != 0 {
        IOServiceClose(smcConnection)
        smcConnection = 0
    }
}

private func readKeyRaw(_ key: String) -> (info: SMCKeyInfoStruct, bytes: [UInt8])? {
    let keyCode = fourCC(key)

    // Get key info
    var infoIn = SMCParamStruct()
    var infoOut = SMCParamStruct()
    infoIn.key = keyCode
    infoIn.data8 = kSMCGetKeyInfo
    let inSize = MemoryLayout<SMCParamStruct>.size
    var outSize = MemoryLayout<SMCParamStruct>.size
    guard IOConnectCallStructMethod(smcConnection, kSMCHandleYMCCommand,
                                    &infoIn, inSize, &infoOut, &outSize) == KERN_SUCCESS,
          infoOut.result == 0 else {
        return nil
    }

    // Read value
    var readIn = SMCParamStruct()
    var readOut = SMCParamStruct()
    readIn.key = keyCode
    readIn.keyInfo = infoOut.keyInfo
    readIn.data8 = kSMCReadKey
    outSize = MemoryLayout<SMCParamStruct>.size
    guard IOConnectCallStructMethod(smcConnection, kSMCHandleYMCCommand,
                                    &readIn, inSize, &readOut, &outSize) == KERN_SUCCESS,
          readOut.result == 0 else {
        return nil
    }

    let dataSize = Int(infoOut.keyInfo.dataSize)
    let bytes: [UInt8] = withUnsafePointer(to: readOut.bytes) { ptr in
        let raw = UnsafeRawPointer(ptr)
        return (0..<dataSize).map { raw.load(fromByteOffset: $0, as: UInt8.self) }
    }

    return (infoOut.keyInfo, bytes)
}

private func readKeyInfo(_ key: String) -> SMCKeyInfoStruct? {
    let keyCode = fourCC(key)
    var input = SMCParamStruct()
    var output = SMCParamStruct()
    input.key = keyCode
    input.data8 = kSMCGetKeyInfo
    let inSize = MemoryLayout<SMCParamStruct>.size
    var outSize = MemoryLayout<SMCParamStruct>.size
    guard IOConnectCallStructMethod(smcConnection, kSMCHandleYMCCommand,
                                    &input, inSize, &output, &outSize) == KERN_SUCCESS,
          output.result == 0 else {
        return nil
    }
    return output.keyInfo
}

private func writeKey(_ key: String, bytes: [UInt8]) -> Bool {
    let keyCode = fourCC(key)

    // Get key info first
    var infoInput = SMCParamStruct()
    var infoOutput = SMCParamStruct()
    infoInput.key = keyCode
    infoInput.data8 = kSMCGetKeyInfo
    let inSize = MemoryLayout<SMCParamStruct>.size
    var outSize = MemoryLayout<SMCParamStruct>.size

    let infoResult = IOConnectCallStructMethod(smcConnection, kSMCHandleYMCCommand,
                                                &infoInput, inSize, &infoOutput, &outSize)

    // Write
    var input = SMCParamStruct()
    var output = SMCParamStruct()
    input.key = keyCode
    input.data8 = kSMCWriteKey

    if infoResult == KERN_SUCCESS && infoOutput.result == 0 {
        input.keyInfo = infoOutput.keyInfo
    } else {
        var ki = SMCKeyInfoStruct()
        ki.dataSize = UInt32(bytes.count)
        if bytes.count == 1 { ki.dataType = fourCC("ui8 ") }
        else if bytes.count == 2 { ki.dataType = fourCC("fpe2") }
        else if bytes.count == 4 { ki.dataType = fourCC("flt ") }
        input.keyInfo = ki
    }

    withUnsafeMutablePointer(to: &input.bytes) { ptr in
        let raw = UnsafeMutableRawPointer(ptr)
        for (i, b) in bytes.enumerated() where i < 32 {
            raw.storeBytes(of: b, toByteOffset: i, as: UInt8.self)
        }
    }

    outSize = MemoryLayout<SMCParamStruct>.size
    let result = IOConnectCallStructMethod(smcConnection, kSMCHandleYMCCommand,
                                           &input, inSize, &output, &outSize)
    return result == KERN_SUCCESS && output.result == 0
}

// MARK: - Apple Silicon Fan Control

/// Whether fan control unlock is active
private var ftstUnlocked = false
/// Whether this hardware uses lowercase md keys (M5+)
private var usesLowercaseMd = false

/// Unlock fan control. Tries multiple approaches for different hardware.
private func unlockAppleSilicon() -> Bool {
    log("Attempting fan control unlock...")

    // Check which mode key exists
    if readKeyInfo("F0md") != nil {
        usesLowercaseMd = true
        log("Found F0md (lowercase) — M5-style fan control")
        // On M5, no Ftst needed — just write F0md=1 to switch to manual
        // We don't write mode here — it's done per-command in setFanMode
        ftstUnlocked = true
        return true
    }

    // Try Ftst approach (M1-M4)
    if writeKey("Ftst", bytes: [1]) {
        log("Ftst=1 write succeeded")
        // Poll F0Md for transition
        for attempt in 0..<60 {
            if let raw = readKeyRaw("F0Md") {
                let modeValue = raw.bytes.first ?? 255
                if modeValue == 0 || modeValue == 1 {
                    ftstUnlocked = true
                    log("Ftst unlock successful after \(attempt) attempts")
                    return true
                }
            }
            usleep(100_000)
        }
        ftstUnlocked = true
        log("Ftst: F0Md didn't transition but proceeding")
        return true
    }

    log("No supported fan control mechanism found")
    return false
}

private func lockAppleSilicon() {
    #if arch(arm64)
    _ = writeKey("Ftst", bytes: [0])
    ftstUnlocked = false
    #endif
}

/// Refresh the Ftst lock — must be called periodically or thermalmonitord reclaims control
private func refreshFtst() {
    #if arch(arm64)
    guard ftstUnlocked else { return }
    _ = writeKey("Ftst", bytes: [1])
    #endif
}

// MARK: - Fan Control Commands

private func setFanMode(fanIndex: Int, manual: Bool) -> Bool {
    // Try lowercase 'md' first (M5 and newer Apple Silicon)
    let lcKey = "F\(fanIndex)md"
    if readKeyInfo(lcKey) != nil {
        let ok = writeKey(lcKey, bytes: [manual ? 1 : 0])
        log("setFanMode: \(lcKey)=\(manual ? 1 : 0) ok=\(ok)")
        return ok
    }
    // Try uppercase 'Md' (M1-M4 and Intel)
    let ucKey = "F\(fanIndex)Md"
    if readKeyInfo(ucKey) != nil {
        let ok = writeKey(ucKey, bytes: [manual ? 1 : 0])
        log("setFanMode: \(ucKey)=\(manual ? 1 : 0) ok=\(ok)")
        return ok
    }
    // Try Ftst as last resort (M1-M4 unlock mechanism)
    #if arch(arm64)
    if manual { refreshFtst() }
    return ftstUnlocked
    #else
    return false
    #endif
}

private func setFanTargetRPM(fanIndex: Int, rpm: Int) -> Bool {
    let key = "F\(fanIndex)Tg"
    guard let keyInfo = readKeyInfo(key) else {
        log("setFanTargetRPM: readKeyInfo failed for \(key)")
        return false
    }

    let bytes: [UInt8]
    if keyInfo.dataType == fourCC("flt ") {
        // Apple Silicon: 4-byte IEEE 754 float, little-endian
        let bits = Float(rpm).bitPattern
        bytes = [
            UInt8(bits & 0xFF),
            UInt8((bits >> 8) & 0xFF),
            UInt8((bits >> 16) & 0xFF),
            UInt8((bits >> 24) & 0xFF),
        ]
    } else {
        // Intel: fpe2 (14.2 fixed point, big-endian)
        let encoded = UInt16(clamping: rpm) << 2
        bytes = [
            UInt8((encoded >> 8) & 0xFF),
            UInt8(encoded & 0xFF),
        ]
    }

    let ok = writeKey(key, bytes: bytes)
    log("setFanTargetRPM: fan=\(fanIndex) rpm=\(rpm) type=\(keyInfo.dataType == fourCC("flt ") ? "flt" : "fpe2") ok=\(ok)")
    return ok
}

// MARK: - Logging

private var logFile: FileHandle?

private func log(_ msg: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())): \(msg)\n"
    if let data = line.data(using: .utf8) {
        if logFile == nil {
            let path = "/tmp/bstats-fan-helper.log"
            if !FileManager.default.fileExists(atPath: path) {
                FileManager.default.createFile(atPath: path, contents: nil)
            }
            logFile = FileHandle(forWritingAtPath: path)
            logFile?.seekToEndOfFile()
        }
        logFile?.write(data)
    }
}

// MARK: - Command Processing

private func handleCommand(_ line: String) -> String {
    guard let data = line.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let cmd = json["cmd"] as? String else {
        return "{\"ok\":false,\"error\":\"invalid command\"}\n"
    }

    switch cmd {
    case "ping":
        return "{\"ok\":true}\n"

    case "unlock":
        let ok = unlockAppleSilicon()
        // Read back Ftst to verify
        var ftstVal = "nil"
        if let raw = readKeyRaw("Ftst") {
            ftstVal = raw.bytes.map { "\($0)" }.joined(separator: ",")
        }
        var f0md = "nil"
        if let raw = readKeyRaw("F0Md") {
            f0md = "\(raw.bytes.first ?? 255)"
        }
        log("unlock result: ok=\(ok) Ftst=[\(ftstVal)] F0Md=\(f0md)")
        return "{\"ok\":\(ok),\"Ftst\":\"[\(ftstVal)]\",\"F0Md\":\"\(f0md)\"}\n"

    case "lock":
        lockAppleSilicon()
        return "{\"ok\":true}\n"

    case "set_mode":
        guard let fan = json["fan"] as? Int, let manual = json["manual"] as? Bool else {
            return "{\"ok\":false,\"error\":\"missing fan or manual\"}\n"
        }
        let ok = setFanMode(fanIndex: fan, manual: manual)
        return "{\"ok\":\(ok)}\n"

    case "set_rpm":
        guard let fan = json["fan"] as? Int, let rpm = json["rpm"] as? Int else {
            return "{\"ok\":false,\"error\":\"missing fan or rpm\"}\n"
        }
        let ok = setFanTargetRPM(fanIndex: fan, rpm: rpm)
        // Read back the target to verify it stuck
        var readBack = "nil"
        if let raw = readKeyRaw("F\(fan)Tg") {
            if raw.info.dataType == fourCC("flt ") && raw.bytes.count >= 4 {
                let bits = UInt32(raw.bytes[0]) | (UInt32(raw.bytes[1]) << 8) |
                           (UInt32(raw.bytes[2]) << 16) | (UInt32(raw.bytes[3]) << 24)
                readBack = String(format: "%.0f", Float(bitPattern: bits))
            } else if raw.bytes.count >= 2 {
                let val = (UInt16(raw.bytes[0]) << 8) | UInt16(raw.bytes[1])
                readBack = "\(val >> 2)"
            }
        }
        // Also read actual RPM to see if fan responded
        var actualRPM = "nil"
        if let raw = readKeyRaw("F\(fan)Ac") {
            if raw.info.dataType == fourCC("flt ") && raw.bytes.count >= 4 {
                let bits = UInt32(raw.bytes[0]) | (UInt32(raw.bytes[1]) << 8) |
                           (UInt32(raw.bytes[2]) << 16) | (UInt32(raw.bytes[3]) << 24)
                actualRPM = String(format: "%.0f", Float(bitPattern: bits))
            } else if raw.bytes.count >= 2 {
                let val = (UInt16(raw.bytes[0]) << 8) | UInt16(raw.bytes[1])
                actualRPM = "\(val >> 2)"
            }
        }
        log("set_rpm fan=\(fan) rpm=\(rpm) ok=\(ok) readBack=\(readBack) actual=\(actualRPM)")
        return "{\"ok\":\(ok),\"readBack\":\(readBack),\"actual\":\(actualRPM)}\n"

    case "probe":
        // Check which fan control keys exist on this hardware
        let hasFtst = readKeyRaw("Ftst") != nil
        let hasF0Md = readKeyRaw("F0Md") != nil  // M1-M4 uppercase
        let hasF0md = readKeyRaw("F0md") != nil   // M5+ lowercase
        let hasFS = readKeyRaw("FS! ") != nil
        let hasFNum = readKeyRaw("FNum") != nil
        // Try writing F0Tg and reading back to see if writes persist
        var writeSticks = false
        if let ki = readKeyInfo("F0Tg"), ki.dataType == fourCC("flt ") {
            let testRPM: Float = 2000.0
            let bits = testRPM.bitPattern
            let testBytes: [UInt8] = [UInt8(bits & 0xFF), UInt8((bits>>8)&0xFF),
                                       UInt8((bits>>16)&0xFF), UInt8((bits>>24)&0xFF)]
            if writeKey("F0Tg", bytes: testBytes) {
                usleep(50_000) // 50ms
                if let rb = readKeyRaw("F0Tg"), rb.bytes.count >= 4 {
                    let rbBits = UInt32(rb.bytes[0]) | (UInt32(rb.bytes[1])<<8) | (UInt32(rb.bytes[2])<<16) | (UInt32(rb.bytes[3])<<24)
                    let rbVal = Float(bitPattern: rbBits)
                    writeSticks = rbVal > 100 // If readback > 100, write persisted
                }
                // Reset to 0
                _ = writeKey("F0Tg", bytes: [0,0,0,0])
            }
        }
        let supported = hasFtst || hasF0Md || hasF0md || writeSticks
        log("probe: Ftst=\(hasFtst) F0Md=\(hasF0Md) F0md=\(hasF0md) FS!=\(hasFS) writeSticks=\(writeSticks) supported=\(supported)")
        return "{\"ok\":true,\"supported\":\(supported),\"Ftst\":\(hasFtst),\"F0Md\":\(hasF0Md),\"F0md\":\(hasF0md),\"writeSticks\":\(writeSticks)}\n"

    case "diag":
        let ver = 3  // Protocol version — must match FanHelperManager check
        let conn = smcConnection != 0
        let uid = getuid()
        let euid = geteuid()
        let ftst = ftstUnlocked
        var f0md: String = "nil"
        if let raw = readKeyRaw("F0Md") {
            f0md = "\(raw.bytes.first ?? 255)"
        }
        var f0ac: String = "nil"
        if let raw = readKeyRaw("F0Ac") {
            let info = raw.info
            if info.dataType == fourCC("flt ") && raw.bytes.count >= 4 {
                let bits = UInt32(raw.bytes[0]) | (UInt32(raw.bytes[1]) << 8) |
                           (UInt32(raw.bytes[2]) << 16) | (UInt32(raw.bytes[3]) << 24)
                f0ac = String(format: "%.0f", Float(bitPattern: bits))
            } else if raw.bytes.count >= 2 {
                let val = (UInt16(raw.bytes[0]) << 8) | UInt16(raw.bytes[1])
                f0ac = "\(val >> 2)"
            }
        }
        return "{\"ok\":true,\"ver\":\(ver),\"conn\":\(conn),\"uid\":\(uid),\"euid\":\(euid),\"ftst\":\(ftst),\"F0Md\":\"\(f0md)\",\"F0Ac\":\"\(f0ac)\"}\n"

    case "quit":
        lockAppleSilicon()
        closeSMC()
        return "{\"ok\":true}\n"

    default:
        return "{\"ok\":false,\"error\":\"unknown command: \(cmd)\"}\n"
    }
}

// MARK: - Unix Socket Server

private func runSocketServer(path: String) {
    unlink(path)

    let serverFd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard serverFd >= 0 else {
        log("Failed to create socket")
        exit(1)
    }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)

    let pathBytes = path.utf8CString
    withUnsafeMutablePointer(to: &addr.sun_path) { sunPathPtr in
        let raw = UnsafeMutableRawPointer(sunPathPtr)
        pathBytes.withUnsafeBufferPointer { buf in
            raw.copyMemory(from: buf.baseAddress!, byteCount: min(buf.count, 104))
        }
    }

    let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
    let bindResult = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
            bind(serverFd, sockPtr, addrLen)
        }
    }

    guard bindResult == 0 else {
        log("Failed to bind socket: \(String(cString: strerror(errno)))")
        exit(1)
    }

    chmod(path, 0o777)

    guard listen(serverFd, 5) == 0 else {
        log("Failed to listen")
        exit(1)
    }

    log("Socket server listening on \(path)")

    while true {
        let clientFd = accept(serverFd, nil, nil)
        guard clientFd >= 0 else { continue }
        handleClient(clientFd)
        Darwin.close(clientFd)
    }
}

private func handleClient(_ fd: Int32) {
    var tv = timeval(tv_sec: 30, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    var buffer = [UInt8](repeating: 0, count: 4096)
    var lineBuffer = ""

    while true {
        let bytesRead = recv(fd, &buffer, buffer.count, 0)
        if bytesRead <= 0 { break }

        lineBuffer += String(bytes: buffer[0..<bytesRead], encoding: .utf8) ?? ""

        while let newlineIdx = lineBuffer.firstIndex(of: "\n") {
            let line = String(lineBuffer[lineBuffer.startIndex..<newlineIdx])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            lineBuffer = String(lineBuffer[lineBuffer.index(after: newlineIdx)...])

            guard !line.isEmpty else { continue }

            let response = handleCommand(line)

            if let responseData = response.data(using: .utf8) {
                _ = responseData.withUnsafeBytes { buf in
                    send(fd, buf.baseAddress!, buf.count, 0)
                }
            }

            if line.contains("\"quit\"") {
                Darwin.close(fd)
                exit(0)
            }
        }
    }
}

// MARK: - Main

var socketPath: String?
let args = CommandLine.arguments
for i in 0..<args.count {
    if args[i] == "--socket" && i + 1 < args.count {
        socketPath = args[i + 1]
    }
}

guard let path = socketPath else {
    fputs("Usage: bstats-fan-helper --socket /path/to/socket\n", stderr)
    exit(1)
}

log("Starting bstats-fan-helper (pid=\(getpid()), uid=\(getuid()), euid=\(geteuid()))")

guard openSMC() else {
    log("Failed to open SMC connection")
    exit(1)
}

log("SMC connection opened (handle=\(smcConnection))")

signal(SIGTERM) { _ in
    lockAppleSilicon()
    closeSMC()
    exit(0)
}
signal(SIGINT) { _ in
    lockAppleSilicon()
    closeSMC()
    exit(0)
}

runSocketServer(path: path)
