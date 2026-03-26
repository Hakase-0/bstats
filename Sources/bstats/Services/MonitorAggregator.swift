import Foundation
import Combine

class MonitorAggregator: ObservableObject {
    @Published var latestSnapshot = SystemSnapshot()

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

    // Throttle counters — slow monitors run every Nth poll
    private var pollCount: UInt = 0
    private let thermalEveryN: UInt = 5     // thermal/battery every 5 polls (~10s at 2s)
    private let bluetoothEveryN: UInt = 10  // bluetooth every 10 polls (~20s)
    private let mlxEveryN: UInt = 5         // MLX every 5 polls
    private let freqEveryN: UInt = 5        // CPU frequency every 5 polls (~10s) — spawns subprocess
    private let gpuSampleEveryN: UInt = 3   // GPU IOReport every 3 polls (~6s) — spawns subprocess
    private let nettopEveryN: UInt = 3      // nettop every 3 polls (~6s) — spawns subprocess
    private let privacyEveryN: UInt = 5     // Privacy scan every 5 polls (~10s)
    private let gpuProcessEveryN: UInt = 5  // GPU process IORegistry every 5 polls

    // Popover visibility — when closed, reduce polling frequency
    @Published var isPopoverVisible: Bool = false
    private var backgroundPollInterval: TimeInterval = 5.0  // Slower when hidden
    private var foregroundPollInterval: TimeInterval = 2.0   // Normal when visible
    private var currentInterval: TimeInterval = 2.0

    // Privacy monitor — only scan when privacy tab is active
    var isPrivacyTabVisible: Bool = false

    // Persistent history arrays — mutated in place instead of copy-on-append
    private var cpuHistory: [Double] = []
    private var gpuHistory: [Double] = []
    private var memoryHistory: [Double] = []
    private var networkDownHistory: [Double] = []
    private var networkUpHistory: [Double] = []

