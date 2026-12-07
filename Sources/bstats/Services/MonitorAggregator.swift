import Foundation
import Combine
import IOKit.ps

class MonitorAggregator: ObservableObject {
    /// Drives the SwiftUI popover. Only published while the popover is open —
    /// otherwise the hidden view tree would re-layout on every update.
    @Published private(set) var latestSnapshot = SystemSnapshot()
    /// Drives the menu bar (plain Combine, no SwiftUI invalidation).
    let menuBarSnapshot = CurrentValueSubject<SystemSnapshot, Never>(SystemSnapshot())

    private let system: SystemMonitor
    private let gpu: GPUMonitor
    private let mlx: MLXMonitor
    private let thermal: ThermalMonitor
    private let network: NetworkMonitor
    private let battery: BatteryMonitor
    private let bluetooth: BluetoothMonitor

    private var timer: DispatchSourceTimer?
    private let maxHistoryPoints = 60

    // Cached results from background work
    private var cachedTopCPU: [ProcessCPUInfo] = []
    private var cachedTopMem: [ProcessMemoryInfo] = []
    private var cachedNet = NetworkInfo(downloadBytesPerSec: 0, uploadBytesPerSec: 0, interfaceName: "", ipAddresses: [], topProcesses: [])
    private var cachedBluetooth: [BluetoothDeviceInfo] = []
    private var cachedThermal = ThermalInfo(cpuTemp: 0, gpuTemp: 0, ssdTemp: 0, fans: [], pressure: .nominal)
    private var cachedBattery = BatteryInfo(level: 0, isCharging: false, cycleCount: 0, health: 0, timeRemaining: 0, timeToCharge: 0, wattage: 0)
    private var cachedMLX = MLXInfo(processes: [], totalGPUMemory: 0)

    private let pollQueue = DispatchQueue(label: "com.bstats.poll", qos: .utility)
    private let bgQueue = DispatchQueue(label: "com.bstats.background", qos: .utility)

    // Time-based throttles. Expensive work runs on wall-clock cadences, independent
    // of the poll interval — so a 1 s refresh only speeds up the cheap readings
    // (CPU %, memory, network counters) instead of multiplying subprocess spawns.
    private enum Job: Hashable {
        case thermal, chipTemps, bluetooth, mlx, cpuFreq, gpuSample, nettop, gpuProcesses, processes, powerApps
    }
    private static let cadence: [Job: TimeInterval] = [
        .thermal: 10,       // SMC temps/fans + battery
        .chipTemps: 2,      // CPU/GPU temps only — feeds the temperature graphs
        .bluetooth: 10,     // Bluetooth tab only
        .mlx: 10,           // process command-line scan
        .cpuFreq: 10,       // subprocess + 0.3 s sample
        .gpuSample: 6,      // subprocess + 0.5 s sample
        .nettop: 4,         // subprocess, Network tab only
        .gpuProcesses: 4,   // IORegistry walk, GPU tab only
        .processes: 2,      // full PID scan, CPU/Memory tabs only
        .powerApps: 2,      // per-app energy scan, Power tab only
    ]
    /// Last run time per job (systemUptime). Only touched on pollQueue.
    private var lastRun: [Job: TimeInterval] = [:]

