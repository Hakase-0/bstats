import SwiftUI

/// All possible tabs in the main popover, with consistent icons and labels.
enum PopoverTab: String, CaseIterable, Codable, Identifiable {
    case overview, cpu, memory, gpu, power, network, mlx, bluetooth, weather, fanControl, privacy

    var id: String { rawValue }

    var label: String {
        switch self {
        case .overview:    return "Overview"
        case .cpu:         return "CPU"
        case .memory:      return "Mem"
        case .gpu:         return "GPU"
        case .power:       return "Power"
        case .network:     return "Net"
        case .mlx:         return "MLX"
        case .bluetooth:   return "BT"
        case .weather:     return "Weather"
        case .fanControl:  return "Fans"
        case .privacy:     return "Privacy"
        }
    }

    /// The SF Symbol name used everywhere for this tab.
    /// Bluetooth returns "" since it uses a custom shape.
    var iconName: String {
        switch self {
        case .overview:    return "house"
        case .cpu:         return "cpu"
        case .memory:      return "memorychip"
        case .gpu:         return "rectangle.3.group"
        case .power:       return "bolt.fill"
        case .network:     return "network"
        case .mlx:         return "point.3.connected.trianglepath.dotted"
        case .bluetooth:   return ""
        case .weather:     return "cloud.sun.fill"
        case .fanControl:  return "fan"
        case .privacy:     return "lock.shield"
        }
    }

    /// The icon for this tab right now: Weather follows the current conditions and
    /// Fans fills in while any fan is spinning.
    func iconName(weather: WeatherData, fansRunning: Bool = false) -> String {
        switch self {
        case .weather where !weather.conditionIcon.isEmpty: return weather.conditionIcon
        case .fanControl where fansRunning: return "fan.fill"
        default: return iconName
        }
    }

    var usesBluetooth: Bool { self == .bluetooth }

    /// Default visibility for new installs
    var defaultVisible: Bool {
        switch self {
        case .fanControl: return false  // opt-in
        case .privacy: return false     // opt-in
        default: return true
        }
    }
}

struct MainPopoverView: View {
    /// Not observed here: only PopoverTabContent re-renders on each poll, so the
    /// tab bar, footer and chrome stay untouched while data streams in.
    let aggregator: MonitorAggregator
    @State private var popoverVisible = false
    @State private var fansRunning = false
    @ObservedObject var weatherService: WeatherService
    @EnvironmentObject var settings: SettingsManager
    @State private var selectedTab: PopoverTab = .overview

    /// Visible tabs, respecting user settings
    private var visibleTabs: [PopoverTab] {
        settings.orderedVisibleTabs
    }

