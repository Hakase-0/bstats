import SwiftUI

struct FanControlView: View {
    // Use @ObservedObject for singletons — @StateObject is for objects the view CREATES.
    // @StateObject with a shared singleton can crash during view lifecycle changes.
    @ObservedObject private var fanController = FanController.shared
    @ObservedObject private var helperManager = FanHelperManager.shared
    @EnvironmentObject var settings: SettingsManager
    /// RPM per fan, one point per poll (from the monitor aggregator)
    var fanHistories: [[Double]] = []

    /// Local slider value — NOT applied to fan until Save is pressed.
    @State private var pendingManualPercent: Double = 0
    @State private var manualSaved: Bool = false
    @State private var curveSaved: Bool = false
    @State private var isEnabling: Bool = false
    @State private var showSavePreset: Bool = false
    @State private var newPresetName: String = ""
    @State private var showPresetList: Bool = false

    private enum Element: String, TabElement {
        case controls, history, status

        static let orderKey = "fansTabOrder"

        func isDivided(from previous: Element?) -> Bool {
            previous == .controls || (self == .controls && previous != nil)
        }
    }

    /// Any fan spinning. Before the controller's first reading, goes by the last poll.
    private var fansRunning: Bool {
        fanController.currentRPM.isEmpty
            ? fanHistories.contains { ($0.last ?? 0) > 0 }
            : fanController.currentRPM.values.contains { $0 > 0 }
    }

    /// Speed of the fan running closest to its maximum, as a fraction of it.
    private var fastestFan: Double {
        fanController.currentRPM.map { Double($0.value) / Double(max(fanController.fanMaxRPM[$0.key] ?? 6000, 1)) }.max() ?? 0
    }

    var body: some View {
        VStack(spacing: 16) {
            // Header
            HStack {
                Image(systemName: fansRunning ? "fan.fill" : "fan")
                    .font(.title2)
                    .foregroundColor(fansRunning ? settings.fanColor(fastestFan) : .secondary)
                VStack(alignment: .leading) {
                    Text("Fan Control")
                        .font(.callout.bold())
                    Text(fanController.fanCount > 0
                         ? "\(fanController.fanCount) fan\(fanController.fanCount > 1 ? "s" : "") detected"
                         : "No controllable fans detected")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            if fanController.fanCount == 0 {
                noFansView
            } else {
                // Privileged helper status
                if !helperManager.isConnected {
                    enableFanControlBar
                }

                RearrangeableStack(Element.self, isShown: isShown) { element in
                    switch element {
                    case .controls: controls
                    case .history: fanHistoryView
                    case .status: fanStatusView
                    }
                }
            }
        }
        .padding(12)
        .background(
            // Use a background tap catcher instead of .onTapGesture on the VStack
            // to avoid intercepting taps on buttons and other interactive elements.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }
        )
    }

    private func isShown(_ element: Element) -> Bool {
        element != .history || fanHistories.contains { !$0.isEmpty }
    }

    private var controls: some View {
        VStack(spacing: 16) {
            // Mode picker
            modePicker

            // Mode-specific content — uses local selectedMode to avoid
            // SwiftUI rebuild races with @Published property updates.
            // Wrapped in VStack (not Group) so SwiftUI treats it as a single
            // stable container, preventing crashes during animated transitions.
            VStack(spacing: 10) {
                switch selectedMode {
                case .auto:
                    autoModeView
                case .manual:
                    manualModeView
                case .custom:
                    customCurveView
                }
            }
            .animation(nil, value: selectedMode)
        }
    }

    // MARK: - Enable Fan Control

    private var enableFanControlBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield")
                .font(.system(size: 14))
                .foregroundColor(settings.theme.warning)

            VStack(alignment: .leading, spacing: 1) {
                Text("Admin access required")
                    .font(.callout.weight(.medium))
                Text("Fan control needs elevated privileges to write to SMC")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button {
                isEnabling = true
                helperManager.ensureConnected { [weak fanController] success in
                    isEnabling = false
                    if success {
                        // Clear any previous error
                        fanController?.lastWriteError = nil
                    }
                }
            } label: {
                Text(isEnabling ? "Enabling…" : "Enable")
            }
            .buttonStyle(ThemedButtonStyle(color: settings.theme.accent))
            .disabled(isEnabling)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(settings.theme.warning.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(settings.theme.warning.opacity(0.2), lineWidth: 0.5)
                )
        )
    }

    // MARK: - No Fans

    private var noFansView: some View {
        VStack(spacing: 8) {
            Image(systemName: "fan.slash")
                .font(.system(size: 32))
                .foregroundColor(.secondary)
            Text("Fan control requires running outside the App Sandbox.")
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 20)
    }

    // MARK: - Mode Picker

    @State private var selectedMode: FanController.Mode = .auto

    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(FanController.Mode.allCases, id: \.self) { mode in
                let isSelected = selectedMode == mode
                Button {
                    guard selectedMode != mode else { return }
                    // Update local state first (instant visual feedback)
                    selectedMode = mode
                    // Then update the controller on next runloop to avoid
                    // SwiftUI view rebuild racing with @Published updates
                    DispatchQueue.main.async {
                        fanController.mode = mode
                    }
                } label: {
                    Text(mode.rawValue)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity)
                        .foregroundColor(isSelected ? .white : .secondary)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isSelected ? settings.theme.accent.opacity(0.55) : Color.secondary.opacity(0.1))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .onAppear { selectedMode = fanController.mode }
        .onChange(of: fanController.mode) { _, newMode in
            selectedMode = newMode
        }
    }

