import SwiftUI

struct BluetoothTabView: View {
    let snapshot: SystemSnapshot
    @EnvironmentObject var settings: SettingsManager

    private var connectedDevices: [BluetoothDeviceInfo] {
        snapshot.bluetoothDevices.filter(\.isConnected)
    }

    private var pairedDevices: [BluetoothDeviceInfo] {
        snapshot.bluetoothDevices.filter { !$0.isConnected }
    }

    var body: some View {
        VStack(spacing: 12) {
            // Header
            HStack {
                BluetoothIconView(size: 22, color: .secondary)
                VStack(alignment: .leading) {
                    Text("Bluetooth")
                        .font(.callout.bold())
                    Text("\(connectedDevices.count) connected")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 4)

            if snapshot.bluetoothDevices.isEmpty {
                Text("No paired devices found")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else {
                // Connected devices
                if !connectedDevices.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Connected")
                            .font(.callout.bold())
                            .foregroundColor(.secondary)

                        ForEach(connectedDevices) { device in
                            deviceRow(device)
                        }
                    }
                    .padding(.horizontal, 4)
                }

                if !connectedDevices.isEmpty && !pairedDevices.isEmpty {
                    Divider()
                }

                // Paired but not connected
                if !pairedDevices.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Paired")
                            .font(.callout.bold())
                            .foregroundColor(.secondary)

                        ForEach(pairedDevices) { device in
                            deviceRow(device)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }

            Spacer()
        }
        .padding(12)
    }

    private func deviceRow(_ device: BluetoothDeviceInfo) -> some View {
        HStack(spacing: 8) {
            Image(systemName: device.category.icon)
                .font(.system(size: 14))
                .foregroundColor(device.isConnected ? settings.effectiveSecondary : .secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 1) {
                Text(device.name)
                    .font(.callout)
                    .lineLimit(1)
                Text(device.category.rawValue)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            Spacer()

            if let battery = device.batteryLevel {
                HStack(spacing: 3) {
                    Image(systemName: batteryIcon(battery))
                        .font(.system(size: 10))
                        .foregroundColor(batteryColor(battery))
                    Text("\(battery)%")
                        .font(.callout.monospacedDigit())
                }
            }

            Circle()
                .fill(device.isConnected ? settings.theme.accent : settings.theme.muted.opacity(0.4))
                .frame(width: 6, height: 6)
        }
    }

    private func batteryIcon(_ level: Int) -> String {
        switch level {
        case 76...100: return "battery.100"
        case 51...75:  return "battery.75"
        case 26...50:  return "battery.50"
        case 11...25:  return "battery.25"
        default:       return "battery.0"
        }
    }

    private func batteryColor(_ level: Int) -> Color {
        switch level {
        case 51...100: return settings.theme.accent
        case 21...50:  return settings.theme.warning
        default:       return settings.theme.danger
        }
    }
}
