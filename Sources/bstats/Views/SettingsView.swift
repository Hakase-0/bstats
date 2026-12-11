import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var settings: SettingsManager
    @ObservedObject private var updateManager = UpdateManager.shared

    private enum SettingsTab: String, CaseIterable {
        case overview, menuBar, general, weather, alerts, fanControl, updates

        var label: String {
            switch self {
            case .overview:    return "Overview"
            case .menuBar:     return "Menu Bar"
            case .general:     return "General"
            case .weather:     return "Weather"
            case .alerts:      return "Alerts"
            case .fanControl:  return "Fan Control"
            case .updates:     return "Updates"
            }
        }

        var icon: String {
            switch self {
            case .overview:    return "gauge.with.dots.needle.67percent"
            case .menuBar:     return "menubar.rectangle"
            case .general:     return "gear"
            case .weather:     return "cloud.sun.fill"
            case .alerts:      return "bell"
            case .fanControl:  return "fan"
            case .updates:     return "arrow.triangle.2.circlepath"
            }
        }
    }

    @State private var selectedSettingsTab: SettingsTab = .overview

    var body: some View {
        VStack(spacing: 0) {
            // Custom themed tab bar
            HStack(spacing: 2) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    let isSelected = selectedSettingsTab == tab
                    Button {
                        selectedSettingsTab = tab
                    } label: {
                        Text(tab.label)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .foregroundColor(isSelected ? .white : Color(white: 0.6))
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(isSelected ? settings.theme.accent.opacity(0.55) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)

            Divider()

            // Tab content
            Group {
                switch selectedSettingsTab {
                case .overview:    overviewTab
                case .menuBar:     menuBarTab
                case .general:     generalTab
                case .weather:     weatherSettingsTab
                case .alerts:      alertsTab
                case .fanControl:  fanControlTab
                case .updates:     updatesTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accentColor(settings.theme.accent)
        .frame(width: 620, height: 620)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Text("bstats v\(AppInfo.version)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary.opacity(0.6))
                .frame(maxWidth: .infinity, minHeight: 20)
                .padding(.vertical, 6)
        }
    }

    // MARK: - Overview Widgets

    private var overviewTab: some View {
        ScrollView {
            VStack(spacing: 0) {
                // Tab visibility — active bar + available pool
                settingsSection("Visible Tabs") {
                    VStack(alignment: .leading, spacing: 10) {
                        tabActiveBar
                        tabAvailablePool
                    }
                }

                settingsSection("Status Bars") {
                    toggleRow("CPU", icon: "cpu", isOn: $settings.showCPUBar)
                    Divider()
                    toggleRow("GPU", icon: "rectangle.3.group", isOn: $settings.showGPUBar)
                    Divider()
                    toggleRow("Memory", icon: "memorychip", isOn: $settings.showMemoryBar)
                    Divider()
                    toggleRow("Disk", icon: "internaldrive", isOn: $settings.showDiskBar)
                    Divider()
                    toggleRow("Battery", icon: "battery.75", isOn: $settings.showBatteryBar)
                    Divider()
                    toggleRow("Fans", icon: "fan", isOn: $settings.showFans)
                }

                settingsSection("Graphs") {
                    toggleRow("CPU History", icon: "chart.xyaxis.line", isOn: $settings.showCPUGraph)
                    Divider()
                    toggleRow("GPU History", icon: "chart.xyaxis.line", isOn: $settings.showGPUGraph)
                    Divider()
                    toggleRow("Memory History", icon: "chart.xyaxis.line", isOn: $settings.showMemoryGraph)
                    Divider()
                    toggleRow("Network History", icon: "chart.xyaxis.line", isOn: $settings.showNetworkGraph)
                }

                settingsSection("Other") {
                    toggleRow("Weather", icon: "cloud.sun.fill", isOn: $settings.showWeather)
                    Divider()
                    toggleRow("Thermal Pressure", icon: "thermometer.high", isOn: $settings.showThermalPressure)
                    Divider()
                    toggleRow("MLX Indicator", icon: "point.3.connected.trianglepath.dotted", isOn: $settings.showMLXIndicator)
                }
            }
            .padding()
        }
    }

    // MARK: - Tab Active Bar

    private var visibleTabs: [PopoverTab] {
        settings.orderedVisibleTabs
    }

    private var hiddenTabs: [PopoverTab] {
        PopoverTab.allCases.filter { !settings.isTabVisible($0) }
    }

    /// Tab being dragged in the Visible Tabs editor.
    @State private var draggingTab: PopoverTab?

    private var tabActiveBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Active")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if visibleTabs.isEmpty {
                        Text("Click below to add tabs")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 8)
                    }
                    ForEach(visibleTabs) { tab in
                        TabPillView(tab: tab, isActive: true, theme: settings.theme) {
                            if visibleTabs.count > 1 {
                                settings.setTabVisible(tab, visible: false)
                            }
                        }
                        .opacity(draggingTab == tab ? 0.4 : 1)
                        .onDrag {
                            draggingTab = tab
                            return NSItemProvider(object: tab.rawValue as NSString)
                        }
                        .onDrop(of: [.text], delegate: TabReorderDropDelegate(
                            target: tab, settings: settings, dragging: $draggingTab))
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Dropping on empty space: a hidden tab is added at the end
                .onDrop(of: [.text], delegate: TabAreaDropDelegate(
                    showsTabs: true, settings: settings, dragging: $draggingTab))
            }
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(.bar)
                    .shadow(color: .black.opacity(0.08), radius: 2)
            )
        }
    }

    private var tabAvailablePool: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Available")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondary)

            let columns = [GridItem(.adaptive(minimum: 80), spacing: 6)]
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(hiddenTabs) { tab in
                    TabPillView(tab: tab, isActive: false, theme: settings.theme) {
                        settings.setTabVisible(tab, visible: true)
                    }
                    .onDrag {
                        draggingTab = tab
                        return NSItemProvider(object: tab.rawValue as NSString)
                    }
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, minHeight: 32)
            // Dropping an active tab here hides it
            .onDrop(of: [.text], delegate: TabAreaDropDelegate(
                showsTabs: false, settings: settings, dragging: $draggingTab))
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.05))
                    .strokeBorder(Color.secondary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4]))
            )
        }
    }

    /// A themed segmented picker that uses the accent color instead of system blue.
    private func themedSegment<T: Hashable>(_ selection: Binding<T>, options: [(T, String)]) -> some View {
        HStack(spacing: 1) {
            ForEach(options, id: \.0) { value, label in
                let isSelected = selection.wrappedValue == value
                Button {
                    selection.wrappedValue = value
                } label: {
                    Text(label)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundColor(isSelected ? .white : Color(white: 0.6))
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(isSelected ? settings.theme.accent.opacity(0.55) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.secondary.opacity(0.12))
        )
    }

    private func toggleRow(_ label: String, icon: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Image(systemName: icon)
                .foregroundColor(settings.theme.accent)
                .frame(width: 20)
            Text(label)
                .font(.body)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(settings.theme.accent)
                .accentColor(settings.theme.accent)
        }
        .accentColor(settings.theme.accent)
        .padding(.vertical, 4)
    }

    // MARK: - Custom Theme Editor

    private var customThemeEditor: some View {
        VStack(spacing: 6) {
            customColorRow("Accent", hex: $settings.customAccent)
            Divider()
            customColorRow("Secondary", hex: $settings.customSecondary)
            Divider()
            customColorRow("Tertiary", hex: $settings.customTertiary)
            Divider()
            customColorRow("Warning", hex: $settings.customWarning)
            Divider()
            customColorRow("Danger", hex: $settings.customDanger)
            Divider()
            customColorRow("Muted", hex: $settings.customMuted)
        }
    }

    private func customColorRow(_ label: String, hex: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .frame(width: 60, alignment: .leading)

            // Hex input
            HStack(spacing: 2) {
                Text("#")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                TextField("", text: hex)
                    .font(.system(size: 11, design: .monospaced))
                    .textFieldStyle(.plain)
                    .frame(width: 60)
                    .onChange(of: hex.wrappedValue) { _, newVal in
                        let clean = newVal.filter { "0123456789ABCDEFabcdef".contains($0) }
                        if clean != newVal { hex.wrappedValue = clean }
                        if clean.count > 6 { hex.wrappedValue = String(clean.prefix(6)) }
                    }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.secondary.opacity(0.08))
            )

            Spacer()

            RoundedRectangle(cornerRadius: 3)
                .fill(Color(hex: hex.wrappedValue))
                .frame(width: 40, height: 14)
        }
    }

    // MARK: - Menu Bar

    private var menuBarTab: some View {
        VStack {
            MenuBarConfiguratorView()
                .padding()
            Spacer()
        }
    }

    // MARK: - General

    private let controlWidth: CGFloat = 180

    private var generalTab: some View {
        ScrollView {
            VStack(spacing: 0) {
                settingsSection("Behavior") {
                    settingsRow("Update Interval") {
                        ThemedDropdown(selection: $settings.updateInterval, options: [1.0, 2.0, 5.0, 10.0],
                                       accent: settings.theme.accent) { v in
                            Text(v == 1 ? "1 second" : "\(Int(v)) seconds")
                        }

                    }

                    Divider()

                    settingsRow("Launch at Login") {
                        Toggle("", isOn: $settings.launchAtLogin)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(settings.theme.accent)
                            .controlSize(.small)
                            .onChange(of: settings.launchAtLogin) { _, newValue in
                                configureLaunchAtLogin(newValue)
                            }
                    }

                    Divider()

                    settingsRow("Show MLX Tab") {
                        Toggle("", isOn: $settings.showMLXTab)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(settings.theme.accent)
                            .controlSize(.small)
                    }

                    Divider()

                    settingsRow("Close on Click Outside") {
                        Toggle("", isOn: $settings.closeOnClickOutside)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(settings.theme.accent)
                            .controlSize(.small)
                    }
                }

                settingsSection("Units") {
                    settingsRow("Temperature") {
                        themedSegment($settings.temperatureUnit, options: [
                            (.celsius, "°C"), (.fahrenheit, "°F")
                        ])
                    }

                    Divider()

                    settingsRow("Time Format") {
                        themedSegment($settings.timeFormat, options: [
                            (.twelveHour, "12-hour"), (.twentyFourHour, "24-hour")
                        ])
                    }
                }

                settingsSection("Color Theme") {
                    settingsRow("Theme") {
                        ThemedDropdown(selection: $settings.themePreset, options: ThemePreset.allCases,
                                       accent: settings.theme.accent) { preset in
                            HStack(spacing: 6) {
                                if preset == .rgb {
                                    // Rainbow swatch
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(AngularGradient(
                                            colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                                            center: .center))
                                        .frame(width: 8, height: 8)
                                } else {
                                    Circle()
                                        .fill(preset.theme.accent)
                                        .frame(width: 8, height: 8)
                                }
                                Text(preset.displayName)
                            }
                        }
                        .onChange(of: settings.themePreset) { _, _ in
                            settings.updateRGBTimer()
                        }
                    }

                    Divider()

                    if settings.themePreset == .rgb {
                        // Live cycling preview bar
                        HStack(spacing: 6) {
                            Text("Preview")
                                .font(.body)
                            Spacer()
                            ForEach(0..<6, id: \.self) { i in
                                let hueOffset = Double(i) * 0.08
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color(hue: fmod(settings.rgbHue + hueOffset, 1.0),
                                                saturation: 0.75, brightness: 0.95))
                                    .frame(width: 22, height: 14)
                            }
                        }
                        .padding(.vertical, 4)

                        HStack(spacing: 10) {
                            Slider(value: $settings.rgbCycleSpeed, in: 1...120, step: 1)
                                .tint(settings.theme.accent)
                                .onChange(of: settings.rgbCycleSpeed) { _, _ in
                                    settings.updateRGBTimer()
                                }

                            HStack(spacing: 2) {
                                TextField("", value: $settings.rgbCycleSpeed, formatter: {
                                    let f = NumberFormatter()
                                    f.numberStyle = .decimal
                                    f.minimumFractionDigits = 0
                                    f.maximumFractionDigits = 0
                                    f.minimum = 1
                                    f.maximum = 120
                                    return f
                                }())
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(width: 42)
                                .multilineTextAlignment(.trailing)
                                .onSubmit { settings.updateRGBTimer() }

                                Text("s")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                        }
                    } else if settings.themePreset == .custom {
                        // Editable color swatches for custom theme
                        customThemeEditor
                    } else {
                        // Live preview swatch (read-only)
                        HStack(spacing: 6) {
                            Text("Preview")
                                .font(.body)
                            Spacer()
                            ForEach(["accent", "secondary", "tertiary", "warning", "danger", "muted"], id: \.self) { name in
                                let color: Color = {
                                    switch name {
                                    case "accent":    return settings.theme.accent
                                    case "secondary": return settings.theme.secondary
                                    case "tertiary":  return settings.theme.tertiary
                                    case "warning":   return settings.theme.warning
                                    case "danger":    return settings.theme.danger
                                    case "muted":     return settings.theme.muted
                                    default:          return .gray
                                    }
                                }()
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(color)
                                    .frame(width: 22, height: 14)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    Divider()

                    Toggle(isOn: $settings.useSecondaryColors) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Use secondary & tertiary colors")
                                .font(.body)
                            Text("When off, all colored elements use the primary accent color")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                    }
                    .tint(settings.theme.accent)
                }

                settingsSection("Menu Bar Appearance") {
                    settingsRow("Text Color") {
                        ThemedDropdown(selection: $settings.menuBarTextColor, options: MenuBarTextColor.allCases,
                                       accent: settings.theme.accent) { color in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Color(nsColor: color.nsColor))
                                    .frame(width: 8, height: 8)
                                Text(color.displayName)
                            }
                        }

                    }

                    Divider()

                    settingsRow("Font") {
                        ThemedDropdown(selection: $settings.menuBarFontName,
                                       options: SettingsManager.menuBarFontOptions.map(\.name),
                                       accent: settings.theme.accent) { name in
                            Text(SettingsManager.menuBarFontOptions.first { $0.name == name }?.label ?? name)
                                .font(SettingsManager.previewFont(name, size: 13))
                        }

                    }

                    Divider()

                    settingsRow("Font Size") {
                        ThemedDropdown(selection: $settings.menuBarFontSize,
                                       options: [0.0, 9, 10, 11, 12, 13, 14],
                                       accent: settings.theme.accent) { size in
                            Text(size == 0 ? "Default" : "\(Int(size)) pt")
                        }

                    }

                    Divider()

                    settingsRow("Graph Background") {
                        ThemedDropdown(selection: $settings.graphBackground, options: GraphBackground.allCases,
                                       accent: settings.theme.accent) { bg in
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(bg.color)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 2)
                                            .stroke(Color.secondary.opacity(0.3), lineWidth: 0.5)
                                    )
                                    .frame(width: 14, height: 10)
                                Text(bg.displayName)
                            }
                        }

                    }
                }

            }
            .padding()
        }
    }

    // MARK: - Weather Settings

    private var weatherSettingsTab: some View {
        ScrollView {
            VStack(spacing: 0) {
                settingsSection("Location") {
                    CitySearchField()
                }

                settingsSection("Units") {
                    settingsRow("Temperature") {
                        themedSegment($settings.temperatureUnit, options: [
                            (.celsius, "°C"), (.fahrenheit, "°F")
                        ])
                    }

                    Divider()

                    settingsRow("Wind Speed") {
                        themedSegment($settings.windSpeedUnit, options:
                            WindSpeedUnit.allCases.map { ($0, $0.displayName) }
                        )
                    }

                    Divider()

                    settingsRow("Pressure") {
                        themedSegment($settings.pressureUnit, options:
                            PressureUnit.allCases.map { ($0, $0.displayName) }
                        )
                    }

                    Divider()

                    settingsRow("Visibility") {
                        themedSegment($settings.visibilityUnit, options:
                            VisibilityUnit.allCases.map { ($0, $0.displayName) }
                        )
                    }
                }

                settingsSection("Overview Display") {
                    toggleRow("Feels Like", icon: "thermometer.variable", isOn: $settings.showFeelsLike)
                    Divider()
                    toggleRow("UV Index", icon: "sun.max.fill", isOn: $settings.showUVIndex)
                    Divider()
                    toggleRow("Visibility", icon: "eye", isOn: $settings.showVisibility)
                    Divider()
                    toggleRow("Pressure", icon: "gauge.with.needle", isOn: $settings.showPressure)
                    Divider()
                    toggleRow("Dew Point", icon: "drop", isOn: $settings.showDewPoint)
                    Divider()
                    toggleRow("Sunrise / Sunset", icon: "sunrise", isOn: $settings.showSunriseSunset)
                }

                settingsSection("Weather Tab") {
                    toggleRow("Hourly Forecast", icon: "clock", isOn: $settings.showHourlyForecast)
                    Divider()
                    toggleRow("Daily Forecast", icon: "calendar", isOn: $settings.showDailyForecast)
                }
            }
            .padding()
        }
    }

    // MARK: - Alerts

    private var alertsTab: some View {
        ScrollView {
            VStack(spacing: 0) {
                settingsSection("CPU Temperature") {
                    settingsRow("Enable Alert") {
                        Toggle("", isOn: $settings.cpuTempAlertEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(settings.theme.accent)
                            .controlSize(.small)
                    }
                    if settings.cpuTempAlertEnabled {
                        Divider()
                        settingsRow("Threshold: \(Int(settings.cpuTempThreshold))°C") {
                            Slider(value: $settings.cpuTempThreshold, in: 60...105, step: 5)
                                .tint(settings.theme.accent)
                        }
                    }
                }

                settingsSection("Memory Pressure") {
                    settingsRow("Enable Alert") {
                        Toggle("", isOn: $settings.memoryAlertEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(settings.theme.accent)
                            .controlSize(.small)
                    }
                    if settings.memoryAlertEnabled {
                        Divider()
                        settingsRow("Threshold: \(Int(settings.memoryThreshold))%") {
                            Slider(value: $settings.memoryThreshold, in: 50...95, step: 5)
                                .tint(settings.theme.accent)
                        }
                    }
                }

                settingsSection("GPU Usage") {
                    settingsRow("Enable Alert") {
                        Toggle("", isOn: $settings.gpuAlertEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(settings.theme.accent)
                            .controlSize(.small)
                    }
                    if settings.gpuAlertEnabled {
                        Divider()
                        settingsRow("Threshold: \(Int(settings.gpuThreshold))%") {
                            Slider(value: $settings.gpuThreshold, in: 50...100, step: 5)
                                .tint(settings.theme.accent)
        
                        }
                    }
                }
            }
            .padding()
        }
    }

    // MARK: - Fan Control

    private var fanControlTab: some View {
        ScrollView {
            FanControlView()
                .padding()
        }
    }

    // MARK: - Updates

    private var updatesTab: some View {
        VStack(spacing: 20) {
            Spacer()

            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 40))
                .foregroundColor(.secondary)

            Text("Current version: \(updateManager.currentVersion)")
                .font(.title3)

            if let latest = updateManager.latestVersion {
                if updateManager.updateAvailable {
                    Text("Version \(latest) is available!")
                        .font(.headline)
                        .foregroundColor(settings.theme.accent)
                } else {
                    Text("You're up to date.")
                        .font(.headline)
                        .foregroundColor(.secondary)
                }
            }

            if let error = updateManager.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundColor(settings.theme.danger)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }

            if updateManager.isDownloading {
                VStack(spacing: 8) {
                    UsageBar(percent: updateManager.downloadProgress * 100, color: settings.theme.accent)
                        .frame(width: 200)
                    Text("Downloading update…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else if updateManager.updateAvailable {
                Button("Update Now") {
                    updateManager.downloadAndInstall()
                }
                .buttonStyle(.borderedProminent)
            }

            Button(updateManager.isChecking ? "Checking…" : "Check for Updates") {
                updateManager.checkForUpdates()
            }
            .disabled(updateManager.isChecking || updateManager.isDownloading)

            Spacer()
        }
        .frame(maxWidth: .infinity)
        .onAppear {
            updateManager.checkForUpdates()
        }
    }

    // MARK: - Reusable Settings Layout

    private func settingsSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.caption.bold())
                .foregroundColor(.secondary)
                .padding(.bottom, 4)

            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(.bottom, 16)
    }

    private func settingsRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(label)
                .font(.body)
                .lineLimit(1)
            Spacer()
            content()
                .frame(width: controlWidth, alignment: .trailing)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Launch at Login

    private func configureLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            print("Failed to \(enabled ? "enable" : "disable") launch at login: \(error)")
        }
    }
}

