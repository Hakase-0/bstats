import Foundation
import SwiftUI

enum MenuBarDisplayMode: String, Codable {
    case temperature
    case cpuUsage
    case memory
    case network
    case cpuMemory
    case cpuNetwork
    case memoryNetwork
    case cpuMemoryNetwork
    case compact
    case iconOnly
}

enum TemperatureUnit: String, Codable {
    case celsius
    case fahrenheit
}

enum TimeFormat: String, Codable {
    case twelveHour
    case twentyFourHour
}

enum WindSpeedUnit: String, Codable, CaseIterable {
    case kmh, mph, ms, knots

    var displayName: String {
        switch self {
        case .kmh:   return "km/h"
        case .mph:   return "mph"
        case .ms:    return "m/s"
        case .knots: return "kts"
        }
    }

    func format(_ kmh: Double) -> String {
        let v: Double
        switch self {
        case .kmh:   v = kmh
        case .mph:   v = kmh * 0.621371
        case .ms:    v = kmh / 3.6
        case .knots: v = kmh * 0.539957
        }
        return String(format: "%.0f %@", v, displayName)
    }
}

enum PressureUnit: String, Codable, CaseIterable {
    case hPa, mmHg, inHg

    var displayName: String {
        switch self {
        case .hPa:  return "hPa"
        case .mmHg: return "mmHg"
        case .inHg: return "inHg"
        }
    }

    func format(_ hPa: Double) -> String {
        switch self {
        case .hPa:  return String(format: "%.0f hPa", hPa)
        case .mmHg: return String(format: "%.0f mmHg", hPa * 0.750062)
        case .inHg: return String(format: "%.2f inHg", hPa * 0.02953)
        }
    }
}

enum VisibilityUnit: String, Codable, CaseIterable {
    case km, mi

    var displayName: String {
        switch self {
        case .km: return "km"
        case .mi: return "mi"
        }
    }

    func format(_ km: Double) -> String {
        switch self {
        case .km: return String(format: "%.1f km", km)
        case .mi: return String(format: "%.1f mi", km * 0.621371)
        }
    }
}

enum MenuBarTextColor: String, Codable, CaseIterable {
    case system
    case white
    case black
    case blue
    case green
    case orange
    case red
    case purple
    case cyan
    case yellow

    var displayName: String {
        switch self {
        case .system: return "System Default"
        case .white: return "White"
        case .black: return "Black"
        case .blue: return "Blue"
        case .green: return "Green"
        case .orange: return "Orange"
        case .red: return "Red"
        case .purple: return "Purple"
        case .cyan: return "Cyan"
        case .yellow: return "Yellow"
        }
    }

    var nsColor: NSColor {
        switch self {
        case .system: return .labelColor
        case .white: return .white
        case .black: return .black
        case .blue: return .systemBlue
        case .green: return .systemGreen
        case .orange: return .systemOrange
        case .red: return .systemRed
        case .purple: return .systemPurple
        case .cyan: return .systemCyan
        case .yellow: return .systemYellow
        }
    }
}

enum GraphBackground: String, Codable, CaseIterable {
    case defaultBg
    case dark
    case light
    case black
    case navy
    case charcoal
    case transparent

    var displayName: String {
        switch self {
        case .defaultBg: return "Default"
        case .dark: return "Dark Gray"
        case .light: return "Light Gray"
        case .black: return "Black"
        case .navy: return "Navy"
        case .charcoal: return "Charcoal"
        case .transparent: return "Transparent"
        }
    }

    var color: Color {
        switch self {
        case .defaultBg: return Color.gray.opacity(0.1)
        case .dark: return Color(white: 0.15)
        case .light: return Color(white: 0.9)
        case .black: return Color.black
        case .navy: return Color(red: 0.05, green: 0.05, blue: 0.2)
        case .charcoal: return Color(red: 0.15, green: 0.15, blue: 0.15)
        case .transparent: return Color.clear
        }
    }

