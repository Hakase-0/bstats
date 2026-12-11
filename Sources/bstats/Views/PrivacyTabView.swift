import SwiftUI

struct PrivacyTabView: View {
    @EnvironmentObject var settings: SettingsManager
    /// This view stays mounted (see MainPopoverView), so only scan while it's on screen
    var isActive: Bool = true
    @State private var snapshot = PrivacySnapshot()
    @State private var expandedApp: String?
    @State private var expandedPermission: String?
    @State private var selectedCategory: PrivacyCategory = .overview

    private let monitor = PrivacyMonitor()
    private let refreshTimer = Timer.publish(every: 5, tolerance: 0.5, on: .main, in: .common).autoconnect()

    enum PrivacyCategory: String, CaseIterable {
        case overview = "Overview"
        case network = "Network"
        case permissions = "Permissions"
    }

    var body: some View {
        VStack(spacing: 12) {
            // Header with live indicators
            headerView

            // Category picker
            categoryPicker

            // Content
            switch selectedCategory {
            case .overview:
                overviewContent
            case .network:
                networkContent
            case .permissions:
                permissionsContent
            }
        }
        .padding(12)
        .onChange(of: isActive, initial: true) { _, active in
            if active { refresh() }
        }
        .onReceive(refreshTimer) { _ in
            if isActive { refresh() }
        }
    }

    private func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            let s = monitor.read()
            DispatchQueue.main.async { snapshot = s }
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack {
            Image(systemName: "lock.shield")
                .font(.title2)
                .foregroundColor(settings.theme.accent)
            VStack(alignment: .leading) {
                Text("Privacy Monitor")
                    .font(.callout.bold())
                Text("Real-time privacy overview")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
            Spacer()

            // Live indicators
            HStack(spacing: 8) {
                liveIndicator(active: snapshot.cameraActive, icon: "video.fill", label: "Cam",
                              activeColor: .red)
                liveIndicator(active: snapshot.microphoneActive, icon: "mic.fill", label: "Mic",
                              activeColor: .orange)
            }
        }
    }

    private func liveIndicator(active: Bool, icon: String, label: String, activeColor: Color) -> some View {
        HStack(spacing: 3) {
            Circle()
                .fill(active ? activeColor : Color.secondary.opacity(0.3))
                .frame(width: 6, height: 6)
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundColor(active ? activeColor : .secondary)
        }
        .help(active ? "\(label) is in use" : "\(label) not in use")
    }

    // MARK: - Category Picker

    private var categoryPicker: some View {
        HStack(spacing: 4) {
            ForEach(PrivacyCategory.allCases, id: \.self) { cat in
                let isSelected = selectedCategory == cat
                Button {
                    selectedCategory = cat
                } label: {
                    Text(cat.rawValue)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity)
                        .foregroundColor(isSelected ? .white : Color(white: 0.6))
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isSelected ? settings.theme.accent.opacity(0.55) : Color.secondary.opacity(0.1))
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Overview

    private enum Element: String, TabElement {
        case sensors, network, diskAccess

        static let orderKey = "privacyTabOrder"

        func isDivided(from previous: Element?) -> Bool { previous != nil }
    }

    private var overviewContent: some View {
        RearrangeableStack(Element.self, isShown: { $0 != .diskAccess || !snapshot.hasFDA }) { element in
            switch element {
            case .sensors: sensors
            case .network: networkSummary
            case .diskAccess: fdaPrompt
            }
        }
    }

    /// Camera and microphone status.
    private var sensors: some View {
        HStack(spacing: 12) {
            statusCard(
                icon: "video.fill",
                title: "Camera",
                active: snapshot.cameraActive,
                activeColor: .red
            )
            statusCard(
                icon: "mic.fill",
                title: "Microphone",
                active: snapshot.microphoneActive,
                activeColor: .orange
            )
        }
    }

    private var networkSummary: some View {
        VStack(spacing: 10) {
            // Network summary
            HStack {
                Image(systemName: "network")
                    .font(.callout)
                    .foregroundColor(settings.theme.accent)
                Text("Active Network")
                    .font(.callout.weight(.medium))
                Spacer()
                Text("\(snapshot.networkConnections.count) apps")
                    .font(.callout.weight(.semibold))
                    .foregroundColor(settings.theme.accent)
                Text("·")
                    .foregroundColor(.secondary)
                let totalConns = snapshot.networkConnections.reduce(0) { $0 + $1.totalConnections }
                Text("\(totalConns) connections")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }

            // Top network apps
            ForEach(Array(snapshot.networkConnections.prefix(5))) { app in
                networkAppRow(app)
            }
        }
    }

    private func statusCard(icon: String, title: String, active: Bool, activeColor: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundColor(active ? activeColor : .secondary.opacity(0.4))

            Text(title)
                .font(.system(size: 11, weight: .medium))

            Text(active ? "In Use" : "Not Active")
                .font(.system(size: 10))
                .foregroundColor(active ? activeColor : .secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(active ? activeColor.opacity(0.08) : Color.secondary.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(active ? activeColor.opacity(0.2) : Color.secondary.opacity(0.1), lineWidth: 0.5)
                )
        )
    }

    // MARK: - Network

    private var networkContent: some View {
        VStack(spacing: 8) {
            if snapshot.networkConnections.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "network.slash")
                        .font(.system(size: 24))
                        .foregroundColor(.secondary)
                    Text("No active network connections detected")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 20)
            } else {
                HStack {
                    Text("Apps with network activity")
                        .font(.callout.bold())
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("\(snapshot.networkConnections.count) apps")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                ForEach(snapshot.networkConnections) { app in
                    networkAppDetail(app)
                }
            }
        }
    }

