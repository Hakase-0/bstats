import SwiftUI

struct NetworkTabView: View {
    let snapshot: SystemSnapshot
    @EnvironmentObject var settings: SettingsManager

    var body: some View {
        VStack(spacing: 12) {
            // Interface info
            HStack {
                Image(systemName: snapshot.activeNetwork?.icon ?? "network")
                    .font(.title2)
                    .foregroundColor(.secondary)
                VStack(alignment: .leading) {
                    Text(snapshot.activeNetwork?.name ?? "Network")
                        .font(.callout.bold())
                        .lineLimit(1)
                    Text(snapshot.activeNetwork?.detail ?? "Not connected")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 4)

            // IP Addresses
            if !snapshot.ipAddresses.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(snapshot.ipAddresses) { ip in
                        HStack(spacing: 4) {
                            Text(ip.interface)
                                .font(.callout.bold())
                                .foregroundColor(.secondary)
                                .frame(width: 40, alignment: .leading)
                            Text(ip.address)
                                .font(.callout.monospacedDigit())
                                .textSelection(.enabled)
                            if ip.isIPv6 {
                                Text("v6")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 4)
            }

            Divider()

            // Download / Upload
            HStack(spacing: 20) {
                VStack {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundColor(settings.effectiveSecondary)
                    Text("Download")
                        .font(.callout)
                        .foregroundColor(.secondary)
                    Text(formatBytesPerSec(snapshot.downloadRate))
                        .font(.callout.monospacedDigit().bold())
                }
                .frame(maxWidth: .infinity)

                VStack {
                    Image(systemName: "arrow.up.circle.fill")
                        .foregroundColor(settings.theme.accent)
                    Text("Upload")
                        .font(.callout)
                        .foregroundColor(.secondary)
                    Text(formatBytesPerSec(snapshot.uploadRate))
                        .font(.callout.monospacedDigit().bold())
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 4)

            Divider()

            // Top processes by bandwidth
            if !snapshot.topNetworkProcesses.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Top Processes")
                        .font(.callout.bold())
                        .foregroundColor(.secondary)

                    ForEach(snapshot.topNetworkProcesses) { proc in
                        HStack(spacing: 6) {
                            ProcessIconView(processName: proc.name, size: 16)

                            Text(proc.name)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            HStack(spacing: 2) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 10))
                                    .foregroundColor(settings.effectiveSecondary)
                                Text(formatBytesPerSec(proc.downloadRate))
                                    .font(.callout.monospacedDigit())
                            }
                            .frame(width: 80, alignment: .trailing)

                            HStack(spacing: 2) {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 10))
                                    .foregroundColor(settings.theme.accent)
                                Text(formatBytesPerSec(proc.uploadRate))
                                    .font(.callout.monospacedDigit())
                            }
                            .frame(width: 80, alignment: .trailing)
                        }
                    }
                }
                .padding(.horizontal, 4)

                Divider()
            }

            // Network history sparkline (download + upload overlaid)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    HStack(spacing: 4) {
                        Circle().fill(settings.effectiveSecondary).frame(width: 6, height: 6)
                        Text("Download")
                            .font(.callout)
                            .foregroundColor(.secondary)
                    }
                    HStack(spacing: 4) {
                        Circle().fill(settings.theme.accent).frame(width: 6, height: 6)
                        Text("Upload")
                            .font(.callout)
                            .foregroundColor(.secondary)
                    }
                }
                SparklineView(data: snapshot.networkDownHistory, height: 60, color: settings.effectiveSecondary, formatValue: formatCompactRate)
                SparklineView(data: snapshot.networkUpHistory, height: 60, color: settings.theme.accent, formatValue: formatCompactRate)
            }
            .padding(.horizontal, 4)

            Spacer()
        }
        .padding(12)
    }

    private func formatCompactRate(_ bytes: Double) -> String {
        if bytes >= 1_073_741_824 {
            return String(format: "%.0fG", bytes / 1_073_741_824)
        } else if bytes >= 1_048_576 {
            return String(format: "%.0fM", bytes / 1_048_576)
        } else if bytes >= 1024 {
            return String(format: "%.0fK", bytes / 1024)
        }
        return String(format: "%.0fB", bytes)
    }

    private func formatBytesPerSec(_ bytes: Double) -> String {
        if bytes >= 1_073_741_824 {
            return String(format: "%.1f GB/s", bytes / 1_073_741_824)
        } else if bytes >= 1_048_576 {
            return String(format: "%.1f MB/s", bytes / 1_048_576)
        } else if bytes >= 1024 {
            return String(format: "%.1f KB/s", bytes / 1024)
        }
        return String(format: "%.0f B/s", bytes)
    }
}