    private func iconName(for tab: PopoverTab) -> String {
        tab.iconName(weather: weatherService.weather, fansRunning: fansRunning)
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()

            PopoverTabContent(aggregator: aggregator, selectedTab: selectedTab, popoverVisible: popoverVisible)

            Divider()
            footerView
        }
        .accentColor(settings.theme.accent)
        .preferredColorScheme(.dark)
        .frame(width: settings.popoverWidth, height: settings.popoverHeight)
        .overlay(PopoverResizeHandles())
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.92))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(settings.theme.accent.opacity(0.25), lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .onReceive(aggregator.$isPopoverVisible.removeDuplicates()) { popoverVisible = $0 }
        // Reduced to one Bool, so the tab bar only redraws when the fans start or stop
        .onReceive(aggregator.$latestSnapshot
            .map { $0.fanSpeeds.contains { $0.currentRPM > 0 } }
            .removeDuplicates()) { fansRunning = $0 }
        .onReceive(NotificationCenter.default.publisher(for: .selectPopoverTab)) { note in
            if let raw = note.object as? String, let tab = PopoverTab(rawValue: raw),
               visibleTabs.contains(tab) {
                selectedTab = tab
            }
        }
        .onChange(of: selectedTab, initial: true) { _, tab in
            // Let the aggregator skip work for tabs that aren't on screen
            aggregator.setActiveTab(tab)
            FanController.shared.isDisplayActive = tab == .fanControl && popoverVisible
        }
        .onChange(of: popoverVisible) { _, visible in
            FanController.shared.isDisplayActive = selectedTab == .fanControl && visible
        }
        .onChange(of: settings.visibleTabsJSON) { _, _ in
            // If the selected tab was hidden, jump to overview
            if !visibleTabs.contains(selectedTab) {
                selectedTab = visibleTabs.first ?? .overview
            }
        }
    }

    // MARK: - Tab Bar

    @ViewBuilder
    private func tabIcon(for tab: PopoverTab, isSelected: Bool) -> some View {
        if tab.usesBluetooth {
            BluetoothIconView(
                size: 12,
                color: isSelected ? settings.theme.accent : .secondary
            )
        } else {
            Image(systemName: iconName(for: tab))
                .font(.system(size: 12))
        }
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(visibleTabs) { tab in
                TabBarButton(
                    tab: tab,
                    isSelected: selectedTab == tab,
                    icon: { sel in tabIcon(for: tab, isSelected: sel) },
                    iconName: iconName(for:),
                    theme: settings.theme
                ) {
                    selectedTab = tab
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    // MARK: - Footer

    private var appVersion: String {
        AppInfo.version
    }

    private var footerView: some View {
        HStack(spacing: 8) {
            FooterButton(icon: "gearshape", help: "Settings", accent: settings.theme.accent) {
                NotificationCenter.default.post(name: .openSettings, object: nil)
            }

            Spacer()

            Text("bstats v\(appVersion)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary.opacity(0.6))
                .frame(height: 20)

            Spacer()

            FooterButton(icon: "power", help: "Quit bstats", accent: settings.theme.accent) {
                NSApp.terminate(nil)
            }
        }
        .padding(.horizontal, 7)  // clear of the 7 pt resize strips
        .padding(.vertical, 6)
    }

    private var timeFormatter: DateFormatter {
        settings.timeFormatter
    }
}

// MARK: - Footer Button with Hover

/// Icon button in the popover footer (settings, quit). Highlights on hover.
private struct FooterButton: View {
    let icon: String
    let help: String
    let accent: Color
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button {
            // The popover can close under the pointer, in which case no hover-exit
            // arrives and the highlight would still be on the next time it opens
            hovering = false
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundColor(hovering ? Color(white: 0.95) : .secondary)
                .frame(width: 24, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(hovering ? accent.opacity(0.3) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Tab Bar Button with Hover

struct TabBarButton<Icon: View>: View {
    let tab: PopoverTab
    let isSelected: Bool
    @ViewBuilder let icon: (Bool) -> Icon
    let iconName: (PopoverTab) -> String
    let theme: ColorTheme
    let action: () -> Void

    @State private var hovering = false
    @EnvironmentObject var settings: SettingsManager

    private var visibleTabs: [PopoverTab] {
        settings.orderedVisibleTabs
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                icon(isSelected || hovering)
                    .frame(height: 14)
                Text(tab.label)
                    .font(.system(size: 9, weight: isSelected ? .semibold : .regular))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .foregroundColor(isSelected ? .white : (hovering ? Color(white: 0.88) : Color(white: 0.55)))
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? theme.accent.opacity(0.55) :
                          (hovering ? theme.accent.opacity(0.10) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Hide \"\(tab.label)\"") {
                settings.setTabVisible(tab, visible: false)
            }
            .disabled(visibleTabs.count <= 1)

            Divider()

            let hiddenTabs = PopoverTab.allCases.filter { !settings.isTabVisible($0) }
            if !hiddenTabs.isEmpty {
                Menu("Add Tab") {
                    ForEach(hiddenTabs) { hidden in
                        Button {
                            settings.setTabVisible(hidden, visible: true)
                        } label: {
                            if hidden.usesBluetooth {
                                Label(hidden.label, systemImage: "dot.radiowaves.right")
                            } else {
                                Label(hidden.label, systemImage: iconName(hidden))
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Resize Handles

extension Notification.Name {
    static let popoverSizeChanged = Notification.Name("popoverSizeChanged")
}

/// Invisible strips on the left, right and bottom edges (plus the bottom corners)
/// that resize the popover. The popover stays centered under its menu bar item,
/// so a side edge moves half as far as the width changes; width changes by twice
/// the drag to keep the edge under the pointer. Double-click resets the size.
private struct PopoverResizeHandles: View {
    @EnvironmentObject var settings: SettingsManager
    @State private var start: (mouse: NSPoint, size: CGSize)?

    private struct Edges: OptionSet {
        let rawValue: Int
        static let left = Edges(rawValue: 1)
        static let right = Edges(rawValue: 2)
        static let bottom = Edges(rawValue: 4)
    }

    private let thickness: CGFloat = 7
    private let corner: CGFloat = 16

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                handle([.left], position: .leading).frame(width: thickness)
                Spacer(minLength: 0)
                handle([.right], position: .trailing).frame(width: thickness)
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    handle([.left, .bottom], position: .bottomLeading).frame(width: corner)
                    handle([.bottom], position: .bottom)
                    handle([.right, .bottom], position: .bottomTrailing).frame(width: corner)
                }
                .frame(height: thickness)
            }
        }
    }

    private func handle(_ edges: Edges, position: FrameResizePosition) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: position))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { _ in resize(edges) }
                    .onEnded { _ in start = nil }
            )
            .onTapGesture(count: 2) { setSize(SettingsManager.defaultPopoverSize) }
    }

    private func resize(_ edges: Edges) {
        // Screen coordinates — the window moves while resizing, so view-relative
        // drag translations would feed back into themselves.
        let mouse = NSEvent.mouseLocation
        if start == nil {
            start = (mouse, CGSize(width: settings.popoverWidth, height: settings.popoverHeight))
        }
        guard let s = start else { return }
        var size = s.size
        let dx = mouse.x - s.mouse.x, dy = mouse.y - s.mouse.y
        if edges.contains(.right) { size.width = s.size.width + dx * 2 }
        if edges.contains(.left) { size.width = s.size.width - dx * 2 }
        if edges.contains(.bottom) { size.height = s.size.height - dy }
        setSize(size)
    }

    private func setSize(_ size: CGSize) {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1600, height: 1000)
        let minSize = SettingsManager.minPopoverSize
        let w = min(max(size.width, minSize.width), screen.width - 20).rounded()
        let h = min(max(size.height, minSize.height), screen.height - 20).rounded()
        guard w != settings.popoverWidth || h != settings.popoverHeight else { return }
        settings.popoverWidth = w
        settings.popoverHeight = h
        NotificationCenter.default.post(name: .popoverSizeChanged, object: NSSize(width: w, height: h))
    }
}

/// The selected tab's content — the only part of the popover that observes the
/// per-poll snapshot.
private struct PopoverTabContent: View {
    @ObservedObject var aggregator: MonitorAggregator
    let selectedTab: PopoverTab
    let popoverVisible: Bool

    var body: some View {
        ScrollView {
            // FanControlView and PrivacyTabView use @ObservedObject with singletons.
            // Destroying/recreating them on every tab switch causes crashes because
            // the ObservableObject publisher can fire during view teardown.
            // Solution: keep them alive via ZStack+opacity instead of switch.
            ZStack {
                // Lightweight tabs — safe to recreate on every switch
                switch selectedTab {
                case .overview:
                    OverviewTabView(snapshot: aggregator.latestSnapshot)
                case .cpu:
                    CPUTabView(snapshot: aggregator.latestSnapshot)
                case .memory:
                    MemoryTabView(snapshot: aggregator.latestSnapshot)
                case .gpu:
                    GPUTabView(snapshot: aggregator.latestSnapshot)
                case .power:
                    PowerTabView(snapshot: aggregator.latestSnapshot)
                case .network:
                    NetworkTabView(snapshot: aggregator.latestSnapshot)
                case .mlx:
                    MLXTabView(snapshot: aggregator.latestSnapshot)
                case .bluetooth:
                    BluetoothTabView(snapshot: aggregator.latestSnapshot)
                case .weather:
                    WeatherTabView()
                case .fanControl:
                    EmptyView() // handled below
                case .privacy:
                    EmptyView() // handled below
                }

                // Heavy singleton-backed tabs — kept alive to prevent crashes
                // Live data only while visible — it stays mounted (see above) and would
                // otherwise re-render every poll behind the current tab
                FanControlView(fanHistories: selectedTab == .fanControl ? aggregator.latestSnapshot.fanHistories : [])
                    .opacity(selectedTab == .fanControl ? 1 : 0)
                    .allowsHitTesting(selectedTab == .fanControl)
                    .frame(maxHeight: selectedTab == .fanControl ? .infinity : 0)

                PrivacyTabView(isActive: selectedTab == .privacy && popoverVisible)
                    .opacity(selectedTab == .privacy ? 1 : 0)
                    .allowsHitTesting(selectedTab == .privacy)
                    .frame(maxHeight: selectedTab == .privacy ? .infinity : 0)
            }
        }
    }
}