// MARK: - Tab Pill (used in Overview settings)

struct TabPillView: View {
    let tab: PopoverTab
    let isActive: Bool
    let theme: ColorTheme
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 3) {
            if tab == .overview {
                Text("監")
                    .font(.custom("HiraMinProN-W6", size: 11))
                    .foregroundColor(theme.accent)
            } else if tab.usesBluetooth {
                BluetoothIconView(size: 10, color: theme.accent)
            } else {
                Image(systemName: tab.iconName)
                    .font(.system(size: 9))
                    .foregroundColor(theme.accent)
            }

            Text(tab.label)
                .font(.system(size: 10, weight: .medium))

        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(hovering
                      ? (isActive ? Color.red.opacity(0.1) : theme.accent.opacity(0.15))
                      : (isActive ? Color.clear : Color.secondary.opacity(0.08)))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { hovering = $0 }
        .help(isActive ? "Click to remove · drag to reorder" : "Click or drag up to add")
    }
}

// MARK: - Tab Drag & Drop

/// Drop onto an active tab pill: the dragged tab takes its slot. Active tabs move
/// live as the pointer passes over others; a hidden tab is inserted on drop.
private struct TabReorderDropDelegate: DropDelegate {
    let target: PopoverTab
    let settings: SettingsManager
    @Binding var dragging: PopoverTab?

