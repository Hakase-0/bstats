import Foundation
import SystemConfiguration

struct NetworkInfo {
    var downloadBytesPerSec: Double
    var uploadBytesPerSec: Double
    var interfaceName: String
    var ipAddresses: [IPAddressInfo]
    var topProcesses: [NetworkProcessInfo]
}

class NetworkMonitor {
    private var previousCounters: [String: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
    private var lastRates: (down: Double, up: Double) = (0, 0)
    private var lastInterface = ""
    private var previousTimestamp: Date?
    private var previousProcessBytes: [String: (bytesIn: Double, bytesOut: Double)] = [:]
    private var previousProcessTimestamp: Date?
    private var cachedTopProcesses: [NetworkProcessInfo] = []
    private var cachedIPs: [IPAddressInfo] = []
    private var lastIPRead: Date?

    /// - Parameter includeProcesses: spawn `nettop` for per-app rates (expensive —
    ///   only when the Network tab is on screen). Otherwise returns the last cached list.
    func read(includeProcesses: Bool = false) -> NetworkInfo {
        let now = Date()
        let elapsed = previousTimestamp.map { now.timeIntervalSince($0) } ?? 0

        var downRate: Double = 0
        var upRate: Double = 0

        if previousTimestamp != nil, elapsed < SystemMonitor.minRateWindow {
            // Too soon after the last read for a meaningful rate: reuse it and keep
            // the baseline (see SystemMonitor.minRateWindow)
            downRate = lastRates.down
            upRate = lastRates.up
        } else {
            let (counters, iface) = readNetworkBytes()
            lastInterface = iface
            if elapsed > 0 {
                // Delta per interface. Interfaces come and go (VPN tunnels, Wi‑Fi
                // changes) and a recreated one restarts its counters; summing first
                // and subtracting totals turned that into a ~1.8e19 B/s spike.
                var down: UInt64 = 0
                var up: UInt64 = 0
                for (name, cur) in counters {
                    guard let prev = previousCounters[name] else { continue }  // new interface: baseline only
                    // A counter that went backwards was reset: skip it for this interval
                    if cur.bytesIn >= prev.bytesIn { down += cur.bytesIn - prev.bytesIn }
                    if cur.bytesOut >= prev.bytesOut { up += cur.bytesOut - prev.bytesOut }
                }
                downRate = Double(down) / elapsed
                upRate = Double(up) / elapsed
            }
            previousCounters = counters
            previousTimestamp = now
            lastRates = (downRate, upRate)
        }
        let iface = lastInterface

        if includeProcesses {
            var procElapsed = previousProcessTimestamp.map { now.timeIntervalSince($0) } ?? 0
            if procElapsed > 20 {
                // Stale baseline (tab was hidden) — re-baseline instead of averaging over minutes
                procElapsed = 0
                previousProcessBytes = [:]
            }
            let procs = readTopProcesses(elapsed: procElapsed)
            if procElapsed > 0 || cachedTopProcesses.isEmpty { cachedTopProcesses = procs }
            previousProcessTimestamp = now
        }
        let topProcs = cachedTopProcesses

        // IP addresses rarely change — refresh at most every 30s
        if lastIPRead.map({ now.timeIntervalSince($0) > 30 }) ?? true {
            cachedIPs = readIPAddresses()
            lastIPRead = now
        }
        let ips = cachedIPs

        return NetworkInfo(
            downloadBytesPerSec: max(downRate, 0),
            uploadBytesPerSec: max(upRate, 0),
            interfaceName: iface,
            ipAddresses: ips,
            topProcesses: topProcs
        )
    }

    /// Read top processes by network usage using nettop.
    /// nettop reports cumulative bytes, so we compute deltas between polls.
    private func readTopProcesses(elapsed: TimeInterval, count: Int = 5) -> [NetworkProcessInfo] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        // -P: processes only, -L 1: single snapshot, -J: select columns, -n: no DNS, -x: comma-separated
        proc.arguments = ["-P", "-L", "1", "-J", "bytes_in,bytes_out", "-n", "-x"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return []
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        guard let output = String(data: data, encoding: .utf8) else { return [] }

        // Parse current cumulative bytes per process name
        // Format: "process.pid,bytes_in,bytes_out," (first line is header)
        var currentBytes: [String: (bytesIn: Double, bytesOut: Double)] = [:]

        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix(",") { continue }

            let fields = trimmed.components(separatedBy: ",")
            guard fields.count >= 3 else { continue }

            let processField = fields[0]
            // Strip ".pid" suffix to get process name
            let processName: String
            if let dotRange = processField.range(of: ".", options: .backwards) {
                let suffix = processField[dotRange.upperBound...]
                if suffix.allSatisfy(\.isNumber) {
                    processName = String(processField[..<dotRange.lowerBound])
                } else {
                    processName = processField
                }
            } else {
                processName = processField
            }

            let bytesIn = Double(fields[1]) ?? 0
            let bytesOut = Double(fields[2]) ?? 0

            // Aggregate by process name (multiple PIDs)
            let existing = currentBytes[processName, default: (bytesIn: 0, bytesOut: 0)]
            currentBytes[processName] = (bytesIn: existing.bytesIn + bytesIn, bytesOut: existing.bytesOut + bytesOut)
        }

        // Compute rates from deltas
        var results: [NetworkProcessInfo] = []
        if elapsed > 0 && !previousProcessBytes.isEmpty {
            for (name, current) in currentBytes {
                let prev = previousProcessBytes[name, default: (bytesIn: 0, bytesOut: 0)]
                let downDelta = max(current.bytesIn - prev.bytesIn, 0)
                let upDelta = max(current.bytesOut - prev.bytesOut, 0)
                if downDelta > 0 || upDelta > 0 {
                    results.append(NetworkProcessInfo(
                        name: name,
                        downloadRate: downDelta / elapsed,
                        uploadRate: upDelta / elapsed
                    ))
                }
            }
        }

        previousProcessBytes = currentBytes

        let sorted = results.sorted { ($0.downloadRate + $0.uploadRate) > ($1.downloadRate + $1.uploadRate) }
        return Array(sorted.prefix(count))
    }

