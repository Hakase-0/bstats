import SwiftUI
import AppKit

/// Power usage: measured system total, component breakdown, power source, and
/// per-app estimates.
///
/// Design notes (references: Apple's Activity Monitor Energy tab, macmon,
/// WattageViewer):
/// - Real watts instead of Activity Monitor's unitless "Energy Impact", which is a
///   relative proxy for energy use rather than a measurement.
/// - Component split (CPU / GPU / Neural Engine / memory) like macmon, with the
///   unattributed remainder shown explicitly instead of hidden.
/// - Charger input vs. battery flow shown separately, like WattageViewer.
/// - "Preventing sleep" flag from Activity Monitor — often the real battery drain.
/// - Clearly labels what's measured vs. estimated.
struct PowerTabView: View {
    let snapshot: SystemSnapshot
    @EnvironmentObject var settings: SettingsManager

    private enum Element: String, TabElement {
        case history, breakdown, apps

        static let orderKey = "powerTabOrder"

        func isDivided(from previous: Element?) -> Bool {
            !(self == .history && previous == nil)  // the graph belongs with the header
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            header
                .padding(.horizontal, 4)

            RearrangeableStack(Element.self, isShown: { $0 == .apps || snapshot.systemPower > 0 }) { element in
                Group {
                    switch element {
                    case .history:
                        SparklineView(data: snapshot.powerHistory, height: 50, color: settings.theme.accent, minSpan: 10) { v in
                            Self.watts(v)
                        }
                    case .breakdown: breakdown
                    case .apps: appList
                    }
                }
                .padding(.horizontal, 4)
            }

            footnote
                .padding(.horizontal, 4)

            Spacer(minLength: 0)
        }
        .padding(12)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center) {
            Image(systemName: "bolt.fill")
                .font(.title2)
                .foregroundColor(settings.theme.accent)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text("System Power")
                    .font(.callout.bold())
                sourceLabel
            }
            Spacer()
            if snapshot.systemPower > 0 {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Self.watts(snapshot.systemPower))
                        .font(.title2.monospacedDigit().bold())
                        .foregroundColor(settings.theme.accent)
                    if let stats = historyStats {
                        Text("avg \(Self.watts(stats.avg)) · peak \(Self.watts(stats.peak))")
                            .font(.callout.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                }
            } else {
                Text("Not reported")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
        }
    }

    /// Where the power is coming from — charger, battery, or both.
    @ViewBuilder
    private var sourceLabel: some View {
        let onCharger = snapshot.isPluggedIn || snapshot.adapterPower > 0.5
        HStack(spacing: 4) {
            if onCharger {
                Image(systemName: "powerplug.fill")
                Text("Charger \(Self.watts(snapshot.adapterPower)) in")
                if snapshot.batteryPower >= 2 {
                    // Load exceeds what the charger supplies. Under ~2 W is sampling
                    // jitter between the charger and battery sensors.
                    Text("· battery \(Self.watts(snapshot.batteryPower)) out")
                        .foregroundColor(settings.theme.warning)
                }
            } else {
                Image(systemName: "battery.75percent")
                Text(snapshot.batteryPower > 0
                     ? "On battery · \(Self.watts(snapshot.batteryPower)) draw"
                     : "On battery")
            }
        }
        .font(.callout)
        .foregroundColor(.secondary)
        .lineLimit(1)
    }

    private var historyStats: (avg: Double, peak: Double)? {
        let h = snapshot.powerHistory
        guard h.count >= 2 else { return nil }
        return (h.reduce(0, +) / Double(h.count), h.max() ?? 0)
    }

    // MARK: - Breakdown

    private struct Part: Identifiable {
        let id: String
        let label: String
        let watts: Double
        let color: Color
    }

    private var parts: [Part] {
        let s = snapshot
        var list: [Part] = [
            Part(id: "cpu", label: "CPU", watts: s.cpuPower, color: settings.theme.accent),
            Part(id: "gpu", label: "GPU", watts: s.gpuPower, color: settings.effectiveSecondary),
        ]
        if s.anePower > 0.01 {
            list.append(Part(id: "ane", label: "Neural Engine", watts: s.anePower, color: settings.effectiveTertiary))
        }
        if s.dramPower > 0.01 {
            list.append(Part(id: "dram", label: "Memory", watts: s.dramPower, color: settings.theme.warning))
        }
        let attributed = list.reduce(0) { $0 + $1.watts }
        list.append(Part(id: "other", label: "Display & other",
                         watts: max(s.systemPower - attributed, 0), color: settings.theme.muted))
        return list
    }

    private var breakdown: some View {
        let parts = self.parts
        let total = max(parts.reduce(0) { $0 + $1.watts }, 0.001)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Breakdown")
                .font(.callout.bold())
                .foregroundColor(.secondary)

            // Stacked bar — each component's share of the system total
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(parts) { p in
                        if p.watts > 0 {
                            Rectangle()
                                .fill(p.color)
                                .frame(width: max(geo.size.width * p.watts / total - 1, 1))
                        }
                    }
                }
            }
            .frame(height: 10)
            .clipShape(RoundedRectangle(cornerRadius: 3))

            // Legend
            FlowLayout(spacing: 12, rowSpacing: 4) {
                ForEach(parts) { p in
                    HStack(spacing: 4) {
                        Circle().fill(p.color).frame(width: 7, height: 7)
                        Text(p.label)
                            .foregroundColor(.secondary)
                        Text(Self.watts(p.watts))
                            .monospacedDigit()
                    }
                    .font(.callout)
                    .lineLimit(1)
                }
            }
        }
    }

    // MARK: - Apps

    private var appList: some View {
        let apps = snapshot.appPower
        let top = max(apps.first?.totalWatts ?? 0, 0.001)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Apps")
                    .font(.callout.bold())
                    .foregroundColor(.secondary)
                Spacer()
                Group {
                    Text("CPU").frame(width: 52, alignment: .trailing)
                    Text("GPU").frame(width: 52, alignment: .trailing)
                    Text("Total").frame(width: 58, alignment: .trailing)
                }
                .font(.callout.bold())
                .foregroundColor(.secondary)
            }

            if apps.isEmpty {
                Text("Measuring…")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            } else {
                ForEach(apps) { app in
                    VStack(spacing: 3) {
                        HStack(spacing: 6) {
                            AppPowerIcon(app: app)
                            Text(app.name)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if app.preventsSleep {
                                Image(systemName: "moon.zzz.fill")
                                    .font(.system(size: 10))
                                    .foregroundColor(settings.theme.warning)
                                    .help("Preventing sleep — this app is keeping your Mac awake")
                            }
                            Spacer()
                            Text(Self.watts(app.cpuWatts, dashBelow: 0.005))
                                .frame(width: 52, alignment: .trailing)
                                .foregroundColor(.secondary)
                            Text(Self.watts(app.gpuWatts, dashBelow: 0.005))
                                .frame(width: 52, alignment: .trailing)
                                .foregroundColor(.secondary)
                            Text(Self.watts(app.totalWatts, dashBelow: 0.005))
                                .frame(width: 58, alignment: .trailing)
                                .bold()
                                .foregroundColor(color(for: app.totalWatts))
                        }
                        .font(.callout.monospacedDigit())

                        // Share of the heaviest app (hidden when negligible — avoids dots)
                        GeometryReader { geo in
                            if app.totalWatts / top >= 0.02 {
                                Capsule()
                                    .fill(color(for: app.totalWatts).opacity(0.55))
                                    .frame(width: geo.size.width * app.totalWatts / top)
                            }
                        }
                        .frame(height: 2)
                        .padding(.leading, 22)
                    }
                }
            }
        }
    }

    private func color(for watts: Double) -> Color {
        if watts >= 15 { return settings.theme.danger }
        if watts >= 5 { return settings.theme.warning }
        return settings.theme.accent
    }

    private var footnote: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle")
            Text("System total and CPU power are measured by the SMC. App CPU power is measured per process (system daemons aren't readable without root); GPU power is split by each app's share of GPU time. Display, memory, storage and system services aren't attributed to apps.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11))
        .foregroundColor(.secondary)
    }

    // MARK: - Formatting

    static func watts(_ w: Double, dashBelow: Double = -1) -> String {
        if w < dashBelow { return "–" }
        if w < 1 { return String(format: "%.2f W", w) }
        if w < 10 { return String(format: "%.1f W", w) }
        return String(format: "%.0f W", w)
    }
}

/// App icon from the .app bundle when known, else the process-name lookup.
private struct AppPowerIcon: View {
    let app: AppPowerInfo
    private static var cache: [String: NSImage] = [:]

    var body: some View {
        if let path = app.bundlePath {
            Image(nsImage: Self.icon(path))
                .resizable()
                .frame(width: 16, height: 16)
        } else {
            ProcessIconView(processName: app.name, size: 16)
        }
    }

    private static func icon(_ path: String) -> NSImage {
        if let c = cache[path] { return c }
        let img = ProcessIconView.thumbnail(NSWorkspace.shared.icon(forFile: path))
        cache[path] = img
        return img
    }
}
