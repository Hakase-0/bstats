import Foundation
import Darwin

struct CPUInfo {
    var totalUsage: Double
    var perCore: [Double]
}

struct DiskInfo {
    var used: UInt64
    var total: UInt64
    var readRate: Double
    var writeRate: Double
}

class SystemMonitor {
    // Store raw ticks per core: [user, system, idle, nice]
    private var previousTicks: [[UInt64]]?
    private var previousDiskReadBytes: UInt64 = 0
    private var previousDiskWriteBytes: UInt64 = 0
    private var lastDiskReadTime: Date?

    // MARK: - CPU

    func readCPU() -> CPUInfo {
        var numCPUs: natural_t = 0
        var cpuLoadInfo: processor_info_array_t?
        var cpuLoadInfoCount: mach_msg_type_number_t = 0

        let result = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuLoadInfo,
            &cpuLoadInfoCount
        )

        guard result == KERN_SUCCESS, let loadInfo = cpuLoadInfo else {
            return CPUInfo(totalUsage: 0, perCore: [])
        }

        let cpuCount = Int(numCPUs)
        let ticksPerCPU = Int(CPU_STATE_MAX)  // 4 tick values per core
        var currentTicks: [[UInt64]] = []
        var perCore: [Double] = []
        var totalUser: UInt64 = 0, totalSystem: UInt64 = 0, totalIdle: UInt64 = 0

        for i in 0..<cpuCount {
            let offset = i * ticksPerCPU
            let user   = UInt64(loadInfo[offset + Int(CPU_STATE_USER)])
            let system = UInt64(loadInfo[offset + Int(CPU_STATE_SYSTEM)])
            let idle   = UInt64(loadInfo[offset + Int(CPU_STATE_IDLE)])
            let nice   = UInt64(loadInfo[offset + Int(CPU_STATE_NICE)])

            currentTicks.append([user, system, idle, nice])

            if let prev = previousTicks, i < prev.count {
                let dUser   = (user + nice) - (prev[i][0] + prev[i][3])
                let dSystem = system - prev[i][1]
                let dIdle   = idle - prev[i][2]
                let dTotal  = dUser + dSystem + dIdle

                let usage = dTotal > 0 ? Double(dUser + dSystem) / Double(dTotal) * 100.0 : 0
                perCore.append(usage)

                totalUser += dUser
                totalSystem += dSystem
                totalIdle += dIdle
            }
        }

