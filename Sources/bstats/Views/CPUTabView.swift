import SwiftUI

struct CPUTabView: View {
    let snapshot: SystemSnapshot
    @EnvironmentObject var settings: SettingsManager
    @AppStorage("showAllCPUProcesses") private var showAllProcesses = false

    private enum Element: String, TabElement {
        case history, temperature, cores, processes

        static let orderKey = "cpuTabOrder"

        func isDivided(from previous: Element?) -> Bool {
            let graphs: [Element?] = [.history, .temperature]
            return !(graphs.contains(self) && graphs.contains(previous))
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            cpuHeader

            RearrangeableStack(Element.self, isShown: isShown) { element in
                switch element {
                case .history:
                    VStack(alignment: .leading, spacing: 4) {
                        Text("CPU History")
                            .font(.callout.bold())
                            .foregroundColor(.secondary)
                        SparklineView(data: snapshot.cpuHistory, height: 50, color: settings.theme.accent, minSpan: 5, upperLimit: 100) { v in
                            v.graphAxisPercent
                        }
                    }
                    .padding(.horizontal, 4)
                case .temperature:
                    TemperatureGraph(title: "Temperature History", data: snapshot.cpuTempHistory)
                        .padding(.horizontal, 4)
                case .cores:
                    coreGrid
                case .processes:
                    topProcesses
                }
            }

            Spacer()
        }
        .padding(12)
    }

    private func isShown(_ element: Element) -> Bool {
        switch element {
        case .temperature: return !snapshot.cpuTempHistory.isEmpty
        case .cores: return !snapshot.perCoreUsage.isEmpty
        default: return true
        }
    }

    // MARK: - Header