    /// True (and records the run) if `job` hasn't run within its cadence.
    /// 0.25 s slack so timer jitter doesn't skip a beat when the poll interval
    /// equals the cadence.
    private func due(_ job: Job) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastRun[job], now - last < (Self.cadence[job] ?? 0) - 0.25 { return false }
        lastRun[job] = now
        return true
    }

    // Popover visibility — when closed, reduce polling frequency
    @Published var isPopoverVisible: Bool = false
    /// The user's update interval. The menu bar refreshes at this rate whether or
    /// not the popover is open — the expensive work is throttled per job above,
    /// so a closed-popover poll is just a few cheap mach/IOKit reads.
    private var pollInterval: TimeInterval = 1.0

    /// Which popover tab is on screen. Written on main, read on pollQueue —
    /// always mutate through setActiveTab so reads stay on one queue.
    private var activeTab: PopoverTab = .overview

    func setActiveTab(_ tab: PopoverTab) {
        pollQueue.async { self.activeTab = tab }
    }

    /// Whether a GPU widget is in the menu bar (then GPU % must be sampled even when hidden)
    private var menuBarShowsGPU = false

    func setMenuBarShowsGPU(_ shows: Bool) {
        pollQueue.async { self.menuBarShowsGPU = shows }
    }

    // Persistent history arrays — mutated in place instead of copy-on-append
    private var cpuHistory: [Double] = []
    private var gpuHistory: [Double] = []
    private var cpuTempHistory: [Double] = []
    private var gpuTempHistory: [Double] = []
    private var fanHistories: [SessionHistory] = []
    private var fanHistoryStart = Date()
    private var memoryHistory: [Double] = []
    private var networkDownHistory: [Double] = []
    private var networkUpHistory: [Double] = []


    init(system: SystemMonitor, gpu: GPUMonitor, mlx: MLXMonitor,
         thermal: ThermalMonitor, network: NetworkMonitor, battery: BatteryMonitor,
         bluetooth: BluetoothMonitor) {
        self.system = system
        self.gpu = gpu
        self.mlx = mlx
        self.thermal = thermal
        self.network = network
        self.battery = battery
        self.bluetooth = bluetooth
        self.power = PowerMonitor(thermal: thermal, gpu: gpu)
    }

    private let power: PowerMonitor
    private var powerHistory: [Double] = []
    private var cachedAppPower: [AppPowerInfo] = []
    private var cachedAppCPUWatts: Double = 0

    func startPolling(interval: TimeInterval) {
        pollInterval = interval

        // Warmup read so CPU/network deltas have a baseline
        _ = system.readCPU()
        _ = network.read()

        observePowerSourceChanges()

        scheduleTimer(interval: interval, firstFire: isPopoverVisible ? 0.05 : 1.0)
    }

    private func scheduleTimer(interval: TimeInterval, firstFire: TimeInterval) {
        NSLog("[bstats] poll interval %.1fs", interval)
        timer?.cancel()
        let source = DispatchSource.makeTimerSource(queue: pollQueue)
        // Small leeway lets macOS coalesce wakeups without visibly lagging the menu bar
        source.schedule(deadline: .now() + firstFire, repeating: interval, leeway: .milliseconds(100))
        source.setEventHandler { [weak self] in
            self?.poll()
        }
        source.resume()
        timer = source
    }

    // MARK: - Power source notifications

    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var batteryDirty = false

    /// macOS posts this when AC is connected/disconnected or charging starts/stops,
    /// so the plugged-in / on-hold indicator updates instantly instead of waiting
    /// for the next throttled battery read.
    private func observePowerSourceChanges() {
        guard powerSourceRunLoopSource == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let me = Unmanaged<MonitorAggregator>.fromOpaque(ctx).takeUnretainedValue()
            me.pollQueue.async {
                me.batteryDirty = true
                me.poll()
            }
        }, context)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        powerSourceRunLoopSource = source
    }

    /// Track popover visibility (gates the tab-specific background work).
    func setPopoverVisible(_ visible: Bool) {
        DispatchQueue.main.async {
            self.isPopoverVisible = visible
            // Catch the popover up immediately with the newest data
            if visible { self.latestSnapshot = self.menuBarSnapshot.value }
        }
    }

    func stopPolling() {
        timer?.cancel()
        timer = nil
    }

    private func poll() {
        let popoverVisible = isPopoverVisible
        let tab = activeTab
        var snapshot = SystemSnapshot()

        // ── Fast path: CPU (lightweight mach calls) ──
        let cpuInfo = system.readCPU()
        snapshot.cpuUsage = cpuInfo.totalUsage
        snapshot.perCoreUsage = cpuInfo.perCore

        // Core cluster map is cached after first call — free
        let clusterMap = system.readCoreClusterMap()
        snapshot.coreClusterTypes = clusterMap.map(\.clusterType)
        snapshot.coreClusterIds = clusterMap.map(\.clusterId)

        // Memory: single combined call instead of 3 separate mach calls
        let memAll = system.readMemoryAll()
        snapshot.memoryTotal = memAll.total
        snapshot.memoryUsed = memAll.used
        snapshot.memoryPressure = memAll.total > 0 ? Double(memAll.used) / Double(memAll.total) * 100 : 0
        snapshot.memoryWired = memAll.wired
        snapshot.memoryActive = memAll.active
        snapshot.memoryInactive = memAll.inactive
        snapshot.memoryCompressed = memAll.compressed
        snapshot.memoryFree = memAll.free
        snapshot.memoryPurgeable = memAll.purgeable
        snapshot.swapUsed = system.readSwapUsed()

        // CPU counts — cached internally, essentially free
        snapshot.cpuCoreCount = system.readCPUCoreCount()
        snapshot.cpuPerfCoreCount = system.readCPUPerfCoreCount()
        snapshot.cpuEffCoreCount = system.readCPUEffCoreCount()

        // Use cached process lists (updated async in background)
        snapshot.topCPUProcesses = cachedTopCPU
        snapshot.topMemoryProcesses = cachedTopMem
        snapshot.perCoreFreqPct = system.readPerCoreFrequencies()

        // CPU frequency: EXPENSIVE (spawns subprocess + 0.3s sample) — CPU tab only
        if popoverVisible, tab == .cpu, due(.cpuFreq) {
            system.startFrequencySample()
        }

        // GPU: read cached utilization (fast). IOReport sampling throttled.
        // Per-app GPU usage walks every AGXAccelerator client — GPU tab only
        let gpuInfo = gpu.read(includeProcesses: popoverVisible && tab == .gpu && due(.gpuProcesses))
        snapshot.gpuUsage = gpuInfo.utilization
        snapshot.gpuMemoryUsed = gpuInfo.memoryUsed
        snapshot.gpuMemoryTotal = gpuInfo.memoryTotal
        snapshot.gpuCoreCount = gpuInfo.coreCount
        snapshot.gpuFamily = gpuInfo.family
        snapshot.displayFPS = gpuInfo.displayFPS
        snapshot.topGPUProcesses = gpuInfo.topProcesses

        // GPU IOReport sampling: EXPENSIVE (spawns subprocess + 0.5s sample)
        let gpuOnScreen = popoverVisible ? (tab == .overview || tab == .gpu || tab == .power) : menuBarShowsGPU
        // The sampler subprocess is only needed for utilization when the driver
        // doesn't report it live; otherwise just for the Power tab's GPU watts.
        let needSampler = gpu.hasLiveUtilization ? (popoverVisible && tab == .power) : gpuOnScreen
        if needSampler, due(.gpuSample) {
            gpu.startSample()
        }

        // Thermal + battery: changes slowly, SMC reads are not free
        if due(.thermal) {
            cachedThermal = thermal.read()
            cachedBattery = battery.read()
            batteryDirty = false
        } else if batteryDirty {
            cachedBattery = battery.read()
            batteryDirty = false
        }
        if due(.chipTemps) {
            let t = thermal.readChipTemps()
            cachedThermal.cpuTemp = t.cpu
            cachedThermal.gpuTemp = t.gpu
            // Fan RPM rides along (one SMC read per fan) for the Fans tab graph
            let rpms = thermal.readFanCurrentRPMs(count: cachedThermal.fans.count)
            for (i, rpm) in rpms.enumerated() { if let rpm { cachedThermal.fans[i].currentRPM = rpm } }
        }
        snapshot.cpuTemperature = cachedThermal.cpuTemp
        snapshot.gpuTemperature = cachedThermal.gpuTemp
        snapshot.ssdTemperature = cachedThermal.ssdTemp
        snapshot.fanSpeeds = cachedThermal.fans
        snapshot.thermalPressure = cachedThermal.pressure
        snapshot.batteryLevel = cachedBattery.level
        snapshot.isCharging = cachedBattery.isCharging
        snapshot.isPluggedIn = cachedBattery.isPluggedIn
        snapshot.isFullyCharged = cachedBattery.isFullyCharged
        snapshot.cycleCount = cachedBattery.cycleCount
        snapshot.batteryHealth = cachedBattery.health
        snapshot.timeRemaining = cachedBattery.timeRemaining
        snapshot.timeToCharge = cachedBattery.timeToCharge
        snapshot.wattage = cachedBattery.wattage

        // MLX: scans processes — only shown in the popover (Overview badge + MLX tab)
        if popoverVisible, tab == .overview || tab == .mlx, due(.mlx) {
            cachedMLX = mlx.read()
        }
        snapshot.mlxProcesses = cachedMLX.processes
        snapshot.mlxTotalGPUMemory = cachedMLX.totalGPUMemory
        snapshot.mlxActive = !cachedMLX.processes.isEmpty

        // Network + Bluetooth: use cached (updated in background)
        snapshot.downloadRate = cachedNet.downloadBytesPerSec
        snapshot.uploadRate = cachedNet.uploadBytesPerSec
        snapshot.activeInterface = cachedNet.interfaceName
        snapshot.ipAddresses = cachedNet.ipAddresses
        snapshot.topNetworkProcesses = cachedNet.topProcesses
        snapshot.bluetoothDevices = cachedBluetooth

        // Power: SMC totals are a few IOKit calls — read every poll so the menu bar
        // "pwr" graph has continuous history.
        let totals = power.readTotals()
        snapshot.systemPower = totals.system
        snapshot.adapterPower = totals.adapter
        snapshot.batteryPower = totals.battery
        let comp = gpu.componentPower
        snapshot.gpuPower = comp.gpu
        snapshot.anePower = comp.ane
        snapshot.dramPower = comp.dram
        // CPU: SMC PPMC (whole CPU complex, incl. root daemons and kernel). Falls back
        // to IOReport (zero on M5), then to the summed per-process counters, which
        // only cover this user's processes.
        snapshot.cpuPower = totals.cpu > 0 ? totals.cpu
            : comp.cpu > 0 ? comp.cpu : cachedAppCPUWatts
        snapshot.appPower = cachedAppPower

        // Disk
        let diskInfo = system.readDisk()
        snapshot.diskUsed = diskInfo.used
        snapshot.diskTotal = diskInfo.total
        snapshot.diskReadRate = diskInfo.readRate
        snapshot.diskWriteRate = diskInfo.writeRate

        // ── History: mutate in place, no copy ──
        appendHistory(&cpuHistory, value: snapshot.cpuUsage)
        appendHistory(&gpuHistory, value: snapshot.gpuUsage)
        if snapshot.cpuTemperature > 0 { appendHistory(&cpuTempHistory, value: snapshot.cpuTemperature) }
        if snapshot.gpuTemperature > 0 { appendHistory(&gpuTempHistory, value: snapshot.gpuTemperature) }
        if fanHistories.count != snapshot.fanSpeeds.count {
            fanHistories = Array(repeating: SessionHistory(), count: snapshot.fanSpeeds.count)
            fanHistoryStart = Date()
        }
        for (i, fan) in snapshot.fanSpeeds.enumerated() {
            fanHistories[i].append(Double(fan.currentRPM))
        }
        let memPct = snapshot.memoryTotal > 0 ? Double(snapshot.memoryUsed) / Double(snapshot.memoryTotal) * 100 : 0
        appendHistory(&memoryHistory, value: memPct)
        appendHistory(&networkDownHistory, value: snapshot.downloadRate)
        appendHistory(&networkUpHistory, value: snapshot.uploadRate)
        if totals.available { appendHistory(&powerHistory, value: totals.system) }

        snapshot.cpuHistory = cpuHistory
        snapshot.gpuHistory = gpuHistory
        snapshot.cpuTempHistory = cpuTempHistory
        snapshot.gpuTempHistory = gpuTempHistory
        snapshot.fanHistories = fanHistories.map(\.points)
        snapshot.fanHistoryStart = fanHistoryStart
        snapshot.memoryHistory = memoryHistory
        snapshot.networkDownHistory = networkDownHistory
        snapshot.networkUpHistory = networkUpHistory
        snapshot.powerHistory = powerHistory
        snapshot.timestamp = Date()

        // Publish every poll — the status bar skips redraws when nothing visible changed
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.menuBarSnapshot.send(snapshot)
            if self.isPopoverVisible { self.latestSnapshot = snapshot }
        }

        // ── Kick off slow background work for next poll ──
        // Decide here (on pollQueue, which owns the throttle state), run on bgQueue.
        let runProcesses = popoverVisible && (tab == .cpu || tab == .memory) && due(.processes)
        let runNettop = popoverVisible && tab == .network && due(.nettop)
        let runBluetooth = popoverVisible && tab == .bluetooth
            && (cachedBluetooth.isEmpty || due(.bluetooth))
        let runPowerApps = popoverVisible && tab == .power && due(.powerApps)
        let gpuWatts = comp.gpu

        bgQueue.async { [weak self] in
            guard let self else { return }

            // Process lists are only shown on the CPU / Memory tabs
            let procs = runProcesses ? self.system.readTopProcesses() : nil

            // Interface byte counters are cheap (getifaddrs) — every poll, so the
            // menu bar network rate stays live. nettop (subprocess) only on Network tab.
            let netInfo = self.network.read(includeProcesses: runNettop)

            // Bluetooth: Bluetooth tab only (it isn't shown anywhere else)
            let bt = runBluetooth ? self.bluetooth.read() : nil

            // Per-app power: one rusage call per PID + GPU client walk — Power tab only
            let appPower = runPowerApps ? self.power.readApps(gpuWatts: gpuWatts) : nil

            // Write back on pollQueue — poll() reads these caches there
            // (previously written on main: a data race).
            self.pollQueue.async {
                if let procs { self.cachedTopCPU = procs.cpu; self.cachedTopMem = procs.memory }
                self.cachedNet = netInfo
                if let bt { self.cachedBluetooth = bt }
                if let appPower { self.cachedAppPower = appPower.apps; self.cachedAppCPUWatts = appPower.cpuWatts }
            }
        }
    }

    /// Append to a fixed-size ring buffer in place. No array copies.
    private func appendHistory(_ array: inout [Double], value: Double) {
        if array.count >= maxHistoryPoints {
            array.removeFirst()
        }
        array.append(value)
    }
}

/// History covering the whole session in a fixed number of points. When full,
/// neighbouring points are averaged in pairs and each point then covers twice as
/// many samples, so memory and drawing cost stay flat however long bstats runs.
struct SessionHistory {
    private(set) var points: [Double] = []
    private let capacity = 600
    private var samplesPerPoint = 1
    private var pendingSum = 0.0
    private var pendingCount = 0

    mutating func append(_ value: Double) {
        pendingSum += value
        pendingCount += 1
        guard pendingCount >= samplesPerPoint else { return }
        points.append(pendingSum / Double(pendingCount))
        pendingSum = 0
        pendingCount = 0
        if points.count >= capacity {
            points = stride(from: 0, to: points.count - 1, by: 2).map { (points[$0] + points[$0 + 1]) / 2 }
            samplesPerPoint *= 2
        }
    }
}