        // Deallocate the mach-allocated array
        let dataSize = Int(cpuLoadInfoCount) * MemoryLayout<integer_t>.size
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: loadInfo), vm_size_t(dataSize))

        let hadPrevious = previousTicks != nil
        previousTicks = currentTicks

        if !hadPrevious {
            return CPUInfo(totalUsage: 0, perCore: [])
        }

        let totalTicks = totalUser + totalSystem + totalIdle
        let totalUsage = totalTicks > 0 ? Double(totalUser + totalSystem) / Double(totalTicks) * 100.0 : 0

        return CPUInfo(totalUsage: totalUsage, perCore: perCore)
    }

    // MARK: - Memory

    /// Combined memory read — single mach call returns everything.
    /// Replaces the old readMemoryUsed() + readMemoryBreakdown() + readMemoryPressure()
    /// which made 3 separate host_statistics64 calls per poll.
    struct MemoryAll {
        var total: UInt64 = 0
        var used: UInt64 = 0
        var wired: UInt64 = 0
        var active: UInt64 = 0
        var inactive: UInt64 = 0
        var compressed: UInt64 = 0
        var free: UInt64 = 0
        var purgeable: UInt64 = 0
    }

    private lazy var cachedMemoryTotal: UInt64 = {
        var size = 0
        var sizeOfSize = MemoryLayout<Int>.size
        sysctlbyname("hw.memsize", &size, &sizeOfSize, nil, 0)
        return UInt64(size)
    }()

    func readMemoryAll() -> MemoryAll {
        var result = MemoryAll()
        result.total = cachedMemoryTotal

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)

        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }

        guard kr == KERN_SUCCESS else { return result }

        let pageSize = UInt64(vm_kernel_page_size)
        result.wired = UInt64(stats.wire_count) * pageSize
        result.active = UInt64(stats.active_count) * pageSize
        result.inactive = UInt64(stats.inactive_count) * pageSize
        result.compressed = UInt64(stats.compressor_page_count) * pageSize
        result.free = UInt64(stats.free_count) * pageSize
        result.purgeable = UInt64(stats.purgeable_count) * pageSize
        result.used = result.active + result.wired + result.compressed

        return result
    }

    // Keep old API for backward compat (delegates to readMemoryAll)
    func readMemoryTotal() -> UInt64 { cachedMemoryTotal }
    func readMemoryUsed() -> UInt64 { readMemoryAll().used }

    struct MemoryBreakdown {
        var wired: UInt64 = 0
        var active: UInt64 = 0
        var inactive: UInt64 = 0
        var compressed: UInt64 = 0
        var free: UInt64 = 0
        var purgeable: UInt64 = 0
    }

    func readMemoryBreakdown() -> MemoryBreakdown {
        let m = readMemoryAll()
        return MemoryBreakdown(wired: m.wired, active: m.active, inactive: m.inactive,
                               compressed: m.compressed, free: m.free, purgeable: m.purgeable)
    }

    func readMemoryPressure() -> Double {
        let m = readMemoryAll()
        return m.total > 0 ? Double(m.used) / Double(m.total) * 100.0 : 0
    }

    func readSwapUsed() -> UInt64 {
        var swapUsage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swapUsage, &size, nil, 0)
        return swapUsage.xsu_used
    }

    // MARK: - CPU Info (cached — these never change at runtime)

    private lazy var cachedCoreCount: Int = {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("hw.ncpu", &count, &size, nil, 0)
        return Int(count)
    }()

    private lazy var cachedPerfCoreCount: Int = {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.logicalcpu", &count, &size, nil, 0) == 0 {
            return Int(count)
        }
        return 0
    }()

    private lazy var cachedEffCoreCount: Int = {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel1.logicalcpu", &count, &size, nil, 0) == 0 {
            return Int(count)
        }
        return 0
    }()

    func readCPUCoreCount() -> Int { cachedCoreCount }
    func readCPUPerfCoreCount() -> Int { cachedPerfCoreCount }
    func readCPUEffCoreCount() -> Int { cachedEffCoreCount }

    struct CoreClusterInfo {
        var coreIndex: Int
        var clusterType: String   // "P" or "E"
        var clusterId: Int
    }

    /// Read per-core cluster mapping from IOKit device tree
    private var cachedClusterMap: [CoreClusterInfo]?

    func readCoreClusterMap() -> [CoreClusterInfo] {
        if let cached = cachedClusterMap { return cached }

        // Use ioreg to read the mapping — cache since it never changes
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
        process.arguments = ["-r", "-d", "1", "-c", "IOPlatformDevice", "-l"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return []
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return [] }

        var results: [CoreClusterInfo] = []

        // Split by cpu device entries
        let blocks = text.components(separatedBy: "+-o cpu")

        for block in blocks.dropFirst() {
            // Extract core index from "N@" at start of block
            guard let atIndex = block.firstIndex(of: "@") else { continue }
            let numStr = String(block[block.startIndex..<atIndex])
            guard let coreIndex = Int(numStr) else { continue }

            // Find cluster-type
            var clusterType = "E"
            if block.contains("\"cluster-type\" = <\"P\">") {
                clusterType = "P"
            }

            // Find logical-cluster-id
            var clusterId = 0
            if let range = block.range(of: "\"logical-cluster-id\" = ") {
                let after = block[range.upperBound...]
                let digits = after.prefix(while: { $0.isNumber })
                clusterId = Int(digits) ?? 0
            }

            results.append(CoreClusterInfo(coreIndex: coreIndex, clusterType: clusterType, clusterId: clusterId))
        }

        results.sort { $0.coreIndex < $1.coreIndex }
        cachedClusterMap = results
        return results
    }

    // MARK: - Per-Core CPU Frequency (via IOReport helper)

    private var cpuFreqHelperPath: String?
    private var cachedCoreFreqGHz: [Double] = []
    private var isFreqPolling = false
    private let freqQueue = DispatchQueue(label: "com.bstats.cpufreq", qos: .utility)
    private var freqRanges: [(min: Double, max: Double)] = []  // per-core (minGHz, maxGHz)

    /// Helper outputs per-core lines: "avgP maxP" (weighted average P-state and max P-state)
    private static let cpuFreqHelperScript = """
    import Foundation
    let lib = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY)!
    func f<T>(_ n: String) -> T { unsafeBitCast(dlsym(lib, n)!, to: T.self) }
    let copyChannels: (@convention(c) (CFString, CFString?) -> Unmanaged<CFDictionary>?) = f("IOReportCopyChannelsInGroup")
    let createSub: (@convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?, UInt64, UnsafeMutablePointer<CFDictionary?>?) -> Unmanaged<CFDictionary>?) = f("IOReportCreateSubscription")
    let createSamples: (@convention(c) (CFDictionary, CFMutableDictionary, UnsafeMutablePointer<CFDictionary?>?) -> Unmanaged<CFDictionary>?) = f("IOReportCreateSamples")
    let createDelta: (@convention(c) (CFDictionary, CFDictionary, UnsafeMutablePointer<CFDictionary?>?) -> Unmanaged<CFDictionary>?) = f("IOReportCreateSamplesDelta")
    let stateGetCount: (@convention(c) (NSDictionary) -> Int32) = f("IOReportStateGetCount")
    let stateGetName: (@convention(c) (NSDictionary, Int32) -> CFString?) = f("IOReportStateGetNameForIndex")
    let stateGetResidency: (@convention(c) (NSDictionary, Int32) -> Int64) = f("IOReportStateGetResidency")
    guard let ch = copyChannels("CPU Stats" as CFString, nil)?.takeUnretainedValue() else { exit(0) }
    guard let m = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, ch) else { exit(0) }
    var so: Unmanaged<CFMutableDictionary>?
    guard let sub = createSub(nil, m, &so, 0, nil)?.takeUnretainedValue(), let sb = so?.takeUnretainedValue() else { exit(0) }
    guard let s1 = createSamples(sub, sb, nil)?.takeUnretainedValue() else { exit(0) }
    Thread.sleep(forTimeInterval: 0.3)
    guard let s2 = createSamples(sub, sb, nil)?.takeUnretainedValue() else { exit(0) }
    guard let d = createDelta(s1, s2, nil)?.takeUnretainedValue() else { exit(0) }
    guard let chs = (d as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { exit(0) }
    for c in chs {
        guard (c["IOReportSubGroupName"] as? String) == "CPU Core Performance States" else { continue }
        let sc = stateGetCount(c)
        var maxP = 0
        var weightedP: Double = 0
        var activeRes: Int64 = 0
        for i in 0..<sc {
            let n = (stateGetName(c, i) as String?) ?? ""
            let r = stateGetResidency(c, i)
            guard r > 0 else { continue }
            if let pRange = n.range(of: "P", options: .backwards), let pLevel = Int(n[pRange.upperBound...]) {
                if pLevel > maxP { maxP = pLevel }
                weightedP += Double(pLevel) * Double(r)
                activeRes += r
            }
        }
        let avgP = activeRes > 0 ? weightedP / Double(activeRes) : 0
        print("\\(String(format: "%.2f", avgP)) \\(maxP)")
    }
    """

    private var freqHelperCompileAttempted = false

    func compileCPUFreqHelper() {
        let srcPath = "/tmp/bstats_cpufreq_helper.swift"
        let binPath = "/tmp/bstats_cpufreq_helper"

        // Skip recompilation if binary already exists
        if FileManager.default.isExecutableFile(atPath: binPath) {
            cpuFreqHelperPath = binPath
            buildFreqRanges()
            return
        }

        try? Self.cpuFreqHelperScript.write(toFile: srcPath, atomically: true, encoding: .utf8)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        proc.arguments = ["-O", "-o", binPath, srcPath]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 { cpuFreqHelperPath = binPath }
        } catch {}

        // Build per-core frequency ranges from chip model + cluster info
        buildFreqRanges()
    }

    /// Determine min/max GHz per core based on chip model and cluster config
    private func buildFreqRanges() {
        let chipName = readChipName()
        let coreCount = readCPUCoreCount()
        let perfCount = readCPUPerfCoreCount()
        let effCount = readCPUEffCoreCount()

        // Determine max frequencies from chip model
        let (pMaxGHz, eMaxGHz) = chipMaxFrequencies(chipName)
        let minGHz = 0.6  // Apple Silicon min is ~600 MHz across all chips

        var ranges: [(min: Double, max: Double)] = []
        for i in 0..<coreCount {
            // Performance cores come first on Apple Silicon
            if i < perfCount {
                // These might be "Super" or "Performance" cores depending on chip
                ranges.append((min: minGHz, max: pMaxGHz))
            } else if i < perfCount + effCount {
                ranges.append((min: minGHz, max: eMaxGHz))
            } else {
                // Extra cores (Ultra chips have more clusters)
                ranges.append((min: minGHz, max: pMaxGHz))
            }
        }
        freqRanges = ranges
    }

    private func readChipName() -> String {
        var size: size_t = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        if size > 0 {
            var brand = [CChar](repeating: 0, count: size)
            sysctlbyname("machdep.cpu.brand_string", &brand, &size, nil, 0)
            return String(cString: brand)
        }
        return ""
    }

    /// Returns (performance_core_max_GHz, efficiency_core_max_GHz) for known chips
    private func chipMaxFrequencies(_ name: String) -> (Double, Double) {
        let n = name.lowercased()
        if n.contains("m5") { return (4.5, 3.9) }
        if n.contains("m4") { return (4.4, 2.8) }
        if n.contains("m3") { return (4.0, 2.7) }
        if n.contains("m2") { return (3.5, 2.4) }
        if n.contains("m1") { return (3.2, 2.1) }
        return (4.0, 2.7)  // reasonable default
    }

    /// Kick off an async frequency sample. Results cached for next read.
    func startFrequencySample() {
        guard !isFreqPolling else { return }
        isFreqPolling = true

        freqQueue.async { [weak self] in
            defer { DispatchQueue.main.async { self?.isFreqPolling = false } }
            guard let self else { return }
            // Compile lazily on first use, off the main thread
            if self.cpuFreqHelperPath == nil && !self.freqHelperCompileAttempted {
                self.freqHelperCompileAttempted = true
                self.compileCPUFreqHelper()
            }
            guard let helper = self.cpuFreqHelperPath else { return }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: helper)
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice

            do { try proc.run() } catch { return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()

            guard let output = String(data: data, encoding: .utf8) else { return }

            // Parse "avgP maxP" per line and convert to GHz
            let ranges = self.freqRanges
            var results: [Double] = []
            for (i, line) in output.split(separator: "\n").enumerated() {
                let parts = line.split(separator: " ")
                guard parts.count == 2,
                      let avgP = Double(parts[0]),
                      let maxP = Double(parts[1]),
                      maxP > 0 else {
                    results.append(0)
                    continue
                }
                let ratio = avgP / maxP
                if i < ranges.count {
                    let ghz = ranges[i].min + (ranges[i].max - ranges[i].min) * ratio
                    results.append(ghz)
                } else {
                    // Fallback: assume 0.6–4.0 GHz range
                    results.append(0.6 + 3.4 * ratio)
                }
            }

            DispatchQueue.main.async {
                self.cachedCoreFreqGHz = results
            }
        }
    }

    func readPerCoreFrequencies() -> [Double] {
        return cachedCoreFreqGHz
    }

    // MARK: - Top Processes (CPU + Memory in a single pass)

    /// Previous per-process CPU ticks for delta calculation
    private var previousProcessCPU: [pid_t: UInt64] = [:]
    private var previousProcessCPUTimestamp: Date?
    /// Reused PID buffer — avoids reallocating ~700 entries every poll
    private var pidBuffer: [pid_t] = []
    /// pid → name cache (names are only resolved for the handful of rows we show)
    private var nameCache: [pid_t: String] = [:]
    private lazy var ticksToNanos: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom)
    }()

    /// One enumeration of all PIDs with one proc_pidinfo call each, producing both
    /// the top-CPU and top-memory lists. Previously this was two full passes, each
    /// calling proc_name (and allocating a 1 KB buffer) for every process.
    func readTopProcesses(limit: Int = ProcessList.max) -> (cpu: [ProcessCPUInfo], memory: [ProcessMemoryInfo]) {
        let needed = Int(proc_listallpids(nil, 0))
        guard needed > 0 else { return ([], []) }
        let capacity = needed + 32
        if pidBuffer.count < capacity { pidBuffer = [pid_t](repeating: 0, count: capacity) }
        let pidCount = Int(pidBuffer.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        })
        guard pidCount > 0 else { return ([], []) }

        let now = Date()
        let elapsed = previousProcessCPUTimestamp.map { now.timeIntervalSince($0) } ?? 0

        var cpuRows: [(pid: pid_t, usage: Double, threads: Int32)] = []
        var memRows: [(pid: pid_t, resident: UInt64)] = []
        cpuRows.reserveCapacity(64)
        memRows.reserveCapacity(pidCount)
        var currentCPU: [pid_t: UInt64] = [:]
        currentCPU.reserveCapacity(pidCount)

        var taskInfo = proc_taskinfo()
        let infoSize = Int32(MemoryLayout<proc_taskinfo>.size)

        for i in 0..<min(pidCount, pidBuffer.count) {
            let pid = pidBuffer[i]
            guard pid > 0,
                  proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, infoSize) == infoSize else { continue }

            if taskInfo.pti_resident_size > 0 {
                memRows.append((pid, taskInfo.pti_resident_size))
            }

            let totalTicks = taskInfo.pti_total_user &+ taskInfo.pti_total_system
            guard totalTicks > 0 else { continue }
            currentCPU[pid] = totalTicks
            // PID reused by a new process (CPU time went backwards) — forget stale name
            if let prev = previousProcessCPU[pid], totalTicks < prev { nameCache[pid] = nil }

            guard elapsed > 0, let prev = previousProcessCPU[pid], totalTicks > prev else { continue }
            let cpuSeconds = Double(totalTicks - prev) * ticksToNanos / 1_000_000_000.0
            cpuRows.append((pid, cpuSeconds / elapsed * 100.0, taskInfo.pti_threadnum))
        }

        previousProcessCPU = currentCPU
        previousProcessCPUTimestamp = now

        // Partial work: only the top `limit` need names
        cpuRows.sort { $0.usage > $1.usage }
        memRows.sort { $0.resident > $1.resident }

        var cpu: [ProcessCPUInfo] = []
        for row in cpuRows where cpu.count < limit {
            guard let name = processName(row.pid) else { continue }
            cpu.append(ProcessCPUInfo(pid: row.pid, name: name, cpuUsage: row.usage, threadCount: Int(row.threads)))
        }
        var mem: [ProcessMemoryInfo] = []
        for row in memRows where mem.count < limit {
            guard let name = processName(row.pid) else { continue }
            mem.append(ProcessMemoryInfo(pid: row.pid, name: name, memory: row.resident))
        }

        // Drop cache entries for exited processes
        if nameCache.count > 256 {
            nameCache = nameCache.filter { currentCPU[$0.key] != nil }
        }
        return (cpu, mem)
    }

    private func processName(_ pid: pid_t) -> String? {
        if let cached = nameCache[pid] { return cached }
        var buf = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        let name = String(cString: buf)
        guard !name.isEmpty else { return nil }
        nameCache[pid] = name
        return name
    }

    // MARK: - Disk

    func readDisk() -> DiskInfo {
        var stat = statfs()
        guard statfs("/", &stat) == 0 else {
            return DiskInfo(used: 0, total: 0, readRate: 0, writeRate: 0)
        }

        let blockSize = UInt64(stat.f_bsize)
        let total = UInt64(stat.f_blocks) * blockSize
        let free = UInt64(stat.f_bavail) * blockSize
        let used = total - free

        // I/O rates would require IOKit sampling — placeholder for now
        return DiskInfo(used: used, total: total, readRate: 0, writeRate: 0)
    }
}