    // Menu bar rendering throttle — only publish every Nth snapshot when popover hidden
    private var menuBarUpdateCounter: UInt = 0
    private let menuBarEveryN: UInt = 2  // Update menu bar every 2 polls when popover hidden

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
    }

    func startPolling(interval: TimeInterval) {
        foregroundPollInterval = interval
        currentInterval = interval

        // Warmup read so CPU/network deltas have a baseline
        _ = system.readCPU()
        _ = network.read()
        system.compileCPUFreqHelper()

        timer?.cancel()

        let source = DispatchSource.makeTimerSource(queue: pollQueue)
        source.schedule(deadline: .now() + 1.0, repeating: interval, leeway: .milliseconds(100))
        source.setEventHandler { [weak self] in
            self?.poll()
        }
        source.resume()
        timer = source
    }

    /// Adjust polling rate based on popover visibility.
    /// When popover is hidden, slow down to save power.
    func setPopoverVisible(_ visible: Bool) {
        let newInterval = visible ? foregroundPollInterval : backgroundPollInterval
        guard newInterval != currentInterval else { return }
        currentInterval = newInterval

        timer?.cancel()
        let source = DispatchSource.makeTimerSource(queue: pollQueue)
        source.schedule(deadline: .now() + newInterval, repeating: newInterval, leeway: .milliseconds(200))
        source.setEventHandler { [weak self] in
            self?.poll()
        }
        source.resume()
        timer = source

        DispatchQueue.main.async {
            self.isPopoverVisible = visible
        }
    }

    func stopPolling() {
        timer?.cancel()
        timer = nil
    }

    private func poll() {
        pollCount &+= 1
        let popoverVisible = isPopoverVisible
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

        // CPU frequency: EXPENSIVE (spawns subprocess + 0.5s sleep)
        // Only sample every 5 polls (~10s)
        if pollCount % freqEveryN == 0 {
            system.startFrequencySample()
        }

        // GPU: read cached utilization (fast). IOReport sampling throttled.
        let gpuInfo = gpu.read()
        snapshot.gpuUsage = gpuInfo.utilization
        snapshot.gpuMemoryUsed = gpuInfo.memoryUsed
        snapshot.gpuMemoryTotal = gpuInfo.memoryTotal
        snapshot.gpuCoreCount = gpuInfo.coreCount
        snapshot.gpuFamily = gpuInfo.family
        snapshot.displayFPS = gpuInfo.displayFPS
        snapshot.topGPUProcesses = gpuInfo.topProcesses

        // GPU IOReport sampling: EXPENSIVE (spawns subprocess + 0.5s sleep)
        // Only trigger every 3 polls (~6s)
        if pollCount % gpuSampleEveryN == 0 {
            gpu.startSample()
        }

        // ── Throttled monitors: only run every Nth poll ──

        // Thermal + battery: changes slowly, SMC reads are not free
        if pollCount % thermalEveryN == 0 {
            cachedThermal = thermal.read()
            cachedBattery = battery.read()
        }
        snapshot.cpuTemperature = cachedThermal.cpuTemp
        snapshot.gpuTemperature = cachedThermal.gpuTemp
        snapshot.ssdTemperature = cachedThermal.ssdTemp
        snapshot.fanSpeeds = cachedThermal.fans
        snapshot.thermalPressure = cachedThermal.pressure
        snapshot.batteryLevel = cachedBattery.level
        snapshot.isCharging = cachedBattery.isCharging
        snapshot.cycleCount = cachedBattery.cycleCount
        snapshot.batteryHealth = cachedBattery.health
        snapshot.timeRemaining = cachedBattery.timeRemaining
        snapshot.timeToCharge = cachedBattery.timeToCharge
        snapshot.wattage = cachedBattery.wattage

        // MLX: scans all processes, expensive
        if pollCount % mlxEveryN == 0 {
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

        // Disk
        let diskInfo = system.readDisk()
        snapshot.diskUsed = diskInfo.used
        snapshot.diskTotal = diskInfo.total
        snapshot.diskReadRate = diskInfo.readRate
        snapshot.diskWriteRate = diskInfo.writeRate

        // ── History: mutate in place, no copy ──
        appendHistory(&cpuHistory, value: snapshot.cpuUsage)
        appendHistory(&gpuHistory, value: snapshot.gpuUsage)
        let memPct = snapshot.memoryTotal > 0 ? Double(snapshot.memoryUsed) / Double(snapshot.memoryTotal) * 100 : 0
        appendHistory(&memoryHistory, value: memPct)
        appendHistory(&networkDownHistory, value: snapshot.downloadRate)
        appendHistory(&networkUpHistory, value: snapshot.uploadRate)

        snapshot.cpuHistory = cpuHistory
        snapshot.gpuHistory = gpuHistory
        snapshot.memoryHistory = memoryHistory
        snapshot.networkDownHistory = networkDownHistory
        snapshot.networkUpHistory = networkUpHistory
        snapshot.timestamp = Date()

        // Publish to main thread
        // When popover is hidden, only publish every 2 polls to reduce main-thread rendering
        menuBarUpdateCounter &+= 1
        let shouldPublish = popoverVisible || (menuBarUpdateCounter % menuBarEveryN == 0)

        if shouldPublish {
            DispatchQueue.main.async { [weak self] in
                self?.latestSnapshot = snapshot
            }
        }

        // ── Kick off slow background work for next poll ──
        bgQueue.async { [weak self] in
            guard let self else { return }
            let topCPU = self.system.readTopCPUProcesses()
            let topMem = self.system.readTopMemoryProcesses()

            // nettop: EXPENSIVE (spawns subprocess). Only every 3 polls.
            var netInfo = self.cachedNet
            if self.pollCount % self.nettopEveryN == 0 {
                netInfo = self.network.read()
            }

            // Bluetooth only every Nth poll
            var bt = self.cachedBluetooth
            if self.pollCount % self.bluetoothEveryN == 0 {
                bt = self.bluetooth.read()
            }

            DispatchQueue.main.async {
                self.cachedTopCPU = topCPU
                self.cachedTopMem = topMem
                self.cachedNet = netInfo
                self.cachedBluetooth = bt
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