    private var cpuHeader: some View {
        HStack {
            Image(systemName: "cpu")
                .font(.title2)
                .foregroundColor(settings.usageColor(snapshot.cpuUsage))
            VStack(alignment: .leading) {
                Text(cpuName())
                    .font(.callout.bold())
                HStack(spacing: 8) {
                    if snapshot.cpuPerfCoreCount > 0 {
                        Text("\(snapshot.cpuPerfCoreCount)P + \(snapshot.cpuEffCoreCount)E cores")
                            .font(.callout)
                            .foregroundColor(.secondary)
                    } else {
                        Text("\(snapshot.cpuCoreCount) cores")
                            .font(.callout)
                            .foregroundColor(.secondary)
                    }
                }
            }
            Spacer()
            VStack(alignment: .trailing) {
                Text(String(format: "%.1f%%", snapshot.cpuUsage))
                    .font(.title2.monospacedDigit().bold())
                Text(settings.formatTemp(snapshot.cpuTemperature))
                    .font(.callout.monospacedDigit())
                    .foregroundColor(tempColor(snapshot.cpuTemperature))
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Per-Core Grid

    private var coreGrid: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Per-Core Usage")
                .font(.callout.bold())
                .foregroundColor(.secondary)

            let clusters = groupedClusters()
            ForEach(clusters) { cluster in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(cluster.clusterType)-Cluster \(cluster.clusterId) (\(cluster.cores.count) cores)")
                        .font(.callout.bold())
                        .foregroundColor(cluster.clusterType == "P" ? settings.theme.accent : settings.effectiveSecondary)

                    // Plain Grid, not LazyVGrid: a lazy grid re-places its cells on
                    // every scroll frame
                    let perRow = min(cluster.cores.count, 6)
                    Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(Array(stride(from: 0, to: cluster.cores.count, by: perRow)), id: \.self) { start in
                            GridRow {
                                ForEach(0..<perRow, id: \.self) { offset in
                                    if start + offset < cluster.cores.count {
                                        let core = cluster.cores[start + offset]
                                        CoreCell(
                                            index: core.index,
                                            usage: core.usage,
                                            freqGHz: core.freqPct,
                                            clusterType: cluster.clusterType
                                        )
                                    } else {
                                        Color.clear.frame(height: CoreCell.height)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .allowsHitTesting(false)  // read-only; keeps scroll hit tests cheap
    }

    private struct ClusterGroup: Identifiable {
        var id: Int { clusterId }
        var clusterId: Int
        var clusterType: String
        var cores: [(index: Int, usage: Double, freqPct: Double)]
    }

    private func groupedClusters() -> [ClusterGroup] {
        var clusterMap: [Int: ClusterGroup] = [:]

        for (index, usage) in snapshot.perCoreUsage.enumerated() {
            let cType = index < snapshot.coreClusterTypes.count ? snapshot.coreClusterTypes[index] : (isPerfCore(index) ? "P" : "E")
            let cId = index < snapshot.coreClusterIds.count ? snapshot.coreClusterIds[index] : (isPerfCore(index) ? 0 : 1)
            let freq = index < snapshot.perCoreFreqPct.count ? snapshot.perCoreFreqPct[index] : 0

            if clusterMap[cId] == nil {
                clusterMap[cId] = ClusterGroup(clusterId: cId, clusterType: cType, cores: [])
            }
            clusterMap[cId]?.cores.append((index: index, usage: usage, freqPct: freq))
        }

        return clusterMap.values.sorted { $0.clusterId < $1.clusterId }
    }

    // MARK: - Top Processes

    private var topProcesses: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Top Processes by CPU")
                .font(.callout.bold())
                .foregroundColor(.secondary)

            if snapshot.topCPUProcesses.isEmpty {
                Text("No process data available")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            } else {
                HStack {
                    Text("Process")
                        .font(.callout.bold())
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("Threads")
                        .font(.callout.bold())
                        .foregroundColor(.secondary)
                        .frame(width: 50, alignment: .trailing)
                    Text("CPU")
                        .font(.callout.bold())
                        .foregroundColor(.secondary)
                        .frame(width: 66, alignment: .trailing)
                }
                .padding(.horizontal, 4)

                ProcessRows(items: snapshot.topCPUProcesses.shown(expanded: showAllProcesses)) { proc in
                    ProcessRow(name: proc.name, columns: [
                        .init(text: "\(proc.threadCount)", width: 50),
                        // Per-process CPU is % of one core, so multithreaded apps exceed 100%
                        .init(text: proc.cpuUsage.processPercent, width: 66,
                              color: proc.cpuUsage > 50 ? settings.theme.danger : proc.cpuUsage > 20 ? settings.theme.warning : .secondary),
                    ])
                }
                ShowAllButton(expanded: $showAllProcesses, total: snapshot.topCPUProcesses.count,
                              color: settings.theme.accent)
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Helpers

    private func cpuName() -> String {
        var size: size_t = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        if size > 0 {
            var brand = [CChar](repeating: 0, count: size)
            sysctlbyname("machdep.cpu.brand_string", &brand, &size, nil, 0)
            let name = String(cString: brand)
            if !name.isEmpty { return name }
        }
        return "Apple Silicon"
    }

    private func isPerfCore(_ index: Int) -> Bool {
        // On Apple Silicon, performance cores come first
        guard snapshot.cpuPerfCoreCount > 0 else { return false }
        return index < snapshot.cpuPerfCoreCount
    }

    private func tempColor(_ temp: Double) -> Color {
        if temp > 90 { return settings.theme.danger }
        if temp > 70 { return settings.theme.warning }
        return .primary
    }
}

// MARK: - Core Cell

struct CoreCell: View {
    let index: Int
    let usage: Double
    let freqGHz: Double
    let clusterType: String
    @EnvironmentObject var settings: SettingsManager

    private var isPerf: Bool { clusterType == "P" }
    private var tint: Color { isPerf ? settings.theme.accent : settings.effectiveSecondary }

    static let height: CGFloat = 51

    // One Canvas instead of ~10 nested views: scrolling re-measures the tab's
    // content every frame, and that cost scales with the number of views.
    var body: some View {
        let label = Text("\(clusterType)\(index)").font(.system(size: 11).bold()).foregroundColor(tint)
        let value = Text(String(format: "%.1f%%", usage)).font(.system(size: 11).monospacedDigit().bold())
            .foregroundColor(usageColor(usage))
        let freq = Text(freqGHz > 0 ? String(format: "%.1f GHz", freqGHz) : "Idle")
            .font(.system(size: 10).monospacedDigit())
            .foregroundColor(freqGHz > 0 ? .secondary : .secondary.opacity(0.5))
        let pct = usage.isFinite ? min(max(usage, 0), 100) : 0
        let barColor = barColor(usage)
        Canvas { ctx, size in
            let w = size.width
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 6),
                     with: .color(.secondary.opacity(0.06)))
            // Label + usage on one line
            ctx.draw(ctx.resolve(label), at: CGPoint(x: 4, y: 12), anchor: .leading)
            ctx.draw(ctx.resolve(value), at: CGPoint(x: w - 4, y: 12), anchor: .trailing)
            // Usage bar
            let track = CGRect(x: 4, y: 22, width: w - 8, height: 8)
            ctx.drawLayer { bar in
                bar.clip(to: Path(roundedRect: track, cornerRadius: 4))
                bar.fill(Path(track), with: .color(.secondary.opacity(0.15)))
                bar.fill(Path(CGRect(x: track.minX, y: track.minY, width: track.width * pct / 100, height: track.height)),
                         with: .color(barColor))
            }
            // Frequency
            ctx.draw(ctx.resolve(freq), at: CGPoint(x: w / 2, y: 39), anchor: .center)
        }
        .frame(height: Self.height)
        .accessibilityElement()
        .accessibilityLabel("\(clusterType)\(index): \(String(format: "%.1f%%", usage)), \(freqGHz > 0 ? String(format: "%.1f GHz", freqGHz) : "idle")")
    }

    private func barColor(_ pct: Double) -> Color {
        if pct > 90 { return settings.theme.danger }
        if pct > 80 { return settings.theme.warning }
        return tint
    }

    private func usageColor(_ pct: Double) -> Color {
        if pct > 90 { return settings.theme.danger }
        if pct > 80 { return settings.theme.warning }
        return .primary
    }
}
