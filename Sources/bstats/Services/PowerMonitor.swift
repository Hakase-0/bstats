import Foundation
import IOKit.pwr_mgt

/// Whole-system power readings from the SMC. One IOKit call each — cheap enough
/// to read on every poll for the menu bar.
struct PowerTotals {
    var system: Double = 0      // PSTR — everything: SoC, display, SSD, wireless…
    var adapter: Double = 0     // PDTR — power coming in from the charger
    var battery: Double = 0     // PPBR — power flowing out of the battery
    var cpu: Double = 0         // PPMC — CPU complex (all clusters); verified to scale with core load
    var available: Bool { system > 0 }
}

/// One app's estimated power, grouped by .app bundle (helpers roll up into
/// their parent app, like Activity Monitor's Energy tab).
struct AppPowerInfo: Identifiable, Equatable {
    var id: String { key }
    let key: String             // bundle path, or process name for non-app processes
    let name: String
    let bundlePath: String?     // for the icon
    var cpuWatts: Double        // measured: kernel per-task energy counter
    var gpuWatts: Double        // attributed: share of GPU busy time × GPU power
    var preventsSleep: Bool     // holds a power assertion keeping the Mac awake
    var totalWatts: Double { cpuWatts + gpuWatts }
}

/// Per-app power attribution.
///
/// - CPU: `ri_energy_nj` from `proc_pid_rusage(RUSAGE_INFO_V6)` — a cumulative
///   per-task energy counter (Apple Silicon), so watts = Δenergy / Δtime.
///   Unprivileged for same-user processes; system daemons aren't readable.
/// - GPU: IOReport "GPU Energy" (measured, whole GPU) split across apps by each
///   app's share of accumulated GPU time from AGXAccelerator.
/// - Everything else (display, memory, storage, root daemons) is the remainder
///   of the SMC system total and isn't attributed to apps.
final class PowerMonitor {
    private let thermal: ThermalMonitor
    private let gpu: GPUMonitor

    private var prevEnergy: [pid_t: UInt64] = [:]
    private var prevGPUTime: [pid_t: UInt64] = [:]
    private var prevTime: TimeInterval?
    private var pidBuffer: [pid_t] = []
    /// pid → (group key, display name, bundle path). Paths don't change for a pid.
    private var identityCache: [pid_t: (key: String, name: String, bundle: String?)] = [:]

    init(thermal: ThermalMonitor, gpu: GPUMonitor) {
        self.thermal = thermal
        self.gpu = gpu
    }

    // MARK: - Totals (SMC)

    func readTotals() -> PowerTotals {
        var t = PowerTotals()
        t.system = thermal.readPowerWatts("PSTR") ?? 0
        t.adapter = thermal.readPowerWatts("PDTR") ?? 0
        t.battery = thermal.readPowerWatts("PPBR") ?? 0
        t.cpu = thermal.readPowerWatts("PPMC") ?? 0
        return t
    }

    // MARK: - Per-app

    /// Returns apps sorted by total watts, plus the summed measured CPU watts of all
    /// readable processes. First call only establishes a baseline (returns empty).
    func readApps(gpuWatts: Double, limit: Int = 15) -> (apps: [AppPowerInfo], cpuWatts: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = prevTime.map { now - $0 } ?? 0

        // ── Per-process CPU energy ──
        let needed = Int(proc_listallpids(nil, 0))
        guard needed > 0 else { return ([], 0) }
        if pidBuffer.count < needed + 32 { pidBuffer = [pid_t](repeating: 0, count: needed + 32) }
        let count = Int(pidBuffer.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        })

