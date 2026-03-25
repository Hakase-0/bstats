import Foundation
import CoreMediaIO
import CoreAudio
import Darwin
import SQLite3
import AppKit

// MARK: - Data Models

struct PrivacySnapshot {
    var cameraActive: Bool = false
    var microphoneActive: Bool = false
    var cameraProcesses: [PrivacyProcessInfo] = []
    var micProcesses: [PrivacyProcessInfo] = []
    var networkConnections: [AppNetworkInfo] = []
    var tccPermissions: [TCCPermissionEntry] = []
    var hasFDA: Bool = false  // Full Disk Access
}

struct PrivacyProcessInfo: Identifiable, Hashable {
    var id: String { "\(pid)-\(name)" }
    var pid: Int32
    var name: String
    var bundleID: String?
}

struct AppNetworkInfo: Identifiable {
    var id: String { "\(pid)-\(name)" }
    var pid: Int32
    var name: String
    var bundleID: String?
    var connections: [NetworkConnection]
    var totalConnections: Int { connections.count }
}

struct NetworkConnection: Identifiable {
    var id = UUID()
    var localAddress: String
    var localPort: UInt16
    var remoteAddress: String
    var remotePort: UInt16
    var proto: String  // "TCP" or "UDP"
    var state: String  // "ESTABLISHED", "LISTEN", etc.
}

struct TCCPermissionEntry: Identifiable {
    var id: String { "\(service)-\(bundleID)" }
    var service: String      // Human-readable name
    var serviceKey: String   // TCC key
    var bundleID: String
    var appName: String
    var allowed: Bool
    var lastModified: Date?
}

// MARK: - Privacy Monitor

class PrivacyMonitor {

    // MARK: - Camera Detection (CoreMediaIO)

    func isCameraActive() -> Bool {
        var propertyAddress = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )

        var dataSize: UInt32 = 0
        var result = CMIOObjectGetPropertyDataSize(
            CMIOObjectID(kCMIOObjectSystemObject),
            &propertyAddress, 0, nil, &dataSize
        )
        guard result == kCMIOHardwareNoError, dataSize > 0 else { return false }