    func dropEntered(info: DropInfo) {
        guard let tab = dragging, tab != target, settings.isTabVisible(tab) else { return }
        withAnimation(.easeInOut(duration: 0.15)) { settings.moveTab(tab, to: target) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        defer { dragging = nil }
        guard let tab = dragging else { return false }
        if !settings.isTabVisible(tab) { settings.moveTab(tab, to: target) }
        return true
    }
}

/// Drop onto the Active bar's empty space (adds a hidden tab at the end) or onto
/// the Available pool (hides an active tab, keeping at least one).
private struct TabAreaDropDelegate: DropDelegate {
    let showsTabs: Bool
    let settings: SettingsManager
    @Binding var dragging: PopoverTab?

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        defer { dragging = nil }
        guard let tab = dragging else { return false }
        let visible = settings.isTabVisible(tab)
        if showsTabs, !visible {
            settings.setTabVisible(tab, visible: true)
        } else if !showsTabs, visible, settings.orderedVisibleTabs.count > 1 {
            settings.setTabVisible(tab, visible: false)
        }
        return true
    }
}

// MARK: - Dropdown

/// Settings dropdown: a dark rounded button showing the current choice, opening a
/// list where each choice is drawn by `label` — so swatches and font previews show.
/// A standard Picker draws its items through NSMenu, which drops per-item fonts.
struct ThemedDropdown<Value: Hashable, Label: View>: View {
    @Binding var selection: Value
    let options: [Value]
    let accent: Color
    @ViewBuilder let label: (Value) -> Label
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                label(selection)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.12)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(options, id: \.self) { option in
                    DropdownRow(isSelected: option == selection, accent: accent) {
                        selection = option
                        open = false
                    } content: {
                        label(option)
                    }
                }
            }
            .padding(6)
            .frame(minWidth: 180)
        }
    }
}

private struct DropdownRow<Content: View>: View {
    let isSelected: Bool
    let accent: Color
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                content()
                Spacer(minLength: 12)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(accent)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(hovering ? accent.opacity(0.15) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