    var nsColor: NSColor {
        switch self {
        case .defaultBg: return NSColor.gray.withAlphaComponent(0.1)
        case .dark: return NSColor(white: 0.15, alpha: 1)
        case .light: return NSColor(white: 0.9, alpha: 1)
        case .black: return NSColor.black
        case .navy: return NSColor(red: 0.05, green: 0.05, blue: 0.2, alpha: 1)
        case .charcoal: return NSColor(red: 0.15, green: 0.15, blue: 0.15, alpha: 1)
        case .transparent: return NSColor.clear
        }
    }
}

class SettingsManager: ObservableObject {
    init() {
        migrateVisibleTabs()
    }

    /// Tabs the saved visible-tab list already knew about. When a release adds a
    /// default-visible tab, it's inserted for existing users instead of staying hidden
    /// because their saved list predates it.
    @AppStorage("knownTabs") private var knownTabsCSV: String = ""

    private func migrateVisibleTabs() {
        let all = PopoverTab.allCases.map(\.rawValue)
        defer { knownTabsCSV = all.joined(separator: ",") }
        guard !visibleTabsJSON.isEmpty else { return }  // never customized → defaults apply
        // Lists saved before this migration existed knew the original ten tabs
        let known = knownTabsCSV.isEmpty
            ? Set(["overview", "cpu", "memory", "gpu", "network", "mlx", "bluetooth", "weather", "fanControl", "privacy"])
            : Set(knownTabsCSV.split(separator: ",").map(String.init))
        let newTabs = PopoverTab.allCases.filter { $0.defaultVisible && !known.contains($0.rawValue) }
        for tab in newTabs { setTabVisible(tab, visible: true) }
    }

    @AppStorage("closeOnClickOutside") var closeOnClickOutside: Bool = true
    /// Popover size, set by dragging its edges (double-click an edge to reset)
    @AppStorage("popoverWidth") var popoverWidth: Double = SettingsManager.defaultPopoverSize.width
    @AppStorage("popoverHeight") var popoverHeight: Double = SettingsManager.defaultPopoverSize.height
    static let defaultPopoverSize = CGSize(width: 520, height: 580)
    static let minPopoverSize = CGSize(width: 440, height: 400)
    @AppStorage("updateInterval") var updateInterval: TimeInterval = 1.0
    @AppStorage("launchAtLogin") var launchAtLogin: Bool = false
    @AppStorage("showMLXTab") var showMLXTab: Bool = true
    @AppStorage("temperatureUnit") var temperatureUnit: TemperatureUnit = .celsius
    @AppStorage("timeFormat") var timeFormat: TimeFormat = .twentyFourHour
    @AppStorage("menuBarTextColor") var menuBarTextColor: MenuBarTextColor = .system
    @AppStorage("menuBarFontSize") var menuBarFontSize: Double = 0  // 0 = system default
    @AppStorage("menuBarFontName") var menuBarFontName: String = "" // empty = system default
    @AppStorage("graphBackground") var graphBackground: GraphBackground = .defaultBg
    @AppStorage("themePreset") var themePreset: ThemePreset = .purple
    @AppStorage("useSecondaryColors") var useSecondaryColors: Bool = true
    @AppStorage("rgbCycleSpeed") var rgbCycleSpeed: Double = 3.0  // seconds per full cycle

    /// Current hue for RGB cycling mode (0.0–1.0), updated by timer.
    /// NOT @Published — we batch objectWillChange manually to avoid
    /// 30-fps full-tree SwiftUI invalidation.
    var rgbHue: Double = 0.0
    private var rgbTimer: Timer?
    private var rgbFrameCounter: UInt = 0

    // Custom theme hex colors
    @AppStorage("customAccent")    var customAccent: String = "9966FF"
    @AppStorage("customSecondary") var customSecondary: String = "7788FF"
    @AppStorage("customTertiary")  var customTertiary: String = "BB77DD"
    @AppStorage("customWarning")   var customWarning: String = "F2B233"
    @AppStorage("customDanger")    var customDanger: String = "F26666"
    @AppStorage("customMuted")     var customMuted: String = "8080A6"