        var energy: [pid_t: UInt64] = [:]
        energy.reserveCapacity(count)
        var info = rusage_info_v6()
        for i in 0..<min(count, pidBuffer.count) {
            let pid = pidBuffer[i]
            guard pid > 0 else { continue }
            let ok = withUnsafeMutablePointer(to: &info) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6,
                                UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self))
            }
            if ok == 0 { energy[pid] = info.ri_energy_nj }
        }

        // ── Per-process GPU time ──
        let gpuTimes = gpu.readGPUClientTimes().mapValues(\.gpuTime)

        defer {
            prevEnergy = energy
            prevGPUTime = gpuTimes
            prevTime = now
            if identityCache.count > 1024 { identityCache = identityCache.filter { energy[$0.key] != nil } }
        }
        guard elapsed > 0.2 else { return ([], 0) }

        var cpuByPid: [pid_t: Double] = [:]
        var totalCPU = 0.0
        for (pid, e) in energy {
            guard let p = prevEnergy[pid], e > p else { continue }
            let w = Double(e - p) / 1e9 / elapsed
            cpuByPid[pid] = w
            totalCPU += w
        }

        var gpuDelta: [pid_t: Double] = [:]
        var gpuDeltaSum = 0.0
        for (pid, t) in gpuTimes {
            guard let p = prevGPUTime[pid], t > p else { continue }
            gpuDelta[pid] = Double(t - p)
            gpuDeltaSum += Double(t - p)
        }

        let sleepers = pidsPreventingSleep()

        // ── Group by app ──
        var groups: [String: AppPowerInfo] = [:]
        let pids = Set(cpuByPid.keys).union(gpuDelta.keys)
        for pid in pids {
            let cpuW = cpuByPid[pid] ?? 0
            let gpuW = gpuDeltaSum > 0 ? (gpuDelta[pid] ?? 0) / gpuDeltaSum * gpuWatts : 0
            guard cpuW + gpuW >= 0.005, let id = identity(pid) else { continue }
            if var g = groups[id.key] {
                g.cpuWatts += cpuW
                g.gpuWatts += gpuW
                g.preventsSleep = g.preventsSleep || sleepers.contains(pid)
                groups[id.key] = g
            } else {
                groups[id.key] = AppPowerInfo(key: id.key, name: id.name, bundlePath: id.bundle,
                                              cpuWatts: cpuW, gpuWatts: gpuW,
                                              preventsSleep: sleepers.contains(pid))
            }
        }
        // Sleep-preventers matter even when idle — make sure they're listed
        for pid in sleepers {
            guard let id = identity(pid) else { continue }
            if groups[id.key] != nil {
                groups[id.key]?.preventsSleep = true
            } else {
                groups[id.key] = AppPowerInfo(key: id.key, name: id.name, bundlePath: id.bundle,
                                              cpuWatts: 0, gpuWatts: 0, preventsSleep: true)
            }
        }

        // Drop groups that summed below display precision (unless they hold a sleep assertion)
        let sorted = groups.values.filter { $0.totalWatts >= 0.005 || $0.preventsSleep }.sorted { $0.totalWatts > $1.totalWatts }
        return (Array(sorted.prefix(limit)), totalCPU)
    }

    // MARK: - Helpers

    /// Group helpers under their outermost .app bundle (e.g. "Code Helper (Renderer)"
    /// → "Visual Studio Code"); plain executables group by process name.
    private func identity(_ pid: pid_t) -> (key: String, name: String, bundle: String?)? {
        if let c = identityCache[pid] { return c }
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let len = proc_pidpath(pid, &buf, UInt32(buf.count))
        var result: (key: String, name: String, bundle: String?)?
        if len > 0 {
            let path = String(cString: buf)
            if let r = path.range(of: ".app/") {
                let bundle = String(path[..<r.lowerBound]) + ".app"
                let name = FileManager.default.displayName(atPath: bundle)
                    .replacingOccurrences(of: ".app", with: "")
                result = (bundle, name, bundle)
            } else {
                let name = (path as NSString).lastPathComponent
                result = ("proc:" + name, name, nil)
            }
        } else {
            var nb = [CChar](repeating: 0, count: 256)
            if proc_name(pid, &nb, UInt32(nb.count)) > 0 {
                let name = String(cString: nb)
                result = ("proc:" + name, name, nil)
            }
        }
        if let result { identityCache[pid] = result }
        return result
    }

    /// PIDs holding assertions that keep the system or display awake
    /// (Activity Monitor's "Preventing Sleep"). No privileges needed.
    private func pidsPreventingSleep() -> Set<pid_t> {
        var dictRef: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&dictRef) == kIOReturnSuccess,
              let dict = dictRef?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        let keepAwake: Set<String> = [
            "PreventUserIdleSystemSleep", "PreventSystemSleep", "NoIdleSleepAssertion",
            "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion",
        ]
        var result = Set<pid_t>()
        for (pid, assertions) in dict
        where assertions.contains(where: { keepAwake.contains($0["AssertType"] as? String ?? "") }) {
            result.insert(pid.int32Value)
        }
        return result
    }
}
