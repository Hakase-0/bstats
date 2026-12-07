import SwiftUI

struct MemoryTabView: View {
    let snapshot: SystemSnapshot
    @EnvironmentObject var settings: SettingsManager
    @AppStorage("showAllMemoryProcesses") private var showAllProcesses = false

    var body: some View {
        VStack(spacing: 12) {
            // Memory overview
            memoryOverview

            Divider()

            // Memory pressure sparkline
            VStack(alignment: .leading, spacing: 4) {
                Text("Memory Pressure")
                    .font(.callout.bold())
                    .foregroundColor(.secondary)

                SparklineView(data: snapshot.memoryHistory, height: 50, color: settings.effectiveTertiary, minSpan: 5, upperLimit: 100) { v in
                    v.graphAxisPercent
                }
            }
            .padding(.horizontal, 4)

            Divider()

            // Swap
            if snapshot.swapUsed > 0 {
                HStack {
                    Image(systemName: "arrow.triangle.swap")
                        .frame(width: 20)
                        .foregroundColor(settings.theme.warning)
                    Text("Swap Used")
                        .font(.callout)
                    Spacer()
                    Text(formatBytes(snapshot.swapUsed))
                        .font(.callout.monospacedDigit().bold())
                }
                .padding(.horizontal, 4)

                Divider()
            }

            // Top processes by memory
            VStack(alignment: .leading, spacing: 6) {
                Text("Top Processes by Memory")
                    .font(.callout.bold())
                    .foregroundColor(.secondary)

                if snapshot.topMemoryProcesses.isEmpty {
                    Text("No process data available")
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                } else {
                    // Header row
                    HStack {
                        Text("Process")
                            .font(.callout.bold())
                            .foregroundColor(.secondary)
                        Spacer()
                        Text("Memory")
                            .font(.callout.bold())
                            .foregroundColor(.secondary)
                            .frame(width: 70, alignment: .trailing)
                    }
                    .padding(.horizontal, 4)

                    ForEach(snapshot.topMemoryProcesses.shown(expanded: showAllProcesses)) { proc in
                        ProcessMemoryRow(
                            process: proc,
                            totalMemory: snapshot.memoryTotal
                        )
                        // Read-only rows: skip hit testing so scrolling over long lists stays cheap
                        .allowsHitTesting(false)
                    }
                    ShowAllButton(expanded: $showAllProcesses, total: snapshot.topMemoryProcesses.count,
                                  color: settings.theme.accent)
                }
            }
            .padding(.horizontal, 4)

            Spacer()
        }
        .padding(12)
    }

    // MARK: - Memory Overview

    private var memoryOverview: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "memorychip")
                    .font(.title2)
                    .foregroundColor(.secondary)
                VStack(alignment: .leading) {
                    Text("Physical Memory")
                        .font(.callout.bold())
                    Text(String(format: "%.0f GB Total", Double(snapshot.memoryTotal) / 1_073_741_824))
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text(String(format: "%.1f%% pressure", snapshot.memoryPressure))
                    .font(.callout.monospacedDigit())
                    .foregroundColor(pressureColor(snapshot.memoryPressure))
            }
            .padding(.horizontal, 4)

            // Stacked usage bar
            memoryBar
                .padding(.horizontal, 4)

            // Breakdown rows
            memoryBreakdownRows
                .padding(.horizontal, 4)
        }
    }

    private var memoryBar: some View {
        let total = max(Double(snapshot.memoryTotal), 1)
        let wiredFrac = Double(snapshot.memoryWired) / total
        let activeFrac = Double(snapshot.memoryActive) / total
        let compressedFrac = Double(snapshot.memoryCompressed) / total
        let inactiveFrac = Double(snapshot.memoryInactive) / total

        return GeometryReader { geo in
            HStack(spacing: 1) {
                Rectangle().fill(settings.theme.danger).frame(width: geo.size.width * wiredFrac)
                Rectangle().fill(settings.effectiveTertiary).frame(width: geo.size.width * activeFrac)
                Rectangle().fill(settings.theme.accent).frame(width: geo.size.width * compressedFrac)
                Rectangle().fill(settings.effectiveSecondary.opacity(0.4)).frame(width: geo.size.width * inactiveFrac)
                Rectangle().fill(settings.theme.muted.opacity(0.2))
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .frame(height: 10)
    }

    private var memoryBreakdownRows: some View {
        let rows: [(String, UInt64, Color)] = [
            ("Wired", snapshot.memoryWired, settings.theme.danger),
            ("Active", snapshot.memoryActive, settings.effectiveTertiary),
            ("Compressed", snapshot.memoryCompressed, settings.theme.accent),
            ("Inactive", snapshot.memoryInactive, settings.effectiveSecondary.opacity(0.6)),
            ("Purgeable", snapshot.memoryPurgeable, settings.theme.warning),
            ("Free", snapshot.memoryFree, settings.theme.muted.opacity(0.4)),
        ]

        return VStack(spacing: 3) {
            ForEach(rows, id: \.0) { label, bytes, color in
                HStack(spacing: 6) {
                    Circle()
                        .fill(color)
                        .frame(width: 7, height: 7)
                    Text(label)
                        .font(.callout)
                    Spacer()
                    Text(formatBytes(bytes))
                        .font(.callout.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private func pressureColor(_ pct: Double) -> Color {
        if pct > 90 { return settings.theme.danger }
        if pct > 80 { return settings.theme.warning }
        return .secondary
    }
}

// MARK: - Process Memory Row

struct ProcessMemoryRow: View {
    let process: ProcessMemoryInfo
    let totalMemory: UInt64

    var body: some View {
        HStack(spacing: 6) {
            ProcessIconView(processName: process.name, size: 16)

            Text(process.name)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer()

            Text(formatBytes(process.memory))
                .font(.callout.monospacedDigit())
                .foregroundColor(.secondary)
                .frame(width: 70, alignment: .trailing)
        }
        .padding(.horizontal, 4)
    }

}
