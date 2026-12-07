import SwiftUI

struct CPUTabView: View {
    let snapshot: SystemSnapshot
    @EnvironmentObject var settings: SettingsManager
    @AppStorage("showAllCPUProcesses") private var showAllProcesses = false

    var body: some View {
        VStack(spacing: 12) {
            // CPU header
            cpuHeader

            Divider()

            // CPU usage sparkline
            VStack(alignment: .leading, spacing: 4) {
                Text("CPU History")
                    .font(.callout.bold())
                    .foregroundColor(.secondary)
                SparklineView(data: snapshot.cpuHistory, height: 50, color: settings.theme.accent, minSpan: 5, upperLimit: 100) { v in
                    v.graphAxisPercent
                }
            }
            .padding(.horizontal, 4)

            if !snapshot.cpuTempHistory.isEmpty {
                TemperatureGraph(title: "Temperature History", data: snapshot.cpuTempHistory)
                    .padding(.horizontal, 4)
            }

            Divider()

            // Per-core usage
            if !snapshot.perCoreUsage.isEmpty {
                coreGrid
                Divider()
            }

            // Top CPU processes
            topProcesses

            Spacer()
        }
        .padding(12)
    }

    // MARK: - Header

    private var cpuHeader: some View {
        HStack {
            Image(systemName: "cpu")
                .font(.title2)
                .foregroundColor(.secondary)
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

                    let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: min(cluster.cores.count, 6))
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(cluster.cores, id: \.index) { core in
                            CoreCell(
                                index: core.index,
                                usage: core.usage,
                                freqGHz: core.freqPct,
                                clusterType: cluster.clusterType
                            )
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

                ForEach(snapshot.topCPUProcesses.shown(expanded: showAllProcesses)) { proc in
                    HStack(spacing: 6) {
                        ProcessIconView(processName: proc.name, size: 16)

                        Text(proc.name)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer()
                        Text("\(proc.threadCount)")
                            .font(.callout.monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 50, alignment: .trailing)
                        // Per-process CPU is % of one core, so multithreaded apps exceed 100%
                        Text(proc.cpuUsage.processPercent)
                            .font(.callout.monospacedDigit())
                            .foregroundColor(proc.cpuUsage > 50 ? settings.theme.danger : proc.cpuUsage > 20 ? settings.theme.warning : .secondary)
                            .lineLimit(1)
                            .frame(width: 66, alignment: .trailing)
                    }
                    .padding(.horizontal, 4)
                    // Read-only rows: skip hit testing so scrolling over long lists stays cheap
                    .allowsHitTesting(false)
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

    var body: some View {
        VStack(spacing: 3) {
            // Core label + usage on one line
            HStack(spacing: 0) {
                Text("\(clusterType)\(index)")
                    .font(.system(size: 11).bold())
                    .foregroundColor(tint)
                Spacer()
                Text(String(format: "%.1f%%", usage))
                    .font(.system(size: 11).monospacedDigit().bold())
                    .foregroundColor(usageColor(usage))
            }

            // Usage bar
            UsageBar(percent: usage, color: barColor(usage), height: 8)

            // Frequency
            Text(freqGHz > 0 ? String(format: "%.1f GHz", freqGHz) : "Idle")
                .font(.system(size: 10).monospacedDigit())
                .foregroundColor(freqGHz > 0 ? .secondary : .secondary.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.06))
        )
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