        let deviceCount = Int(dataSize) / MemoryLayout<CMIODeviceID>.size
        var devices = [CMIODeviceID](repeating: 0, count: deviceCount)
        result = CMIOObjectGetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject),
            &propertyAddress, 0, nil, dataSize, &dataSize, &devices
        )
        guard result == kCMIOHardwareNoError else { return false }

        for device in devices {
            var isRunning: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            var runningAddress = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )

            let r = CMIOObjectGetPropertyData(device, &runningAddress, 0, nil, runningSize, &runningSize, &isRunning)
            if r == kCMIOHardwareNoError && isRunning != 0 {
                return true
            }
        }
        return false
    }

    // MARK: - Microphone Detection (CoreAudio)

    func isMicrophoneActive() -> Bool {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress, 0, nil, &dataSize
        ) == kAudioHardwareNoError, dataSize > 0 else { return false }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: deviceCount)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress, 0, nil, &dataSize, &devices
        ) == kAudioHardwareNoError else { return false }

        for device in devices {
            // Check if device has input streams (is a mic)
            var streamAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streamAddress, 0, nil, &streamSize) == kAudioHardwareNoError,
                  streamSize > 0 else { continue }

            // Check if it's running somewhere
            var isRunning: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            var runningAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )

            if AudioObjectGetPropertyData(device, &runningAddress, 0, nil, &runningSize, &isRunning) == kAudioHardwareNoError,
               isRunning != 0 {
                return true
            }
        }
        return false
    }

    // MARK: - Network Connections (proc_pidinfo)

    func getNetworkConnections() -> [AppNetworkInfo] {
        var result: [Int32: AppNetworkInfo] = [:]

        // Get all PIDs
        let bufferSize = proc_listallpids(nil, 0)
        guard bufferSize > 0 else { return [] }

        var pids = [Int32](repeating: 0, count: Int(bufferSize))
        let actualSize = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard actualSize > 0 else { return [] }

        let pidCount = Int(actualSize)

        for i in 0..<pidCount {
            let pid = pids[i]
            guard pid > 0 else { continue }

            // Get process name
            var nameBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
            let name = String(cString: nameBuffer)
            guard !name.isEmpty else { continue }

            // Skip system processes and ourselves
            let lowName = name.lowercased()
            if lowName == "kernel_task" || lowName == "launchd" || lowName == "bstats" { continue }

            // Get file descriptors
            let fdBufferSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard fdBufferSize > 0 else { continue }

            let fdCount = fdBufferSize / Int32(MemoryLayout<proc_fdinfo>.size)
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(fdCount))
            let actualFdSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, fdBufferSize)
            guard actualFdSize > 0 else { continue }

            let actualFdCount = Int(actualFdSize) / MemoryLayout<proc_fdinfo>.size

            var connections: [NetworkConnection] = []

            for j in 0..<actualFdCount {
                let fd = fds[j]
                guard fd.proc_fdtype == PROX_FDTYPE_SOCKET else { continue }

                var socketInfo = socket_fdinfo()
                let infoSize = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO,
                                               &socketInfo, Int32(MemoryLayout<socket_fdinfo>.size))
                guard infoSize == MemoryLayout<socket_fdinfo>.size else { continue }

                let soi = socketInfo.psi.soi_proto

                // Only TCP and UDP
                let family = Int32(socketInfo.psi.soi_family)
                guard family == AF_INET || family == AF_INET6 else { continue }

                let sockType = Int32(socketInfo.psi.soi_type)
                let proto: String
                let state: String

                if sockType == SOCK_STREAM {
                    proto = "TCP"
                    let tcpState = soi.pri_tcp.tcpsi_state
                    state = tcpStateName(Int32(tcpState))
                } else if sockType == SOCK_DGRAM {
                    proto = "UDP"
                    state = "ACTIVE"
                } else {
                    continue
                }

                // Extract addresses
                let tcpInfo = socketInfo.psi.soi_proto.pri_tcp
                let addrs = extractIPv4Address(from: tcpInfo)
                let localAddr = addrs.local
                let localPort = extractPort(tcpInfo.tcpsi_ini.insi_lport)
                let remoteAddr = addrs.remote
                let remotePort = extractPort(tcpInfo.tcpsi_ini.insi_fport)

                // Skip loopback and empty connections
                if remoteAddr == "0.0.0.0" || remoteAddr == "::" || remoteAddr.isEmpty { continue }
                if localPort == 0 && remotePort == 0 { continue }

                connections.append(NetworkConnection(
                    localAddress: localAddr,
                    localPort: localPort,
                    remoteAddress: remoteAddr,
                    remotePort: remotePort,
                    proto: proto,
                    state: state
                ))
            }

            if !connections.isEmpty {
                if result[pid] == nil {
                    result[pid] = AppNetworkInfo(pid: pid, name: name, bundleID: nil, connections: connections)
                } else {
                    result[pid]?.connections.append(contentsOf: connections)
                }
            }
        }

        return Array(result.values).sorted { $0.connections.count > $1.connections.count }
    }

    // MARK: - TCC Permissions

    func readTCCPermissions() -> (entries: [TCCPermissionEntry], hasFDA: Bool) {
        let dbPath = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"

        // Test if we can read TCC.db (requires Full Disk Access)
        guard FileManager.default.isReadableFile(atPath: dbPath) else {
            return ([], false)
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let database = db else {
            return ([], false)
        }
        defer { sqlite3_close(database) }

        var entries: [TCCPermissionEntry] = []
        let query = "SELECT service, client, auth_value, last_modified FROM access WHERE client_type = 0"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, query, -1, &stmt, nil) == SQLITE_OK else {
            return ([], true)  // FDA granted but query failed
        }
        defer { sqlite3_finalize(stmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            let serviceKey = String(cString: sqlite3_column_text(stmt, 0))
            let bundleID = String(cString: sqlite3_column_text(stmt, 1))
            let authValue = sqlite3_column_int(stmt, 2)
            let lastMod = sqlite3_column_double(stmt, 3)

            let serviceName = tccServiceDisplayName(serviceKey)
            let appName = bundleIDToAppName(bundleID)
            let date = lastMod > 0 ? Date(timeIntervalSince1970: lastMod) : nil

            entries.append(TCCPermissionEntry(
                service: serviceName,
                serviceKey: serviceKey,
                bundleID: bundleID,
                appName: appName,
                allowed: authValue == 2,
                lastModified: date
            ))
        }

        return (entries, true)
    }

    // MARK: - Full Snapshot

    func read() -> PrivacySnapshot {
        let camera = isCameraActive()
        let mic = isMicrophoneActive()
        let network = getNetworkConnections()
        let (tcc, hasFDA) = readTCCPermissions()

        return PrivacySnapshot(
            cameraActive: camera,
            microphoneActive: mic,
            cameraProcesses: [],  // TODO: lsof-based detection
            micProcesses: [],
            networkConnections: network,
            tccPermissions: tcc,
            hasFDA: hasFDA
        )
    }

    // MARK: - Helpers

    private func tcpStateName(_ state: Int32) -> String {
        switch state {
        case 0: return "CLOSED"
        case 1: return "LISTEN"
        case 2: return "SYN_SENT"
        case 3: return "SYN_RCVD"
        case 4: return "ESTABLISHED"
        case 5: return "CLOSE_WAIT"
        case 6: return "FIN_WAIT_1"
        case 7: return "CLOSING"
        case 8: return "LAST_ACK"
        case 9: return "FIN_WAIT_2"
        case 10: return "TIME_WAIT"
        default: return "UNKNOWN"
        }
    }

    private func extractIPv4Address(from tcpInfo: tcp_sockinfo) -> (local: String, remote: String) {
        var localAddr = tcpInfo.tcpsi_ini.insi_laddr.ina_46.i46a_addr4
        var remoteAddr = tcpInfo.tcpsi_ini.insi_faddr.ina_46.i46a_addr4
        var localBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var remoteBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &localAddr, &localBuf, socklen_t(localBuf.count))
        inet_ntop(AF_INET, &remoteAddr, &remoteBuf, socklen_t(remoteBuf.count))
        return (String(cString: localBuf), String(cString: remoteBuf))
    }

    private func extractPort(_ port: Int32) -> UInt16 {
        return UInt16(bigEndian: UInt16(truncatingIfNeeded: port))
    }

    private func tccServiceDisplayName(_ key: String) -> String {
        let map: [String: String] = [
            "kTCCServiceCamera": "Camera",
            "kTCCServiceMicrophone": "Microphone",
            "kTCCServiceAddressBook": "Contacts",
            "kTCCServiceCalendar": "Calendar",
            "kTCCServicePhotos": "Photos",
            "kTCCServiceScreenCapture": "Screen Recording",
            "kTCCServiceAccessibility": "Accessibility",
            "kTCCServiceSystemPolicyAllFiles": "Full Disk Access",
            "kTCCServiceSystemPolicyDesktopFolder": "Desktop Folder",
            "kTCCServiceSystemPolicyDocumentsFolder": "Documents Folder",
            "kTCCServiceSystemPolicyDownloadsFolder": "Downloads Folder",
            "kTCCServiceSystemPolicyNetworkVolumes": "Network Volumes",
            "kTCCServiceSystemPolicyRemovableVolumes": "Removable Volumes",
            "kTCCServiceSystemPolicySysAdminFiles": "Admin Files",
            "kTCCServiceBluetoothAlways": "Bluetooth",
            "kTCCServiceLocation": "Location",
            "kTCCServiceMediaLibrary": "Media & Apple Music",
            "kTCCServiceSpeechRecognition": "Speech Recognition",
            "kTCCServiceAppleEvents": "Automation",
            "kTCCServiceListenEvent": "Input Monitoring",
            "kTCCServicePostEvent": "Accessibility (Post Events)",
        ]
        return map[key] ?? key.replacingOccurrences(of: "kTCCService", with: "")
    }

    private func bundleIDToAppName(_ bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID.components(separatedBy: ".").last ?? bundleID
    }

    // MARK: - App Icon Resolution

    /// Cache of resolved app icons by process name (nil = tried and failed)
    private static var iconCache: [String: NSImage?] = [:]

    /// Get the app icon for a process by PID and name.
    static func appIcon(forPid pid: Int32, name: String) -> NSImage? {
        if let cached = iconCache[name] { return cached }

        let result = resolveIcon(pid: pid, name: name)
        iconCache[name] = result
        return result
    }

    private static func resolveIcon(pid: Int32, name: String) -> NSImage? {
        // 1. Running application (most reliable for GUI apps)
        if let app = NSRunningApplication(processIdentifier: pid) {
            if let icon = app.icon { return icon }
            if let bundleURL = app.bundleURL {
                return NSWorkspace.shared.icon(forFile: bundleURL.path)
            }
        }

        // 2. Walk the executable path up to find the .app bundle
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        if pathLen > 0 {
            let execPath = String(cString: pathBuffer)
            var url = URL(fileURLWithPath: execPath)
            for _ in 0..<6 {
                url = url.deletingLastPathComponent()
                if url.pathExtension == "app" {
                    return NSWorkspace.shared.icon(forFile: url.path)
                }
            }
        }

        // 3. Search common app directories by name (exact and case-insensitive)
        let searchDirs = [
            "/Applications",
            "/System/Applications",
            "/Applications/Utilities",
            "/System/Applications/Utilities",
            "/System/Library/CoreServices",
        ]
        for dir in searchDirs {
            let path = "\(dir)/\(name).app"
            if FileManager.default.fileExists(atPath: path) {
                return NSWorkspace.shared.icon(forFile: path)
            }
        }

        // 4. Search all running apps by localized name
        for app in NSWorkspace.shared.runningApplications {
            if app.localizedName == name || app.localizedName?.lowercased() == name.lowercased() {
                if let icon = app.icon { return icon }
                if let url = app.bundleURL {
                    return NSWorkspace.shared.icon(forFile: url.path)
                }
            }
        }

        // 5. Try finding by bundle ID pattern (e.g., "Safari" → "com.apple.Safari")
        let commonBundleIDs = [
            "safari": "com.apple.Safari",
            "mail": "com.apple.mail",
            "finder": "com.apple.finder",
            "messages": "com.apple.MobileSMS",
            "facetime": "com.apple.FaceTime",
            "maps": "com.apple.Maps",
            "notes": "com.apple.Notes",
            "photos": "com.apple.Photos",
            "music": "com.apple.Music",
            "terminal": "com.apple.Terminal",
            "xcode": "com.apple.dt.Xcode",
            "chrome": "com.google.Chrome",
            "firefox": "org.mozilla.firefox",
            "slack": "com.tinyspeck.slackmacgap",
            "discord": "com.hnc.Discord",
            "zoom.us": "us.zoom.xos",
            "spotify": "com.spotify.client",
            "code": "com.microsoft.VSCode",
            "claude": "com.anthropic.claudefordesktop",
        ]
        if let bundleID = commonBundleIDs[name.lowercased()],
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }

        // 6. Generic executable icon as last resort (better than nothing)
        return NSWorkspace.shared.icon(forFileType: "com.apple.application")
    }
}
