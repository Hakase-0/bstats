import Foundation
import Metal
import IOKit
import CoreGraphics

// MARK: - IOReport private API (same data source as Activity Monitor)

private let libIOReport = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY)

// Top-level functions
// "Copy"/"Create" functions return +1 refs — use Unmanaged to prevent premature release
private typealias CopyChannelsInGroupFn = @convention(c) (CFString, CFString?) -> Unmanaged<CFDictionary>?
private typealias CreateSubscriptionFn = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?, UInt64, UnsafeMutablePointer<CFDictionary?>?) -> Unmanaged<CFDictionary>?
private typealias CreateSamplesFn = @convention(c) (CFDictionary, CFMutableDictionary, UnsafeMutablePointer<CFDictionary?>?) -> Unmanaged<CFDictionary>?
private typealias CreateSamplesDeltaFn = @convention(c) (CFDictionary, CFDictionary, UnsafeMutablePointer<CFDictionary?>?) -> Unmanaged<CFDictionary>?

// Per-channel functions (take individual channel NSDictionary from IOReportChannels array)
private typealias StateGetCountFn = @convention(c) (NSDictionary) -> Int32
private typealias StateGetNameFn = @convention(c) (NSDictionary, Int32) -> CFString?
private typealias StateGetResidencyFn = @convention(c) (NSDictionary, Int32) -> Int64

private func loadFn<T>(_ name: String) -> T? {
    guard let lib = libIOReport, let sym = dlsym(lib, name) else { return nil }
    return unsafeBitCast(sym, to: T.self)
}

private let _copyChannelsInGroup: CopyChannelsInGroupFn? = loadFn("IOReportCopyChannelsInGroup")
private let _createSubscription: CreateSubscriptionFn? = loadFn("IOReportCreateSubscription")
private let _createSamples: CreateSamplesFn? = loadFn("IOReportCreateSamples")
private let _createSamplesDelta: CreateSamplesDeltaFn? = loadFn("IOReportCreateSamplesDelta")
private let _stateGetCount: StateGetCountFn? = loadFn("IOReportStateGetCount")
private let _stateGetName: StateGetNameFn? = loadFn("IOReportStateGetNameForIndex")
private let _stateGetResidency: StateGetResidencyFn? = loadFn("IOReportStateGetResidency")

struct GPUInfo {
    var utilization: Double      // %
    var memoryUsed: UInt64       // Bytes
    var memoryTotal: UInt64      // Bytes
    var coreCount: Int
    var family: String           // e.g. "Apple M2 Pro - 19 cores"
    var displayFPS: Double       // Current display refresh rate (Hz)
    var topProcesses: [GPUProcessInfo] = []
}

class GPUMonitor {
    private let device: MTLDevice?
    private var cachedUtilization: Double = 0

    /// Component power from IOReport's "Energy Model" (watts), sampled by the same
    /// helper run as GPU utilization. Zero where the chip doesn't report a channel
    /// (e.g. CPU on M5 reads 0 — per-app CPU energy comes from the kernel instead).
    struct ComponentPower { var gpu = 0.0, cpu = 0.0, ane = 0.0, dram = 0.0 }
    private(set) var componentPower = ComponentPower()
    private var pollingQueue = DispatchQueue(label: "gpu.ioreport", qos: .utility)
    private var isPolling = false
    private var helperPath: String?

    init() {
        self.device = MTLCreateSystemDefaultDevice()
        // Helper is compiled lazily on first sample (off the main thread)
    }

    private var helperCompileAttempted = false