    // MARK: - IP Addresses

    private func readIPAddresses() -> [IPAddressInfo] {
        var addresses: [IPAddressInfo] = []

        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var ptr = firstAddr
        while true {
            let iface = String(cString: ptr.pointee.ifa_name)
            let family = ptr.pointee.ifa_addr.pointee.sa_family

            // Only physical/VPN interfaces, skip loopback
            if (iface.hasPrefix("en") || iface.hasPrefix("utun") || iface.hasPrefix("bridge")) {
                if family == UInt8(AF_INET) {
                    // IPv4
                    var addr = ptr.pointee.ifa_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    inet_ntop(AF_INET, &addr.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN))
                    let addrStr = String(cString: buf)
                    if addrStr != "0.0.0.0" {
                        addresses.append(IPAddressInfo(interface: iface, address: addrStr, isIPv6: false))
                    }
                } else if family == UInt8(AF_INET6) {
                    // IPv6
                    var addr = ptr.pointee.ifa_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                    var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    inet_ntop(AF_INET6, &addr.sin6_addr, &buf, socklen_t(INET6_ADDRSTRLEN))
                    let addrStr = String(cString: buf)
                    // Skip link-local (fe80::)
                    if !addrStr.hasPrefix("fe80::") {
                        addresses.append(IPAddressInfo(interface: iface, address: addrStr, isIPv6: true))
                    }
                }
            }

            guard let next = ptr.pointee.ifa_next else { break }
            ptr = next
        }

        return addresses
    }

    /// Exact 64-bit byte counters for one interface (sysctl IFMIB_IFDATA). The
    /// if_data that getifaddrs returns is 32-bit and, on recent macOS, rounded
    /// down to 1 KiB.
    private func interfaceCounters(_ name: String) -> (bytesIn: UInt64, bytesOut: UInt64)? {
        let index = if_nametoindex(name)
        guard index > 0 else { return nil }
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(index), IFDATA_GENERAL]
        var data = ifmibdata()
        var size = MemoryLayout<ifmibdata>.size
        guard sysctl(&mib, UInt32(mib.count), &data, &size, nil, 0) == 0 else { return nil }
        return (data.ifmd_data.ifi_ibytes, data.ifmd_data.ifi_obytes)
    }

    /// Per-interface byte counters for the interfaces we count, plus the active one.
    private func readNetworkBytes() -> (counters: [String: (bytesIn: UInt64, bytesOut: UInt64)], interface: String) {
        var counters: [String: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
        var activeInterface = "en0"

        // Use getifaddrs to read per-interface statistics
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return ([:], "")
        }
        defer { freeifaddrs(ifaddr) }

        var ptr = firstAddr
        while true {
            let name = String(cString: ptr.pointee.ifa_name)

            // Only count physical interfaces (en*, lo0 excluded). Link-layer entries
            // carry the if_data counters — one per interface.
            if name.hasPrefix("en") || name.hasPrefix("utun") || name.hasPrefix("pdp_ip"),
               let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK) {
                if let c = interfaceCounters(name) {
                    counters[name] = c
                    // Track the busiest interface as "active"
                    if c.bytesIn > 0 && name.hasPrefix("en") {
                        activeInterface = name
                    }
                }
            }

            guard let next = ptr.pointee.ifa_next else { break }
            ptr = next
        }

        return (counters, activeInterface)
    }
}