    /// The active color theme. Use `settings.theme.accent`, etc. in views.
    var theme: ColorTheme {
        if themePreset == .rgb {
            return ColorTheme.rgbTheme(hue: rgbHue)
        }
        if themePreset == .custom {
            return ColorTheme(
                accent:         Color(hex: customAccent),
                secondary:      Color(hex: customSecondary),
                tertiary:       Color(hex: customTertiary),
                success:        Color(hex: customAccent),  // no green — use accent
                warning:        Color(hex: customWarning),
                danger:         Color(hex: customDanger),
                muted:          Color(hex: customMuted),
                backgroundTint: Color(hex: customAccent).opacity(0.04)
            )
        }
        return themePreset.theme
    }

    /// Whether the popover is currently visible. When hidden, RGB timer pauses
    /// because no UI is showing the cycling colors (menu bar uses fixed colors).
    var isPopoverVisibleForRGB: Bool = false {
        didSet {
            guard oldValue != isPopoverVisibleForRGB else { return }
            updateRGBTimer()
        }
    }

    /// Start/stop RGB cycling timer based on current theme and popover visibility.
    func updateRGBTimer() {
        rgbTimer?.invalidate()
        rgbTimer = nil
        rgbFrameCounter = 0
        guard themePreset == .rgb, isPopoverVisibleForRGB else { return }

        // 10 fps is plenty smooth for hue cycling and uses 1/3 the CPU of 30 fps.
        // We advance hue every frame but only fire objectWillChange every 2nd frame
        // (5 Hz UI update) to further reduce SwiftUI diff cost.
        let fps = 10.0
        let interval = 1.0 / fps
        let step = interval / max(rgbCycleSpeed, 0.5)
        rgbTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.rgbHue = fmod(self.rgbHue + step, 1.0)
            self.rgbFrameCounter &+= 1
            // Only tell SwiftUI to redraw every 2nd frame (5 Hz)
            if self.rgbFrameCounter % 2 == 0 {
                self.objectWillChange.send()
            }
        }
        rgbTimer?.tolerance = 0.02  // lets the 10 Hz ticks coalesce with other wakeups
    }

    /// Returns secondary color or accent if secondary colors are disabled.
    var effectiveSecondary: Color {
        useSecondaryColors ? theme.secondary : theme.accent
    }

    /// Returns tertiary color or accent if secondary colors are disabled.
    var effectiveTertiary: Color {
        useSecondaryColors ? theme.tertiary : theme.accent
    }

    // MARK: - Status Colors
    // Icons and bars take the color of the status they show.

    /// Usage percentage. Starts as accent and shifts through
    /// secondary → tertiary → warning → danger as it rises.
    func usageColor(_ pct: Double) -> Color {
        if pct > 90 { return theme.danger }
        if pct > 80 { return theme.warning }
        if pct > 70 { return effectiveTertiary }
        if pct > 50 { return effectiveSecondary }
        return theme.accent
    }

    /// Fan speed as a fraction (0–1) of its maximum.
    func fanColor(_ fraction: Double) -> Color {
        if fraction < 0.5 { return theme.accent }
        if fraction < 0.8 { return effectiveSecondary }
        return theme.danger
    }

    // Menu bar segments — ordered list of widgets to display
    @AppStorage("menuBarSegmentsJSON") private var menuBarSegmentsJSON: String = ""

    /// Decoded cache keyed by raw JSON — read on every menu bar update
    private var segmentsCache: (json: String, segments: [MenuBarSegment])?

    var menuBarSegments: [MenuBarSegment] {
        get {
            if let c = segmentsCache, c.json == menuBarSegmentsJSON { return c.segments }
            var segments = Self.defaultSegments
            if let data = menuBarSegmentsJSON.data(using: .utf8),
               let decoded = try? JSONDecoder().decode([MenuBarSegment].self, from: data),
               !decoded.isEmpty {
                segments = decoded
            }
            segmentsCache = (menuBarSegmentsJSON, segments)
            return segments
        }
        set {
            if let data = try? JSONEncoder().encode(newValue),
               let json = String(data: data, encoding: .utf8) {
                menuBarSegmentsJSON = json
                objectWillChange.send()
            }
        }
    }

    static let defaultSegments: [MenuBarSegment] = [
        MenuBarSegment(widgetType: .cpu, showSparkline: true)
    ]

    // MARK: - Element Order

    /// A tab's elements in the user's chosen order, hidden ones included.
    func elementOrder<Element: TabElement>(_ type: Element.Type) -> [Element] {
        Element.order(from: UserDefaults.standard.string(forKey: Element.orderKey) ?? "")
    }

    func setElementOrder<Element: TabElement>(_ order: [Element]) {
        objectWillChange.send()
        UserDefaults.standard.set(order.map(\.rawValue).joined(separator: ","), forKey: Element.orderKey)
    }

    // MARK: - Overview Widget Visibility
    // Bars (progress bars with labels)
    @AppStorage("showCPUBar") var showCPUBar: Bool = true
    @AppStorage("showGPUBar") var showGPUBar: Bool = true
    @AppStorage("showMemoryBar") var showMemoryBar: Bool = true
    @AppStorage("showDiskBar") var showDiskBar: Bool = true
    @AppStorage("showBatteryBar") var showBatteryBar: Bool = true
    @AppStorage("showFans") var showFans: Bool = true

    // Graphs (sparkline histories)
    @AppStorage("showCPUGraph") var showCPUGraph: Bool = true
    @AppStorage("showGPUGraph") var showGPUGraph: Bool = false
    @AppStorage("showMemoryGraph") var showMemoryGraph: Bool = false
    @AppStorage("showNetworkGraph") var showNetworkGraph: Bool = false

    // Other sections
    @AppStorage("showWeather") var showWeather: Bool = true
    @AppStorage("showThermalPressure") var showThermalPressure: Bool = true
    @AppStorage("showMLXIndicator") var showMLXIndicator: Bool = true

    // MARK: - Tab Visibility
    @AppStorage("visibleTabsJSON") var visibleTabsJSON: String = ""

    func isTabVisible(_ tab: PopoverTab) -> Bool {
        let visible = loadVisibleTabs()
        return visible.contains(tab)
    }

    /// Visible tabs in the user's chosen order.
    var orderedVisibleTabs: [PopoverTab] { loadVisibleTabs() }

    func setTabVisible(_ tab: PopoverTab, visible: Bool) {
        var tabs = loadVisibleTabs()
        if visible {
            if !tabs.contains(tab) { tabs.append(tab) }
        } else {
            tabs.removeAll { $0 == tab }
        }
        saveVisibleTabs(tabs)
    }

    /// Put `tab` at `index` among the other visible tabs, showing it if it was hidden.
    func placeTab(_ tab: PopoverTab, at index: Int) {
        let current = loadVisibleTabs()
        var tabs = current.filter { $0 != tab }
        tabs.insert(tab, at: min(max(index, 0), tabs.count))
        if tabs != current { saveVisibleTabs(tabs) }
    }

    /// Decoded-tab cache keyed by the raw JSON. Tab buttons ask isTabVisible for
    /// every tab on every popover render — decoding JSON each time was ~100
    /// decodes per refresh.
    private var visibleTabsCache: (json: String, tabs: [PopoverTab])?

    private func loadVisibleTabs() -> [PopoverTab] {
        if let c = visibleTabsCache, c.json == visibleTabsJSON { return c.tabs }
        let tabs = decodeVisibleTabs()
        visibleTabsCache = (visibleTabsJSON, tabs)
        return tabs
    }

    private func decodeVisibleTabs() -> [PopoverTab] {
        guard let data = visibleTabsJSON.data(using: .utf8),
              let tabs = try? JSONDecoder().decode([PopoverTab].self, from: data),
              !tabs.isEmpty else {
            // Default: all tabs with defaultVisible = true
            return PopoverTab.allCases.filter { $0.defaultVisible }
        }
        var seen = Set<PopoverTab>()
        return tabs.filter { seen.insert($0).inserted }
    }

    private func saveVisibleTabs(_ tabs: [PopoverTab]) {
        if let data = try? JSONEncoder().encode(tabs),
           let json = String(data: data, encoding: .utf8) {
            visibleTabsJSON = json
            objectWillChange.send()
        }
    }

    // Weather settings
    @AppStorage("weatherCity") var weatherCity: String = ""
    @AppStorage("showFeelsLike") var showFeelsLike: Bool = true
    @AppStorage("showUVIndex") var showUVIndex: Bool = true
    @AppStorage("showVisibility") var showVisibility: Bool = true
    @AppStorage("showPressure") var showPressure: Bool = true
    @AppStorage("showDewPoint") var showDewPoint: Bool = true
    @AppStorage("showSunriseSunset") var showSunriseSunset: Bool = true
    @AppStorage("showHourlyForecast") var showHourlyForecast: Bool = true
    @AppStorage("showDailyForecast") var showDailyForecast: Bool = true
    @AppStorage("windSpeedUnit") var windSpeedUnit: WindSpeedUnit = .kmh
    @AppStorage("pressureUnit") var pressureUnit: PressureUnit = .hPa
    @AppStorage("visibilityUnit") var visibilityUnit: VisibilityUnit = .km

    // Alert thresholds
    @AppStorage("cpuTempAlertEnabled") var cpuTempAlertEnabled: Bool = false
    @AppStorage("cpuTempThreshold") var cpuTempThreshold: Double = 90.0
    @AppStorage("memoryAlertEnabled") var memoryAlertEnabled: Bool = false
    @AppStorage("memoryThreshold") var memoryThreshold: Double = 85.0
    @AppStorage("gpuAlertEnabled") var gpuAlertEnabled: Bool = false
    @AppStorage("gpuThreshold") var gpuThreshold: Double = 90.0

    var timeFormatter: DateFormatter {
        switch timeFormat {
        case .twelveHour: return CachedDateFormatter.formatter("h:mm:ss a")
        case .twentyFourHour: return CachedDateFormatter.formatter("HH:mm:ss")
        }
    }

    var menuBarFont: NSFont {
        let size = menuBarFontSize > 0
            ? CGFloat(menuBarFontSize)
            : NSFont.systemFontSize(for: .small)

        if !menuBarFontName.isEmpty, let font = NSFont(name: menuBarFontName, size: size) {
            return font
        }
        // SF Mono isn't installed under a loadable name; it's the system monospaced font
        if menuBarFontName == Self.sfMonoName {
            return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        return NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
    }

    static let sfMonoName = "SFMono-Regular"

    /// Menu bar font choices: (PostScript name, display name). Empty = system default.
    static let menuBarFontOptions: [(name: String, label: String)] = [
        ("", "System Default"),
        (sfMonoName, "SF Mono"),
        ("Menlo", "Menlo"),
        ("Monaco", "Monaco"),
        ("Courier New", "Courier New"),
        ("HelveticaNeue", "Helvetica Neue"),
        ("AvenirNext-Regular", "Avenir Next"),
        ("Futura-Medium", "Futura"),
    ]

    /// SwiftUI font for previewing a menu bar font choice in its own typeface.
    static func previewFont(_ name: String, size: CGFloat) -> Font {
        if name.isEmpty { return .system(size: size) }
        if NSFont(name: name, size: size) != nil { return .custom(name, size: size) }
        if name == sfMonoName { return .system(size: size, design: .monospaced) }
        return .system(size: size)
    }

    /// Whether the status bar needs image-based rendering (custom color, font, or size)
    var menuBarNeedsImageRendering: Bool {
        menuBarTextColor != .system || menuBarFontSize > 0 || !menuBarFontName.isEmpty
    }

    func formatTemp(_ celsius: Double) -> String {
        switch temperatureUnit {
        case .celsius:
            return "\(Self.wholeDegrees(celsius))°C"
        case .fahrenheit:
            return "\(Self.wholeDegrees(celsius * 9.0 / 5.0 + 32.0))°F"
        }
    }

    /// Round to whole degrees as an Int, so values like -0.3 show as "0", not "-0"
    /// (`String(format: "%.0f")` keeps the sign of negative zero).
    static func wholeDegrees(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(value.rounded())  // .toNearestOrAwayFromZero, same as %.0f
    }
}

