import Foundation
import Combine

/// Debug logging is opt-in: `defaults write com.bstats.app fanDebugLog -bool true`
private let fanLogEnabled = UserDefaults.standard.bool(forKey: "fanDebugLog")

private func fanLog(_ msg: @autoclosure () -> String) {
    guard fanLogEnabled else { return }
    let msg = msg()
    let line = "\(Date()): \(msg)\n"
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: "/tmp/bstats-fanctrl.log") {
            if let fh = FileHandle(forWritingAtPath: "/tmp/bstats-fanctrl.log") {
                fh.seekToEndOfFile()
                fh.write(data)
                fh.closeFile()
            }
        } else {
            FileManager.default.createFile(atPath: "/tmp/bstats-fanctrl.log", contents: data)
        }
    }
}

/// A point on the fan speed curve: at a given temperature, target this RPM percentage.
struct FanCurvePoint: Codable, Identifiable, Equatable {
    var id = UUID()
    var temperature: Double   // °C
    var fanPercent: Double     // 0–100 (percentage of max RPM)
}

/// A saved fan curve preset.
struct FanCurvePreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var points: [FanCurvePoint]
    var createdAt: Date = Date()
}

/// Manages fan speed control via SMC.
/// Supports manual override, automatic mode, and custom temperature→RPM curves.
class FanController: ObservableObject {
    static let shared = FanController()

    enum Mode: String, Codable, CaseIterable {
        case auto = "Auto"
        case custom = "Custom Curve"
        case manual = "Manual"
    }

    // MARK: - Published state (main thread only)

    @Published var mode: Mode = .auto {
        didSet {
            if oldValue != mode {
                applyMode()
                markDirty()
            }
        }
    }
    @Published var manualPercent: Double = 50 {  // 0–100, used in manual mode
        didSet {
            fanLog("[FanCtrl] manualPercent changed to \(manualPercent), mode=\(mode)")
            markDirty()
            if mode == .manual {
                pendingManualUpdate = true
                queue.async { [weak self] in self?.tick() }
            }
        }
    }
    @Published var curvePoints: [FanCurvePoint] = FanController.defaultCurve {
        didSet {
            markDirty()
            // Clear preset name when points are manually edited
            if !isLoading { activePresetName = nil }
        }
    }

    @Published var hasUnsavedChanges: Bool = false

    /// Last applied (target) RPM per fan — for UI display only
    @Published var appliedRPM: [Int: Int] = [:]
    /// Actual current RPM read from SMC sensors
    @Published var currentRPM: [Int: Int] = [:]
    /// Last SMC write error for display in UI
    @Published var lastWriteError: String?

    /// Fan info discovered from SMC
    @Published var fanCount: Int = 0
    @Published var fanMinRPM: [Int: Int] = [:]
    @Published var fanMaxRPM: [Int: Int] = [:]

    // MARK: - Private state