    // MARK: - Auto Mode

    @State private var autoSaved = false

    private var autoModeView: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundColor(settings.theme.accent)
                Text("macOS is managing fan speeds automatically.")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                if autoSaved {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundColor(settings.theme.accent)
                        Text("Auto mode applied")
                            .font(.callout)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                Button("Apply") {
                    fanController.saveSettings()
                    autoSaved = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { autoSaved = false }
                }
                .buttonStyle(ThemedButtonStyle(color: settings.theme.accent))
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Manual Mode

    private var manualModeView: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Fan Speed")
                    .font(.callout)
                Spacer()
                Text("\(Int(pendingManualPercent))%")
                    .font(.callout.monospacedDigit().bold())
                    .foregroundColor(settings.theme.accent)
            }

            Slider(value: $pendingManualPercent, in: 0...100, step: 5)
                .tint(settings.theme.accent)
                .disabled(!helperManager.isConnected)

            if let maxRPM = fanController.fanMaxRPM[0],
               let minRPM = fanController.fanMinRPM[0] {
                let targetRPM = minRPM + Int(Double(maxRPM - minRPM) * pendingManualPercent / 100.0)
                Text("Target: ~\(targetRPM) RPM")
                    .font(.callout.monospacedDigit())
                    .foregroundColor(.secondary)
            }

