import Foundation
import Metal
import IOKit
import CoreGraphics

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
    /// IOReport sample as GPU utilization. Zero where the chip doesn't report a channel
    /// (e.g. CPU on M5 reads 0 — per-app CPU energy comes from the kernel instead).
    struct ComponentPower { var gpu = 0.0, cpu = 0.0, ane = 0.0, dram = 0.0 }
    private(set) var componentPower = ComponentPower()
    private var pollingQueue = DispatchQueue(label: "gpu.ioreport", qos: .utility)
    private var isPolling = false
    /// Persistent in-process IOReport subscription (created lazily on pollingQueue).
    private var sampler: IOReportSampler?
    private var samplerAttempted = false

    init() {
        self.device = MTLCreateSystemDefaultDevice()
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
        // IOReport residency (sampled every few seconds) is the fallback.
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

    // MARK: - GPU Utilization + component power via IOReport (in-process)

    /// Trigger an IOReport sample of GPU residency and Energy Model power.
    /// Called by MonitorAggregator on a throttled schedule. Values are averaged over
    /// the interval since the previous sample.
    func startSample() {
        guard !isPolling else { return }
        isPolling = true

        pollingQueue.async { [weak self] in
            defer { DispatchQueue.main.async { self?.isPolling = false } }
            guard let self else { return }
            if !self.samplerAttempted {
                self.samplerAttempted = true
                self.sampler = IOReportSampler(groups: [("GPU Stats", "GPU Performance States"), ("Energy Model", nil)])
            }
            guard let sample = self.sampler?.sample() else { return }

            var busy: Int64 = 0, idle: Int64 = 0
            var power = ComponentPower()
            for channel in sample.channels {
                if channel.group == "Energy Model" {
                    let unit = channel.unit
                    let div: Double = unit == "mJ" ? 1e3 : unit == "uJ" ? 1e6 : unit == "nJ" ? 1e9 : 0
                    guard div > 0 else { continue }
                    let watts = Double(channel.integerValue) / div / sample.interval
                    // Same channel selection as macmon / powermetrics
                    let name = channel.name
                    if name == "GPU Energy" { power.gpu += watts }
                    else if name.hasSuffix("CPU Energy") { power.cpu += watts }
                    else if name.hasPrefix("ANE") { power.ane += watts }
                    else if name.hasPrefix("DRAM") { power.dram += watts }
                } else if channel.subgroup == "GPU Performance States" {
                    for state in channel.states {
                        if state.name == "OFF" || state.name == "IDLE" { idle += state.residency } else { busy += state.residency }
                    }
                }
            }
            let total = busy + idle
            let util = total > 0 ? Double(busy) / Double(total) * 100 : 0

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