    private var thermalMonitor: ThermalMonitor?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "com.bstats.fancontrol", qos: .utility)

    /// Guards lastTargetRPM and pendingManualUpdate (accessed from both threads)
    private let lock = NSLock()
    private var lastTargetRPM: [Int: Int] = [:]
    private var pendingManualUpdate: Bool = false

    /// Saved state for revert
    private var savedMode: Mode = .auto
    private var savedManualPercent: Double = 50
    private var savedCurvePoints: [FanCurvePoint] = FanController.defaultCurve

    /// Suppress markDirty during load
    private var isLoading = false

    /// Saved fan curve presets
    @Published var presets: [FanCurvePreset] = []

    func saveCurrentCurveAsPreset(name: String) {
        let preset = FanCurvePreset(name: name, points: curvePoints)
        presets.append(preset)
        persistPresets()
    }

    func loadPreset(_ preset: FanCurvePreset) {
        curvePoints = preset.points
        activePresetName = preset.name
        persistToDefaults()
    }

    func loadMacOSDefault() {
        curvePoints = Self.macOSDefaultCurve
        activePresetName = "macOS Default"
        persistToDefaults()
    }

    func deletePreset(_ preset: FanCurvePreset) {
        presets.removeAll { $0.id == preset.id }
        persistPresets()
    }

    func renamePreset(_ preset: FanCurvePreset, to newName: String) {
        if let idx = presets.firstIndex(where: { $0.id == preset.id }) {
            presets[idx].name = newName
            persistPresets()
        }
    }

    private func persistPresets() {
        if let data = try? JSONEncoder().encode(presets),
           let json = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(json, forKey: "fanCurvePresets")
        }
    }

    private func loadPresets() {
        if let json = UserDefaults.standard.string(forKey: "fanCurvePresets"),
           let data = json.data(using: .utf8),
           let saved = try? JSONDecoder().decode([FanCurvePreset].self, from: data) {
            presets = saved
        }
    }

    static let defaultCurve: [FanCurvePoint] = [
        FanCurvePoint(temperature: 40, fanPercent: 0),
        FanCurvePoint(temperature: 55, fanPercent: 15),
        FanCurvePoint(temperature: 70, fanPercent: 40),
        FanCurvePoint(temperature: 80, fanPercent: 65),
        FanCurvePoint(temperature: 90, fanPercent: 85),
        FanCurvePoint(temperature: 100, fanPercent: 100),
    ]

    /// Approximation of macOS's default thermalmonitord behavior on Apple Silicon:
    /// 0 RPM up to ~42°C, gentle ramp from ~50°C, aggressive above 85°C.
    static let macOSDefaultCurve: [FanCurvePoint] = [
        FanCurvePoint(temperature: 42, fanPercent: 0),    // Fans off at idle
        FanCurvePoint(temperature: 50, fanPercent: 0),    // Still off under light load
        FanCurvePoint(temperature: 55, fanPercent: 10),   // Gentle spin-up
        FanCurvePoint(temperature: 65, fanPercent: 20),   // Light office work
        FanCurvePoint(temperature: 75, fanPercent: 35),   // Moderate load
        FanCurvePoint(temperature: 85, fanPercent: 55),   // Heavy load
        FanCurvePoint(temperature: 92, fanPercent: 75),   // Sustained stress
        FanCurvePoint(temperature: 98, fanPercent: 90),   // Near throttle
        FanCurvePoint(temperature: 105, fanPercent: 100), // Max - thermal protection
    ]

    /// The name of the currently active preset (nil = unsaved/custom)
    @Published var activePresetName: String? = nil

    private init() {
        loadSavedCurve()
        loadPresets()
    }

    /// Set by the popover: true while the Fan Control tab is on screen
    var isDisplayActive: Bool = false

    // MARK: - Lifecycle

    /// Start the fan controller loop. Call once with the thermal monitor reference.
    func start(thermalMonitor: ThermalMonitor) {
        self.thermalMonitor = thermalMonitor
        discoverFans()

        // Try to reconnect to an EXISTING helper silently (no password prompt).
        // Only prompts if user clicks "Enable" in the UI.
        let helper = FanHelperManager.shared
        helper.tryReconnectOnly { connected in
            fanLog("[FanCtrl] startup: reconnect to existing helper = \(connected)")
        }

        applyMode()

        timer?.cancel()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + 2, repeating: 5.0, leeway: .seconds(2))
        source.setEventHandler { [weak self] in
            self?.tick()
        }
        source.resume()
        timer = source
    }

    func stop() {
        timer?.cancel()
        timer = nil
        restoreAutoMode()
    }

    // MARK: - Save / Revert / Dirty

    private func markDirty() {
        guard !isLoading else { return }
        DispatchQueue.main.async {
            self.hasUnsavedChanges = true
        }
    }

    /// Persist current settings to UserDefaults and snapshot for revert.
    func saveSettings() {
        persistToDefaults()
        snapshotSavedState()
        DispatchQueue.main.async {
            self.hasUnsavedChanges = false
        }
    }

    /// Revert to last saved state.
    func revertSettings() {
        isLoading = true
        mode = savedMode
        manualPercent = savedManualPercent
        curvePoints = savedCurvePoints
        isLoading = false

        // Re-apply the reverted mode
        applyMode()

        DispatchQueue.main.async {
            self.hasUnsavedChanges = false
        }
    }

    private func snapshotSavedState() {
        savedMode = mode
        savedManualPercent = manualPercent
        savedCurvePoints = curvePoints
    }

    // MARK: - Fan Discovery

    private func discoverFans() {
        guard let thermal = thermalMonitor else { return }

        // Read actual fan count from SMC "FNum" key (authoritative on all Macs)
        let smcFanCount = thermal.readFanCount()
        fanLog("[FanCtrl] SMC FNum reports \(smcFanCount) fans")

        var count = 0
        var mins: [Int: Int] = [:]
        var maxes: [Int: Int] = [:]
        let maxFans = smcFanCount > 0 ? smcFanCount : 4  // Fallback to probing if FNum unavailable

        for i in 0..<maxFans {
            // Verify the fan actually responds to reads
            guard let actualRPM = thermal.readFanRPM(key: "F\(i)Ac") else {
                fanLog("[FanCtrl] fan \(i): F\(i)Ac read failed, stopping discovery")
                break
            }

            let maxRPM = thermal.getFanMaxRPM(fanIndex: i)
            let minRPM = thermal.getFanMinRPM(fanIndex: i)

            fanLog("[FanCtrl] fan \(i): actual=\(actualRPM) min=\(minRPM) max=\(maxRPM)")

            if maxRPM > 0 {
                mins[i] = minRPM
                maxes[i] = maxRPM
                count += 1
            } else if actualRPM > 0 {
                // Fan exists but max key missing — estimate
                mins[i] = 0
                maxes[i] = max(actualRPM * 2, 6000)
                count += 1
            } else if smcFanCount > 0 {
                // SMC says this fan exists but reports 0 RPM — may be idle
                mins[i] = 0
                maxes[i] = 6000
                count += 1
            } else {
                break
            }
        }
        DispatchQueue.main.async {
            self.fanMinRPM = mins
            self.fanMaxRPM = maxes
            self.fanCount = count
        }
    }

    // MARK: - Tick (runs on background queue)

    private func tick() {
        guard let thermal = thermalMonitor else {
            fanLog("[FanCtrl] tick: no thermalMonitor")
            return
        }

        let currentMode = mode
        // Auto mode writes nothing to the SMC; the RPM readout is only for the
        // Fan tab, so skip the SMC reads + UI publish when it isn't on screen.
        if currentMode == .auto && !isDisplayActive { return }
        let currentManualPct = manualPercent
        let currentFanCount = fanCount
        fanLog("[FanCtrl] tick: mode=\(currentMode) pct=\(currentManualPct) fans=\(currentFanCount)")
        let currentMaxRPM = fanMaxRPM
        let currentMinRPM = fanMinRPM

        // Check if we need to force-write due to slider change
        lock.lock()
        let forceWrite = pendingManualUpdate
        if forceWrite {
            pendingManualUpdate = false
            lastTargetRPM.removeAll()
        }
        lock.unlock()

        // Always read actual fan speeds from SMC for display
        readCurrentRPM(thermal: thermal, count: currentFanCount)

        switch currentMode {
        case .auto:
            break

        case .manual:
            applyRPM(percent: currentManualPct, thermal: thermal, count: currentFanCount,
                     maxRPMs: currentMaxRPM, minRPMs: currentMinRPM)

        case .custom:
            let thermalInfo = thermal.read()
            let pct = interpolateCurve(temperature: thermalInfo.cpuTemp)
            applyRPM(percent: pct, thermal: thermal, count: currentFanCount,
                     maxRPMs: currentMaxRPM, minRPMs: currentMinRPM)
        }
    }

    /// Read actual RPM from SMC sensors for all discovered fans.
    private func readCurrentRPM(thermal: ThermalMonitor, count: Int) {
        var rpms: [Int: Int] = [:]
        for i in 0..<count {
            if let actual = thermal.readFanRPM(key: "F\(i)Ac") {
                rpms[i] = actual
            }
        }
        DispatchQueue.main.async {
            self.currentRPM = rpms
        }
    }

    /// Compute target RPM and write to SMC. Skips writes when target unchanged.
    private func applyRPM(percent: Double, thermal: ThermalMonitor, count: Int,
                          maxRPMs: [Int: Int], minRPMs: [Int: Int]) {
        for i in 0..<count {
            let maxRPM = maxRPMs[i] ?? 6000
            let minRPM = minRPMs[i] ?? 0
            let targetRPM = minRPM + Int(Double(maxRPM - minRPM) * percent / 100.0)

            lock.lock()
            let unchanged = lastTargetRPM[i] == targetRPM
            if !unchanged { lastTargetRPM[i] = targetRPM }
            lock.unlock()

            if unchanged { continue }

            let helper = FanHelperManager.shared
            var modeOk = false
            var rpmOk = false

            fanLog("[FanCtrl] fan=\(i) target=\(targetRPM) helper.isConnected=\(helper.isConnected)")

            if helper.isConnected {
                modeOk = helper.sendCommandSync(["cmd": "set_mode", "fan": i, "manual": true])
                rpmOk = helper.sendCommandSync(["cmd": "set_rpm", "fan": i, "rpm": targetRPM])
                fanLog("[FanCtrl] helper: mode=\(modeOk) rpm=\(rpmOk)")
            } else {
                modeOk = thermal.setFanMode(fanIndex: i, manual: true)
                rpmOk = thermal.setFanTargetRPM(fanIndex: i, rpm: targetRPM)
                fanLog("[FanCtrl] direct: mode=\(modeOk) rpm=\(rpmOk)")
            }

            DispatchQueue.main.async {
                self.appliedRPM[i] = targetRPM
                if !modeOk || !rpmOk {
                    self.lastWriteError = "Fan control requires admin access. Click \"Enable\" in the fan control tab."
                } else {
                    self.lastWriteError = nil
                }
            }
        }
    }

    /// Linear interpolation along the fan curve.
    func interpolateCurve(temperature: Double) -> Double {
        let sorted = curvePoints.sorted { $0.temperature < $1.temperature }
        guard !sorted.isEmpty else { return 0 }

        if temperature <= sorted.first!.temperature { return sorted.first!.fanPercent }
        if temperature >= sorted.last!.temperature { return sorted.last!.fanPercent }

        for i in 0..<(sorted.count - 1) {
            let lo = sorted[i]
            let hi = sorted[i + 1]
            if temperature >= lo.temperature && temperature <= hi.temperature {
                let t = (temperature - lo.temperature) / (hi.temperature - lo.temperature)
                return lo.fanPercent + t * (hi.fanPercent - lo.fanPercent)
            }
        }
        return sorted.last!.fanPercent
    }

    // MARK: - Mode Changes

    private func applyMode() {
        guard let thermal = thermalMonitor else { return }

        // CRITICAL: All SMC/helper writes must happen OFF the main thread.
        // sendCommandSync blocks (up to 2s socket timeout) and would deadlock
        // or trigger a watchdog kill if called from the main thread.
        let currentMode = mode
        let currentFanCount = fanCount

        queue.async { [weak self] in
            guard let self else { return }
            let helper = FanHelperManager.shared

            if currentMode == .auto {
                self.restoreAutoModeAsync(thermal: thermal, helper: helper, count: currentFanCount)
            } else {
                self.lock.lock()
                self.lastTargetRPM.removeAll()
                self.lock.unlock()

                for i in 0..<currentFanCount {
                    if helper.isConnected {
                        _ = helper.sendCommandSync(["cmd": "set_mode", "fan": i, "manual": true])
                    } else {
                        _ = thermal.setFanMode(fanIndex: i, manual: true)
                    }
                }
                self.tick()
            }
        }
        persistToDefaults()
    }

    private func restoreAutoMode() {
        guard let thermal = thermalMonitor else { return }
        let count = fanCount
        queue.async { [weak self] in
            self?.restoreAutoModeAsync(thermal: thermal, helper: FanHelperManager.shared, count: count)
        }
    }

    private func restoreAutoModeAsync(thermal: ThermalMonitor, helper: FanHelperManager, count: Int) {
        for i in 0..<count {
            if helper.isConnected {
                _ = helper.sendCommandSync(["cmd": "set_mode", "fan": i, "manual": false])
            } else {
                _ = thermal.setFanMode(fanIndex: i, manual: false)
            }
        }
        lock.lock()
        lastTargetRPM.removeAll()
        lock.unlock()
        DispatchQueue.main.async {
            self.appliedRPM.removeAll()
        }
    }

    // MARK: - Persistence

    private func persistToDefaults() {
        if let data = try? JSONEncoder().encode(curvePoints),
           let json = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(json, forKey: "fanCurvePoints")
        }
        UserDefaults.standard.set(mode.rawValue, forKey: "fanControlMode")
        UserDefaults.standard.set(manualPercent, forKey: "fanManualPercent")
    }

    /// Load saved curve points. Always starts in auto mode with 0% manual —
    /// the user must explicitly enable fan control each session.
    private func loadSavedCurve() {
        isLoading = true
        defer {
            isLoading = false
            snapshotSavedState()
        }

        if let json = UserDefaults.standard.string(forKey: "fanCurvePoints"),
           let data = json.data(using: .utf8),
           let points = try? JSONDecoder().decode([FanCurvePoint].self, from: data),
           !points.isEmpty {
            curvePoints = points
        }
        // Always start in auto mode — fans should not spin up on app launch
        _mode = Published(initialValue: .auto)
        manualPercent = 0
    }

    func resetCurveToDefault() {
        curvePoints = Self.defaultCurve
        activePresetName = "Default"
        persistToDefaults()
    }
}