            // Save / status
            HStack {
                if manualSaved {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundColor(settings.theme.accent)
                        Text("Applied: \(Int(fanController.manualPercent))%")
                            .font(.callout)
                            .foregroundColor(.secondary)
                    }
                } else if fanController.manualPercent > 0 {
                    Text("Current: \(Int(fanController.manualPercent))%")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Button("Apply") {
                    fanController.manualPercent = pendingManualPercent
                    fanController.saveSettings()
                    manualSaved = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        manualSaved = false
                    }
                }
                .buttonStyle(ThemedButtonStyle(color: settings.theme.accent))
                .disabled(pendingManualPercent == fanController.manualPercent || !helperManager.isConnected)
            }

        }
        .onAppear {
            pendingManualPercent = 0
            manualSaved = false
        }
    }

    // MARK: - Custom Curve

    private var customCurveView: some View {
        VStack(spacing: 10) {
            // Draggable curve chart
            DraggableFanCurveChart(
                points: $fanController.curvePoints,
                theme: settings.theme
            )
            .frame(height: 160)

            // Point table — double-click temp to edit, click away to save
            VStack(spacing: 3) {
                HStack(spacing: 0) {
                    Text("TEMP")
                        .frame(width: 60, alignment: .leading)
                    Text("FAN")
                        .frame(width: 50, alignment: .leading)
                    Spacer()
                }
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 4)

                ForEach($fanController.curvePoints) { $point in
                    CurvePointRow(
                        point: $point,
                        accentColor: settings.theme.accent,
                        canDelete: fanController.curvePoints.count > 2,
                        onDelete: {
                            fanController.curvePoints.removeAll { $0.id == point.id }
                        }
                    )
                }
            }

            // Action bar: destructive left, additive center, confirmative right
            HStack(spacing: 8) {
                // Reset (destructive — left side)
                Button {
                    fanController.resetCurveToDefault()
                } label: {
                    Text("Reset")
                }
                .buttonStyle(ThemedButtonStyle(color: settings.theme.accent, kind: .secondary))

                // Add Point
                Button {
                    let newTemp = (fanController.curvePoints.sorted { $0.temperature < $1.temperature }.last?.temperature ?? 60) + 10
                    fanController.curvePoints.append(
                        FanCurvePoint(temperature: min(newTemp, 105), fanPercent: 100)
                    )
                } label: {
                    Label("Add Point", systemImage: "plus")
                }
                .buttonStyle(ThemedButtonStyle(color: settings.theme.accent, kind: .secondary))

                Spacer()

                // Status
                if curveSaved {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                        Text("Applied")
                            .font(.system(size: 11))
                    }
                    .foregroundColor(settings.theme.accent)
                }

                // Apply (confirmative — right side)
                Button {
                    fanController.saveSettings()
                    curveSaved = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { curveSaved = false }
                } label: {
                    Text("Apply")
                }
                .buttonStyle(ThemedButtonStyle(color: settings.theme.accent))
                .disabled(!helperManager.isConnected)
            }
        }
    }

    // MARK: - Curve Preset Bar

    @State private var renamingPresetId: UUID?
    @State private var renameText: String = ""

    private var presetDisplayName: String {
        fanController.activePresetName ?? "Custom"
    }

    private var curvePresetBar: some View {
        HStack(spacing: 6) {
            // Dropdown — shows current preset name as label
            Menu {
                // Built-in presets
                Section("Built-in") {
                    Button {
                        fanController.loadMacOSDefault()
                    } label: {
                        HStack {
                            Label("macOS Default", systemImage: "apple.logo")
                            if fanController.activePresetName == "macOS Default" {
                                Spacer()
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    Button {
                        fanController.resetCurveToDefault()
                    } label: {
                        HStack {
                            Label("Balanced", systemImage: "equal.circle")
                            if fanController.activePresetName == "Default" {
                                Spacer()
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                // User presets
                if !fanController.presets.isEmpty {
                    Section("Saved") {
                        ForEach(fanController.presets) { preset in
                            Button {
                                fanController.loadPreset(preset)
                            } label: {
                                HStack {
                                    Label(preset.name, systemImage: "waveform.path")
                                    if fanController.activePresetName == preset.name {
                                        Spacer()
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }

                    Section {
                        Menu("Delete Preset") {
                            ForEach(fanController.presets) { preset in
                                Button(role: .destructive) {
                                    fanController.deletePreset(preset)
                                } label: {
                                    Label(preset.name, systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "waveform.path")
                        .font(.system(size: 11))
                    Text(presetDisplayName)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.secondary.opacity(0.1))
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Spacer()

            // Save as preset
            if showSavePreset {
                HStack(spacing: 4) {
                    TextField("Name", text: $newPresetName)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                        .frame(width: 100)
                        .onSubmit { commitSavePreset() }

                    Button { commitSavePreset() } label: {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(settings.theme.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(newPresetName.trimmingCharacters(in: .whitespaces).isEmpty)

                    Button { showSavePreset = false } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Button {
                    newPresetName = ""
                    showSavePreset = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 10))
                        Text("Save")
                            .font(.callout)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(settings.theme.accent.opacity(0.12))
                    )
                }
                .buttonStyle(.plain)
                .foregroundColor(settings.theme.accent)
            }
        }
    }

    private func commitSavePreset() {
        let name = newPresetName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        fanController.saveCurrentCurveAsPreset(name: name)
        fanController.activePresetName = name
        newPresetName = ""
        showSavePreset = false
    }

    // MARK: - Fan History

    private var fanHistoryView: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(fanHistories.enumerated()), id: \.offset) { i, history in
                if !history.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(fanHistories.count > 1 ? "Fan \(i + 1) Speed History (RPM)" : "Fan Speed History (RPM)")
                            .font(.callout.bold())
                            .foregroundColor(.secondary)
                        SparklineView(data: history, height: 50, color: settings.theme.accent, snapStep: 100) { v in
                            "\(Int(max(v, 0).rounded()))"
                        }
                    }
                }
            }
        }
    }

    // MARK: - Fan Status

    private var fanStatusView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Status")
                .font(.callout.bold())
                .foregroundColor(.secondary)

            // Use a fixed array of possible fan indices (0-3) and filter by fanCount.
            // This prevents SwiftUI ForEach crashes when fanCount changes mid-layout,
            // because the ForEach identity set ([0,1,2,3]) never changes — only visibility does.
            ForEach([0, 1, 2, 3], id: \.self) { i in
                if i < fanController.fanCount {
                    let actual = fanController.currentRPM[i] ?? 0
                    let maxRPM = fanController.fanMaxRPM[i] ?? 6000
                    let pct = maxRPM > 0 ? Double(actual) / Double(maxRPM) : 0
                    let isControlled = selectedMode != .auto

                    HStack(spacing: 8) {
                        Image(systemName: actual > 0 ? "fan.fill" : "fan")
                            .font(.callout)
                            .foregroundColor(actual > 0 ? settings.fanColor(pct) : .secondary)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Fan \(i + 1)")
                                    .font(.callout.weight(.medium))
                                Spacer()
                                Text("\(actual) RPM")
                                    .font(.callout.monospacedDigit().weight(.semibold))
                                    .foregroundColor(settings.theme.accent)
                            }

                            // RPM bar
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(Color.secondary.opacity(0.12))
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(settings.fanColor(pct))
                                        .frame(width: geo.size.width * min(pct, 1.0))
                                }
                            }
                            .frame(height: 4)

                            HStack {
                                if isControlled, let target = fanController.appliedRPM[i] {
                                    Text("Target: \(target) RPM")
                                        .font(.system(size: 10).monospacedDigit())
                                        .foregroundColor(.secondary)
                                } else {
                                    Text("Auto")
                                        .font(.system(size: 10))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Text("\(Int(pct * 100))% of \(maxRPM)")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } // if i < fanCount
            } // ForEach
        }
    }
}

// MARK: - Draggable Fan Curve Chart

struct DraggableFanCurveChart: View {
    @Binding var points: [FanCurvePoint]
    let theme: ColorTheme

    private let tempMin: Double = 30
    private let tempMax: Double = 110
    private let pointRadius: CGFloat = 7

    @State private var draggingId: UUID?

    var body: some View {
        GeometryReader { geo in
            let sorted = points.sorted { $0.temperature < $1.temperature }

            ZStack {
                // Background
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.15), lineWidth: 0.5)
                    )

                // Grid
                gridLines(in: geo.size)

                if sorted.count >= 2, let first = sorted.first, let last = sorted.last {
                    // Filled area
                    Path { path in
                        path.move(to: CGPoint(
                            x: xFor(first.temperature, in: geo.size),
                            y: geo.size.height
                        ))
                        for pt in sorted {
                            path.addLine(to: CGPoint(
                                x: xFor(pt.temperature, in: geo.size),
                                y: yFor(pt.fanPercent, in: geo.size)
                            ))
                        }
                        path.addLine(to: CGPoint(
                            x: xFor(last.temperature, in: geo.size),
                            y: geo.size.height
                        ))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [theme.accent.opacity(0.2), theme.accent.opacity(0.03)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    // Line
                    Path { path in
                        for (i, pt) in sorted.enumerated() {
                            let p = CGPoint(x: xFor(pt.temperature, in: geo.size),
                                            y: yFor(pt.fanPercent, in: geo.size))
                            if i == 0 { path.move(to: p) }
                            else { path.addLine(to: p) }
                        }
                    }
                    .stroke(theme.accent, lineWidth: 2)
                }

                // Draggable points — use Array(points) to snapshot the array,
                // preventing SwiftUI from seeing identity changes mid-layout.
                ForEach(Array(points)) { pt in
                    let cx = xFor(pt.temperature, in: geo.size)
                    let cy = yFor(pt.fanPercent, in: geo.size)
                    let isDragging = draggingId == pt.id

                    Circle()
                        .fill(isDragging ? theme.accent : Color.white)
                        .frame(width: isDragging ? pointRadius * 2.5 : pointRadius * 2,
                               height: isDragging ? pointRadius * 2.5 : pointRadius * 2)
                        .overlay(
                            Circle()
                                .stroke(theme.accent, lineWidth: isDragging ? 2.5 : 2)
                        )
                        .shadow(color: theme.accent.opacity(isDragging ? 0.4 : 0), radius: 4)
                        .onHover { hovering in
                            if hovering {
                                NSCursor.pointingHand.push()
                            } else {
                                NSCursor.pop()
                            }
                        }
                        .position(x: cx, y: cy)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    draggingId = pt.id
                                    guard let idx = points.firstIndex(where: { $0.id == pt.id }) else { return }
                                    let inset = pointRadius + 2
                                    let usable = geo.size.height - inset * 2
                                    let newPct = (1 - (value.location.y - inset) / usable) * 100
                                    points[idx].fanPercent = min(max(newPct, 0), 100)
                                    let newTemp = tempMin + (value.location.x / geo.size.width) * (tempMax - tempMin)
                                    points[idx].temperature = min(max(newTemp, 30), 110)
                                }
                                .onEnded { _ in
                                    draggingId = nil
                                }
                        )
                }

                // Tooltip
                if let dragId = draggingId,
                   let pt = points.first(where: { $0.id == dragId }) {
                    let cx = xFor(pt.temperature, in: geo.size)
                    let cy = yFor(pt.fanPercent, in: geo.size)
                    Text(String(format: "%.0f°C | %.0f%%", pt.temperature, pt.fanPercent))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(nsColor: .controlBackgroundColor))
                                .shadow(radius: 2)
                        )
                        .position(x: cx, y: max(cy - 20, 12))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func gridLines(in size: CGSize) -> some View {
        ZStack {
            ForEach([0, 25, 50, 75, 100], id: \.self) { pct in
                let y = size.height * (1 - Double(pct) / 100.0)
                Path { p in
                    p.move(to: CGPoint(x: 0, y: y))
                    p.addLine(to: CGPoint(x: size.width, y: y))
                }
                .stroke(Color.secondary.opacity(pct == 0 ? 0.3 : 0.1), lineWidth: 0.5)

                if pct > 0 {
                    Text("\(pct)%")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary.opacity(0.6))
                        .position(x: 16, y: y)
                }
            }
            ForEach([40, 60, 80, 100], id: \.self) { temp in
                let x = size.width * (Double(temp) - tempMin) / (tempMax - tempMin)
                Path { p in
                    p.move(to: CGPoint(x: x, y: 0))
                    p.addLine(to: CGPoint(x: x, y: size.height))
                }
                .stroke(Color.secondary.opacity(0.1), lineWidth: 0.5)

                Text("\(temp)°")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary.opacity(0.6))
                    .position(x: x, y: size.height - 8)
            }
        }
    }

    private func xFor(_ temp: Double, in size: CGSize) -> CGFloat {
        size.width * (temp - tempMin) / (tempMax - tempMin)
    }

    private func yFor(_ pct: Double, in size: CGSize) -> CGFloat {
        // Inset vertically by pointRadius so dots at 0% and 100% aren't clipped
        let inset = pointRadius + 2
        let usable = size.height - inset * 2
        return inset + usable * (1 - pct / 100.0)
    }
}

// MARK: - Curve Point Row (click temp to edit, click-away to save)

struct CurvePointRow: View {
    @Binding var point: FanCurvePoint
    let accentColor: Color
    let canDelete: Bool
    let onDelete: () -> Void

    @State private var isEditingTemp = false
    @State private var tempEditText = ""
    @FocusState private var tempFieldFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            // Temperature — label or text field
            if isEditingTemp {
                TextField("°C", text: $tempEditText)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospacedDigit())
                    .frame(width: 50)
                    .focused($tempFieldFocused)
                    .onSubmit { commitTempEdit() }
                    .onExitCommand { cancelTempEdit() }
                    .onChange(of: tempFieldFocused) { _, focused in
                        if !focused {
                            commitTempEdit()
                        }
                    }
                    .onAppear {
                        // Auto-focus when entering edit mode
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            tempFieldFocused = true
                        }
                    }
            } else {
                Text(String(format: "%.0f°C", point.temperature))
                    .font(.callout.monospacedDigit())
                    .frame(width: 44, alignment: .trailing)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(Color.secondary.opacity(0.2), lineWidth: 0.5)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        tempEditText = String(format: "%.0f", point.temperature)
                        isEditingTemp = true
                    }
                    .help("Click to edit temperature")
            }

            // Fan percent
            Text(String(format: "%.0f%%", point.fanPercent))
                .font(.callout.monospacedDigit().weight(.medium))
                .foregroundColor(accentColor)
                .frame(width: 36, alignment: .trailing)

            // Slider
            Slider(value: $point.fanPercent, in: 0...100, step: 5)
                .tint(accentColor)
                .controlSize(.small)

            // Delete
            Image(systemName: "xmark.circle.fill")
                .font(.callout)
                .foregroundColor(.secondary.opacity(canDelete ? 0.5 : 0.15))
                .contentShape(Rectangle())
                .onTapGesture {
                    if canDelete { onDelete() }
                }
        }
    }

    private func commitTempEdit() {
        if let val = Double(tempEditText), val >= 20, val <= 120 {
            point.temperature = val
        }
        isEditingTemp = false
    }

    private func cancelTempEdit() {
        isEditingTemp = false
    }
}
