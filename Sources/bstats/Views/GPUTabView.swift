import SwiftUI

struct GPUTabView: View {
    let snapshot: SystemSnapshot
    @EnvironmentObject var settings: SettingsManager
    @AppStorage("showAllGPUProcesses") private var showAllProcesses = false

    private enum Element: String, TabElement {
        case utilization, temperature, memory, processes

        static let orderKey = "gpuTabOrder"

        func isDivided(from previous: Element?) -> Bool {
            let graphs: [Element?] = [.utilization, .temperature]
            return !(graphs.contains(self) && graphs.contains(previous))
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            header

            RearrangeableStack(Element.self, isShown: { $0 != .temperature || !snapshot.gpuTempHistory.isEmpty }) { element in
                switch element {
                case .utilization: utilization
                case .temperature:
                    TemperatureGraph(title: "Temperature History", data: snapshot.gpuTempHistory)
                        .padding(.horizontal, 4)
                case .memory: memory
                case .processes: processes
                }
            }

            Spacer()
        }
        .padding(12)
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Image(systemName: "rectangle.3.group")
                .font(.title2)
                .foregroundColor(settings.usageColor(snapshot.gpuUsage))
            VStack(alignment: .leading) {
                Text(snapshot.gpuFamily.isEmpty ? "Apple GPU" : snapshot.gpuFamily)
                    .font(.callout.bold())
                Text("\(snapshot.gpuCoreCount) GPU Cores")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Elements

    private var utilization: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Utilization")
                .font(.callout.bold())
                .foregroundColor(.secondary)

            HStack {
                Text(String(format: "%.0f%%", snapshot.gpuUsage))
                    .font(.title2.monospacedDigit().bold())
                    .foregroundColor(settings.usageColor(snapshot.gpuUsage))
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(settings.formatTemp(snapshot.gpuTemperature))
                        .font(.callout.monospacedDigit())
                        .foregroundColor(tempColor(snapshot.gpuTemperature))
                    if snapshot.displayFPS > 0 {
                        Text("\(Int(snapshot.displayFPS)) FPS")
                            .font(.callout.monospacedDigit())
                            .foregroundColor(settings.effectiveSecondary)
                    }
                }
            }

            UsageBar(percent: snapshot.gpuUsage, color: settings.usageColor(snapshot.gpuUsage))

            SparklineView(data: snapshot.gpuHistory, height: 50, color: settings.theme.accent, minSpan: 5, upperLimit: 100) { v in
                v.graphAxisPercent
            }
        }
        .padding(.horizontal, 4)
    }

    /// Unified memory allocated to the GPU.
    private var memory: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Unified Memory (GPU Allocation)")
                .font(.callout.bold())
                .foregroundColor(.secondary)

            HStack {
                VStack(alignment: .leading) {
                    Text("Used")
                        .font(.callout)
                        .foregroundColor(.secondary)
                    Text(formatBytes(snapshot.gpuMemoryUsed))
                        .font(.callout.monospacedDigit().bold())
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("Recommended Max")
                        .font(.callout)
                        .foregroundColor(.secondary)
                    Text(formatBytes(snapshot.gpuMemoryTotal))
                        .font(.callout.monospacedDigit().bold())
                }
            }

            if snapshot.gpuMemoryTotal > 0 {
                let pct = Double(snapshot.gpuMemoryUsed) / Double(snapshot.gpuMemoryTotal)
                UsageBar(percent: pct * 100,
                         color: pct > 0.9 ? settings.theme.danger : pct > 0.8 ? settings.theme.warning : settings.theme.accent)
            }
        }
        .padding(.horizontal, 4)
    }

    private var processes: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("GPU Processes")
                .font(.callout.bold())
                .foregroundColor(.secondary)

            if snapshot.topGPUProcesses.isEmpty {
                Text("No GPU clients detected")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            } else {
                // Header
                HStack {
                    Text("Process")
                        .font(.callout.bold())
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("GPU")
                        .font(.callout.bold())
                        .foregroundColor(.secondary)
                        .frame(width: 66, alignment: .trailing)
                    Text("Memory")
                        .font(.callout.bold())
                        .foregroundColor(.secondary)
                        .frame(width: 60, alignment: .trailing)
                }
                .padding(.horizontal, 4)

                ProcessRows(items: snapshot.topGPUProcesses.shown(expanded: showAllProcesses)) { proc in
                    ProcessRow(name: proc.name, columns: [
                        // GPU time is summed across parallel GPU queues, so a busy
                        // process can exceed 100%
                        .init(text: proc.gpuUsage >= 0.1 ? proc.gpuUsage.processPercent : "–", width: 66,
                              color: proc.gpuUsage > 50 ? settings.theme.danger : proc.gpuUsage > 10 ? settings.theme.accent : .secondary),
                        .init(text: formatBytes(proc.memoryFootprint), width: 60),
                    ])
                }
                ShowAllButton(expanded: $showAllProcesses, total: snapshot.topGPUProcesses.count,
                              color: settings.theme.accent)
            }
        }
        .padding(.horizontal, 4)
    }

    private func tempColor(_ temp: Double) -> Color {
        if temp > 90 { return settings.theme.danger }
        if temp > 70 { return settings.theme.warning }
        return settings.theme.accent
    }
}

struct CapabilityRow: View {
    let label: String
    let supported: Bool
    @EnvironmentObject var settings: SettingsManager

    var body: some View {
        HStack {
            Image(systemName: supported ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundColor(supported ? settings.theme.accent : .secondary)
                .font(.callout)
            Text(label)
                .font(.callout)
            Spacer()
        }
    }
}