    /// Pre-compile the IOReport helper script into a binary for fast execution
    private func compileHelper() {
        // v2 also prints Energy Model watts; new name so an old cached binary isn't reused
        let srcPath = "/tmp/bstats_gpu_helper_v2.swift"
        let binPath = "/tmp/bstats_gpu_helper_v2"

        // Only recompile if binary doesn't exist
        if FileManager.default.isExecutableFile(atPath: binPath) {
            helperPath = binPath
            return
        }

        try? GPUMonitor.helperScript.write(toFile: srcPath, atomically: true, encoding: .utf8)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        proc.arguments = ["-O", "-o", binPath, srcPath]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                helperPath = binPath
            }
        } catch {}
    }

    // Static hardware info — computed once (was re-read from IORegistry every poll)
    private lazy var cachedCoreCount: Int = getGPUCoreCount()
    private lazy var cachedFamily: String = device.map { describeGPUFamily($0) } ?? "Unknown"
    private var cachedFPS: Double = 0
    private var lastFPSRead: Date?
    private var cachedTopProcesses: [GPUProcessInfo] = []

    /// - Parameter includeProcesses: walk the AGXAccelerator clients for per-app GPU
    ///   usage (expensive — only when the GPU tab is on screen).
    func read(includeProcesses: Bool = false) -> GPUInfo {
        guard let device = device else {
            return GPUInfo(utilization: 0, memoryUsed: 0, memoryTotal: 0, coreCount: 0, family: "Unknown", displayFPS: 0)
        }

        let memoryTotal = UInt64(device.recommendedMaxWorkingSetSize)
        let memoryUsed = UInt64(device.currentAllocatedSize)
        let coreCount = cachedCoreCount
        let family = cachedFamily
        // Refresh rate only changes when displays change — check every 30s
        if lastFPSRead.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
            cachedFPS = readDisplayFPS()
            lastFPSRead = Date()
        }
        let fps = cachedFPS

        if includeProcesses {
            cachedTopProcesses = readGPUProcesses()
        }
        let topProcs = cachedTopProcesses

        // Driver-reported utilization is one registry read — fresh every poll. The
        // IOReport helper value (sampled every few seconds) is the fallback.
        if let live = readDeviceUtilization() { hasLiveUtilization = true; cachedUtilization = live }

        return GPUInfo(
            utilization: cachedUtilization,
            memoryUsed: memoryUsed,
            memoryTotal: memoryTotal,
            coreCount: coreCount,
            family: family,
            displayFPS: fps,
            topProcesses: topProcs
        )
    }

    // MARK: - Live utilization

    /// True once the driver's "Device Utilization %" has been read successfully, so
    /// the subprocess sampler is only needed for component power.
    private(set) var hasLiveUtilization = false
    private var acceleratorService: io_service_t = 0

    /// IOAccelerator's PerformanceStatistics → "Device Utilization %" (what the
    /// driver itself reports; ~same as IOReport GPU residency, no subprocess).
    private func readDeviceUtilization() -> Double? {
        if acceleratorService == 0 {
            acceleratorService = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
            if acceleratorService == 0 { return nil }
        }
        guard let stats = IORegistryEntryCreateCFProperty(acceleratorService, "PerformanceStatistics" as CFString,
                                                          kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
              let util = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { return nil }
        return util
    }

    // MARK: - GPU Processes

    /// Previous per-process accumulated GPU time for delta calculation
    private var previousGPUTimes: [pid_t: UInt64] = [:]
    private var previousGPUTimestamp: Date?

    /// Reads per-process GPU time from AGXAccelerator's IOKit AppUsage data,
    /// computes deltas to get recent GPU usage %, and reads memory footprint.
    /// Accumulated GPU time (ns) per client PID from AGXAccelerator's AppUsage.
    /// Also used by PowerMonitor to split GPU energy across apps.
    func readGPUClientTimes() -> [pid_t: (name: String, gpuTime: UInt64)] {
        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching("AGXAccelerator")
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return [:]
        }
        defer { IOObjectRelease(iterator) }

        let accel = IOIteratorNext(iterator)
        guard accel != 0 else { return [:] }
        defer { IOObjectRelease(accel) }

        var childIter: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(accel, kIOServicePlane, &childIter) == KERN_SUCCESS else {
            return [:]
        }
        defer { IOObjectRelease(childIter) }

        // Step 1: Collect accumulated GPU time per PID from AppUsage
        var currentGPUTimes: [pid_t: (name: String, gpuTime: UInt64)] = [:]

        var child = IOIteratorNext(childIter)
        while child != 0 {
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(child, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = props?.takeRetainedValue() as? [String: Any],
               let creator = dict["IOUserClientCreator"] as? String {

                // Parse pid and name from "pid 430, WindowServer"
                if let pidRange = creator.range(of: "pid "),
                   let commaRange = creator.range(of: ",", range: pidRange.upperBound..<creator.endIndex),
                   let pid = pid_t(creator[pidRange.upperBound..<commaRange.lowerBound]),
                   pid > 0 {
                    let name = String(creator[commaRange.upperBound...]).trimmingCharacters(in: .whitespaces)

                    // Sum accumulatedGPUTime across all AppUsage entries for this client
                    var clientGPUTime: UInt64 = 0
                    if let appUsage = dict["AppUsage"] as? [[String: Any]] {
                        for entry in appUsage {
                            if let t = entry["accumulatedGPUTime"] as? UInt64 {
                                clientGPUTime += t
                            } else if let t = entry["accumulatedGPUTime"] as? Int64, t > 0 {
                                clientGPUTime += UInt64(t)
                            }
                        }
                    }

                    let existing = currentGPUTimes[pid]
                    currentGPUTimes[pid] = (
                        name: existing?.name ?? name,
                        gpuTime: (existing?.gpuTime ?? 0) + clientGPUTime
                    )
                }
            }
            IOObjectRelease(child)
            child = IOIteratorNext(childIter)
        }
        return currentGPUTimes
    }

    private func readGPUProcesses(limit: Int = ProcessList.max) -> [GPUProcessInfo] {
        let currentGPUTimes = readGPUClientTimes()
        guard !currentGPUTimes.isEmpty else { return [] }

        // Step 2: Compute GPU usage % from deltas
        let now = Date()
        let elapsed = previousGPUTimestamp.map { now.timeIntervalSince($0) } ?? 0
        var results: [GPUProcessInfo] = []

        for (pid, current) in currentGPUTimes {
            var gpuUsage = 0.0
            if elapsed > 0, let prevTime = previousGPUTimes[pid] {
                let deltaNs = current.gpuTime.subtractingReportingOverflow(prevTime).partialValue
                // GPU time is in nanoseconds, convert to seconds, divide by elapsed wall time
                gpuUsage = (Double(deltaNs) / 1_000_000_000.0) / elapsed * 100.0
            }

            // Read memory footprint
            var memFootprint: UInt64 = 0
            var info = rusage_info_v6()
            let r = withUnsafeMutablePointer(to: &info) { ptr in
                proc_pid_rusage(pid, RUSAGE_INFO_V6, ptr.withMemoryRebound(to: Optional<rusage_info_t>.self, capacity: 1) { $0 })
            }
            if r == 0 { memFootprint = info.ri_phys_footprint }

            results.append(GPUProcessInfo(
                pid: pid,
                name: current.name,
                gpuUsage: gpuUsage,
                memoryFootprint: memFootprint
            ))
        }

        previousGPUTimes = currentGPUTimes.mapValues { $0.gpuTime }
        previousGPUTimestamp = now

        // Sort by GPU usage (active), then by memory (idle)
        results.sort { $0.gpuUsage != $1.gpuUsage ? $0.gpuUsage > $1.gpuUsage : $0.memoryFootprint > $1.memoryFootprint }
        return Array(results.prefix(limit))
    }

    // MARK: - GPU Utilization via IOReport
    //
    // NSApplication.shared breaks IOReport's createSamplesDelta (returns IOReportDrivers
    // instead of IOReportChannels). Workaround: spawn a short-lived helper process that
    // does the IOReport sampling without NSApp, and read the result via stdout.

    private static let helperScript = """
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
    let mergeChannels: (@convention(c) (CFMutableDictionary, CFDictionary, CFTypeRef?) -> Void) = f("IOReportMergeChannels")
    let simpleInt: (@convention(c) (NSDictionary, Int32) -> Int64) = f("IOReportSimpleGetIntegerValue")
    let chName: (@convention(c) (NSDictionary) -> Unmanaged<CFString>?) = f("IOReportChannelGetChannelName")
    let chUnit: (@convention(c) (NSDictionary) -> Unmanaged<CFString>?) = f("IOReportChannelGetUnitLabel")
    guard let ch = copyChannels("GPU Stats" as CFString, nil)?.takeUnretainedValue() else { print("0"); exit(0) }
    guard let m = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, ch) else { print("0"); exit(0) }
    if let em = copyChannels("Energy Model" as CFString, nil)?.takeUnretainedValue() { mergeChannels(m, em, nil) }
    var so: Unmanaged<CFMutableDictionary>?
    guard let sub = createSub(nil, m, &so, 0, nil)?.takeUnretainedValue(), let sb = so?.takeUnretainedValue() else { print("0"); exit(0) }
    guard let s1 = createSamples(sub, sb, nil)?.takeUnretainedValue() else { print("0"); exit(0) }
    let t0 = Date()
    Thread.sleep(forTimeInterval: 0.5)
    guard let s2 = createSamples(sub, sb, nil)?.takeUnretainedValue() else { print("0"); exit(0) }
    guard let d = createDelta(s1, s2, nil)?.takeUnretainedValue() else { print("0"); exit(0) }
    guard let chs = (d as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { print("0"); exit(0) }
    let dt = max(Date().timeIntervalSince(t0), 0.05)
    var busy: Int64 = 0, idle: Int64 = 0
    var gpuW = 0.0, cpuW = 0.0, aneW = 0.0, dramW = 0.0
    for c in chs {
        if (c["IOReportGroupName"] as? String) == "Energy Model" {
            let name = (chName(c)?.takeUnretainedValue() as String?) ?? ""
            let unit = (chUnit(c)?.takeUnretainedValue() as String?) ?? ""
            let div: Double = unit == "mJ" ? 1e3 : unit == "uJ" ? 1e6 : unit == "nJ" ? 1e9 : 0
            guard div > 0 else { continue }
            let w = Double(simpleInt(c, 0)) / div / dt
            // Same channel selection as macmon / powermetrics
            if name == "GPU Energy" { gpuW += w }
            else if name.hasSuffix("CPU Energy") { cpuW += w }
            else if name.hasPrefix("ANE") { aneW += w }
            else if name.hasPrefix("DRAM") { dramW += w }
            continue
        }
        guard (c["IOReportSubGroupName"] as? String) == "GPU Performance States" else { continue }
        let sc = stateGetCount(c)
        for i in 0..<sc {
            let n = (stateGetName(c, i) as String?) ?? ""
            let r = stateGetResidency(c, i)
            if n == "OFF" || n == "IDLE" { idle += r } else { busy += r }
        }
    }
    let t = busy + idle
    let util = t > 0 ? Double(busy)/Double(t)*100 : 0
    print(String(format: "%.1f %.3f %.3f %.3f %.3f", util, gpuW, cpuW, aneW, dramW))
    """

    /// Trigger an IOReport GPU utilization sample. Called externally by MonitorAggregator
    /// on a throttled schedule (every 3 polls) to reduce subprocess spawning overhead.
    func startSample() {
        startGPUSampleInternal()
    }

    private func startGPUSampleInternal() {
        guard !isPolling else { return }
        isPolling = true

        pollingQueue.async { [weak self] in
            defer { DispatchQueue.main.async { self?.isPolling = false } }
            guard let self else { return }

            // Compile once, lazily. Never fall back to `swift -e` — that runs the
            // compiler on every sample.
            if self.helperPath == nil && !self.helperCompileAttempted {
                self.helperCompileAttempted = true
                self.compileHelper()
            }
            guard let helper = self.helperPath else { return }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: helper)
            proc.arguments = []
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice

            do {
                try proc.run()
            } catch {
                return
            }

            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()

            // Output: "<util%> <gpuW> <cpuW> <aneW> <dramW>"
            guard let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            let f = output.split(separator: " ").compactMap { Double($0) }
            guard let util = f.first else { return }
            let power = ComponentPower(gpu: f.count > 1 ? f[1] : 0, cpu: f.count > 2 ? f[2] : 0,
                                       ane: f.count > 3 ? f[3] : 0, dram: f.count > 4 ? f[4] : 0)

            DispatchQueue.main.async {
                if !self.hasLiveUtilization { self.cachedUtilization = util }
                self.componentPower = power
            }
        }
    }

    // MARK: - Display FPS

    /// Reads the current refresh rate of the main display.
    /// On ProMotion displays this is dynamic (e.g. 24-120Hz).
    private func readDisplayFPS() -> Double {
        let displayID = CGMainDisplayID()
        guard let mode = CGDisplayCopyDisplayMode(displayID) else { return 0 }
        return mode.refreshRate > 0 ? mode.refreshRate : 60 // fallback for displays that report 0
    }

    // MARK: - GPU Core Count

    private func getGPUCoreCount() -> Int {
        if let count = getGPUCoreCountFromIOKit(), count > 0 {
            return count
        }
        var count: Int32 = 0
        var countSize = MemoryLayout<Int32>.size
        if sysctlbyname("machdep.cpu.gpu_core_count", &count, &countSize, nil, 0) == 0, count > 0 {
            return Int(count)
        }
        return 0
    }

    private func getGPUCoreCountFromIOKit() -> Int? {
        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching("AGXAccelerator")
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            var properties: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = properties?.takeRetainedValue() as? [String: Any],
               let coreCount = dict["gpu-core-count"] as? Int {
                IOObjectRelease(entry)
                return coreCount
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }

        let gpuEntry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("gpu"))
        if gpuEntry != 0 {
            defer { IOObjectRelease(gpuEntry) }
            if let coreCountRef = IORegistryEntryCreateCFProperty(gpuEntry, "gpu-core-count" as CFString, kCFAllocatorDefault, 0) {
                if let count = coreCountRef.takeRetainedValue() as? Int {
                    return count
                }
            }
        }

        return nil
    }

    // MARK: - GPU Family Description

    private func describeGPUFamily(_ device: MTLDevice) -> String {
        let name = device.name
        let cores = cachedCoreCount

        var familyStr = ""
        if let apple10 = MTLGPUFamily(rawValue: 1010), device.supportsFamily(apple10) {  // .apple10; raw value so older SDKs compile
            familyStr = "Apple10 (M4+)"
        } else if device.supportsFamily(.apple9) {
            familyStr = "Apple9 (M3)"
        } else if device.supportsFamily(.apple8) {
            familyStr = "Apple8 (M2)"
        } else if device.supportsFamily(.apple7) {
            familyStr = "Apple7 (M1)"
        }

        if cores > 0 {
            return "\(name) - \(cores) cores (\(familyStr))"
        } else {
            return "\(name) (\(familyStr))"
        }
    }
}
