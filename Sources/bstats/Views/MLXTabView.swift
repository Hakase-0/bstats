import SwiftUI

struct MLXTabView: View {
    let snapshot: SystemSnapshot
    @EnvironmentObject var settings: SettingsManager

    private enum Element: String, TabElement {
        case processes, memory

        static let orderKey = "mlxTabOrder"

        func isDivided(from previous: Element?) -> Bool { true }
    }

    var body: some View {
        VStack(spacing: 12) {
            // MLX Status Header
            HStack {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.title2)
                    .foregroundColor(snapshot.mlxActive ? settings.effectiveTertiary : .secondary)
                VStack(alignment: .leading) {
                    Text("MLX Processes")
                        .font(.callout.bold())
                    Text(snapshot.mlxActive ? "\(snapshot.mlxProcesses.count) active" : "No MLX processes detected")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                Spacer()

                if snapshot.mlxActive {
                    VStack(alignment: .trailing) {
                        Text("GPU Memory")
                            .font(.callout)
                            .foregroundColor(.secondary)
                        Text(formatBytes(snapshot.mlxTotalGPUMemory))
                            .font(.callout.monospacedDigit().bold())
                            .foregroundColor(settings.theme.accent)
                    }
                }
            }
            .padding(.horizontal, 4)

            if snapshot.mlxActive {
                RearrangeableStack(Element.self) { element in
                    switch element {
                    case .processes:
                        VStack(spacing: 12) {
                            ForEach(snapshot.mlxProcesses, id: \.pid) { process in
                                MLXProcessRow(process: process)
                            }
                        }
                    case .memory: memoryImpact
                    }
                }
            } else {
                Spacer()

                // Empty state
                VStack(spacing: 8) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.largeTitle)
                        .foregroundColor(.secondary.opacity(0.5))
                    Text("No MLX Processes Running")
                        .font(.callout)
                        .foregroundColor(.secondary)
                    Text("Start an MLX model (e.g., mlx_lm.server)\nto see metrics here")
                        .font(.callout)
                        .foregroundColor(.secondary.opacity(0.7))
                        .multilineTextAlignment(.center)
                }
                .padding()

                Spacer()
            }
        }
        .padding(12)
    }

    /// MLX's share of unified memory.
    private var memoryImpact: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Unified Memory Impact")
                .font(.callout.bold())
                .foregroundColor(.secondary)

            if snapshot.gpuMemoryTotal > 0 {
                let mlxPct = Double(snapshot.mlxTotalGPUMemory) / Double(snapshot.gpuMemoryTotal) * 100
                HStack {
                    Text(String(format: "MLX using %.1f%% of GPU memory budget", mlxPct))
                        .font(.callout)
                    Spacer()
                }

                // Stacked bar: MLX vs other GPU vs free
                GeometryReader { geo in
                    let mlxFrac = Double(snapshot.mlxTotalGPUMemory) / Double(snapshot.gpuMemoryTotal)
                    let otherGPU = Double(snapshot.gpuMemoryUsed.subtractingReportingOverflow(snapshot.mlxTotalGPUMemory).partialValue) / Double(snapshot.gpuMemoryTotal)

                    HStack(spacing: 0) {
                        Rectangle()
                            .fill(settings.theme.accent)
                            .frame(width: geo.size.width * min(mlxFrac, 1.0))
                        Rectangle()
                            .fill(settings.effectiveSecondary.opacity(0.5))
                            .frame(width: geo.size.width * max(min(otherGPU, 1.0), 0))
                        Rectangle()
                            .fill(settings.theme.muted.opacity(0.2))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .frame(height: 8)

                HStack(spacing: 12) {
                    LegendDot(color: settings.theme.accent, label: "MLX")
                    LegendDot(color: settings.effectiveSecondary.opacity(0.5), label: "Other GPU")
                    LegendDot(color: settings.theme.muted.opacity(0.3), label: "Free")
                }
                .font(.callout)
            }
        }
        .padding(.horizontal, 4)
    }
}

struct MLXProcessRow: View {
    let process: MLXProcessInfo
    @EnvironmentObject var settings: SettingsManager

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                VStack(alignment: .leading) {
                    Text(process.name)
                        .font(.callout.bold())
                    if let model = process.modelName {
                        Text(model)
                            .font(.callout)
                            .foregroundColor(settings.theme.accent)
                    }
                    Text("PID \(String(process.pid))")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text(formatBytes(process.gpuMemory))
                        .font(.callout.monospacedDigit().bold())
                    if let tps = process.tokensPerSecond {
                        Text(String(format: "%.1f tok/s", tps))
                            .font(.callout.monospacedDigit())
                            .foregroundColor(settings.effectiveSecondary)
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(settings.theme.accent.opacity(0.08)))
    }
}

struct LegendDot: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
        }
    }
}