    private func networkAppRow(_ app: AppNetworkInfo) -> some View {
        HStack(spacing: 6) {
            appIconView(pid: app.pid, name: app.name, size: 14)

            Text(app.name)
                .font(.callout)
                .lineLimit(1)

            Spacer()

            Text("\(app.totalConnections)")
                .font(.callout.monospacedDigit().weight(.semibold))
                .foregroundColor(settings.theme.accent)

            Text("conn")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
    }

    private func networkAppDetail(_ app: AppNetworkInfo) -> some View {
        let isExpanded = expandedApp == app.id

        return VStack(spacing: 0) {
            // Header — entire row is clickable
            HStack(spacing: 6) {
                appIconView(pid: app.pid, name: app.name, size: 16)

                Text(app.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)

                Text("PID \(app.pid)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundColor(.secondary)

                Spacer()

                Text("\(app.totalConnections)")
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundColor(settings.theme.accent)

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.15)) {
                    expandedApp = isExpanded ? nil : app.id
                }
            }

            if isExpanded {
                VStack(spacing: 2) {
                    ForEach(app.connections.prefix(20)) { conn in
                        HStack(spacing: 4) {
                            Text(conn.proto)
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundColor(conn.proto == "TCP" ? settings.theme.accent : settings.effectiveSecondary)
                                .frame(width: 24)

                            Text("\(conn.remoteAddress):\(conn.remotePort)")
                                .font(.system(size: 10).monospacedDigit())
                                .lineLimit(1)
                                .foregroundColor(.primary)

                            Spacer()

                            Text(conn.state)
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(conn.state == "ESTABLISHED" ? settings.theme.accent : .secondary)
                        }
                        .padding(.horizontal, 16)
                    }
                    if app.connections.count > 20 {
                        Text("+ \(app.connections.count - 20) more")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 16)
                    }
                }
                .padding(.vertical, 4)
            }

            Divider()
        }
    }

    // MARK: - Permissions (TCC)

    private var permissionsContent: some View {
        VStack(spacing: 8) {
            if !snapshot.hasFDA {
                fdaPrompt
            } else if snapshot.tccPermissions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 24))
                        .foregroundColor(settings.theme.accent)
                    Text("No permission entries found")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 20)
            } else {
                // Group by service
                let grouped = Dictionary(grouping: snapshot.tccPermissions) { $0.service }
                let sortedKeys = grouped.keys.sorted()

                ForEach(sortedKeys, id: \.self) { service in
                    if let entries = grouped[service] {
                        permissionSection(service: service, entries: entries)
                    }
                }
            }
        }
    }

    private func permissionSection(service: String, entries: [TCCPermissionEntry]) -> some View {
        let isExpanded = expandedPermission == service
        let allowed = entries.filter { $0.allowed }.count

        return VStack(spacing: 0) {
            // Header — entire row is clickable
            HStack(spacing: 6) {
                Image(systemName: permissionIcon(service))
                    .font(.callout)
                    .foregroundColor(settings.theme.accent)
                    .frame(width: 16)

                Text(service)
                    .font(.callout.weight(.medium))

                Spacer()

                Text("\(allowed)/\(entries.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(.secondary)

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.15)) {
                    expandedPermission = isExpanded ? nil : service
                }
            }

            // Expanded content
            if isExpanded {
                VStack(spacing: 2) {
                    ForEach(entries) { entry in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(entry.allowed ? settings.theme.accent : settings.theme.danger)
                                .frame(width: 5, height: 5)

                            Text(entry.appName)
                                .font(.system(size: 11))
                                .lineLimit(1)

                            Spacer()

                            Text(entry.allowed ? "Allowed" : "Denied")
                                .font(.system(size: 10))
                                .foregroundColor(entry.allowed ? settings.theme.accent : settings.theme.danger)
                        }
                        .padding(.horizontal, 26)
                        .padding(.vertical, 1)
                    }
                }
                .padding(.bottom, 4)
            }

            Divider()
        }
    }

    private var fdaPrompt: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.open.trianglebadge.exclamationmark")
                .font(.system(size: 14))
                .foregroundColor(settings.theme.warning)

            VStack(alignment: .leading, spacing: 1) {
                Text("Full Disk Access required")
                    .font(.callout.weight(.medium))
                Text("Grant FDA in System Settings to view app permissions")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button("Open Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            }
            .buttonStyle(ThemedButtonStyle(color: settings.theme.accent))
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(settings.theme.warning.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(settings.theme.warning.opacity(0.2), lineWidth: 0.5)
                )
        )
    }

    // MARK: - Helpers

    private func permissionIcon(_ service: String) -> String {
        switch service {
        case "Camera": return "video"
        case "Microphone": return "mic"
        case "Contacts": return "person.crop.circle"
        case "Calendar": return "calendar"
        case "Photos": return "photo"
        case "Screen Recording": return "rectangle.dashed.badge.record"
        case "Accessibility": return "accessibility"
        case "Full Disk Access": return "internaldrive"
        case "Location": return "location"
        case "Bluetooth": return "bluetooth"
        case "Automation": return "gearshape.2"
        case "Input Monitoring": return "keyboard"
        default: return "lock.shield"
        }
    }

    /// Show the actual app icon from the bundle, falling back to a generic icon.
    @ViewBuilder
    private func appIconView(pid: Int32, name: String, size: CGFloat) -> some View {
        let nsImage = PrivacyMonitor.appIcon(forPid: pid, name: name)
        if let nsImage {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            // Generic terminal/process icon
            Image(systemName: "terminal")
                .font(.system(size: size * 0.65))
                .foregroundColor(settings.theme.muted)
                .frame(width: size, height: size)
        }
    }
}
