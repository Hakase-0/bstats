import SwiftUI

struct MenuBarConfiguratorView: View {
    @EnvironmentObject var settings: SettingsManager
    @State private var draggingItem: WidgetType?

    private var activeTypes: Set<WidgetType> {
        Set(settings.menuBarSegments.map(\.widgetType))
    }

    private var availableTypes: [WidgetType] {
        WidgetType.allCases.filter { !activeTypes.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Active bar preview
            Text("Menu Bar")
                .font(.caption.bold())
                .foregroundColor(.secondary)

            activeBar

            // Sparkline toggles for active widgets that support them
            let sparklineWidgets = settings.menuBarSegments.enumerated().filter { $0.element.widgetType.supportsSparkline }
            if !sparklineWidgets.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(sparklineWidgets), id: \.element.id) { index, segment in
                        Toggle(isOn: Binding(
                            get: { segment.showSparkline },
                            set: { newVal in
                                var segs = settings.menuBarSegments
                                segs[index].showSparkline = newVal
                                settings.menuBarSegments = segs
                            }
                        )) {
                            Label(
                                "\(segment.widgetType.displayName) Sparkline",
                                systemImage: "chart.xyaxis.line"
                            )
                            .font(.caption)
                        }
                        .toggleStyle(.switch)
                        .tint(settings.theme.accent)
                        .controlSize(.mini)
                    }
                }
                .accentColor(settings.theme.accent)
            }

            // Available pool
            Text("Available Widgets")
                .font(.caption.bold())
                .foregroundColor(.secondary)

            availablePool
        }
    }

    // MARK: - Active Bar

    private var activeBar: some View {
        HStack(spacing: 0) {
            // Left padding to simulate macOS menu bar
            Image(systemName: "apple.logo")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .padding(.horizontal, 6)

            if settings.menuBarSegments.isEmpty {
                Text("Drag widgets here")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 8)
            }

            ForEach(Array(settings.menuBarSegments.enumerated()), id: \.element.id) { index, segment in
                ActiveSegmentView(
                    segment: segment,
                    onToggleSparkline: {
                        var segs = settings.menuBarSegments
                        segs[index].showSparkline.toggle()
                        settings.menuBarSegments = segs
                    },
                    onRemove: {
                        var segs = settings.menuBarSegments
                        segs.remove(at: index)
                        settings.menuBarSegments = segs
                    }
                )
                .onDrag {
                    draggingItem = segment.widgetType
                    return NSItemProvider(object: segment.widgetType.rawValue as NSString)
                }

                if index < settings.menuBarSegments.count - 1 {
                    Divider().frame(height: 16).padding(.horizontal, 2)
                }
            }

            Spacer()
        }
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(.bar)
                .shadow(color: .black.opacity(0.1), radius: 2)
        )
        .onDrop(of: [.plainText], delegate: ActiveBarDropDelegate(
            settings: settings,
            draggingItem: $draggingItem
        ))
    }

    // MARK: - Available Pool

    private var availablePool: some View {
        let columns = [GridItem(.adaptive(minimum: 80), spacing: 8)]
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(availableTypes) { widgetType in
                PoolWidgetView(widgetType: widgetType)
                    .onDrag {
                        draggingItem = widgetType
                        return NSItemProvider(object: widgetType.rawValue as NSString)
                    }
                    .onTapGesture {
                        // Tap to add
                        var segs = settings.menuBarSegments
                        segs.append(MenuBarSegment(widgetType: widgetType))
                        settings.menuBarSegments = segs
                    }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.05))
                .strokeBorder(Color.secondary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4]))
        )
        .onDrop(of: [.plainText], delegate: PoolDropDelegate(
            settings: settings,
            draggingItem: $draggingItem
        ))
    }
}

// MARK: - Active Segment Pill

struct ActiveSegmentView: View {
    let segment: MenuBarSegment
    var onToggleSparkline: () -> Void
    var onRemove: () -> Void
    @EnvironmentObject var settings: SettingsManager

    @State private var hovering = false

    var body: some View {
        let accent = settings.theme.accent
        return HStack(spacing: 3) {
            Image(systemName: segment.widgetType.icon)
                .font(.system(size: 9))
                .foregroundColor(accent)

            Text(segment.widgetType.displayName)
                .font(.system(size: 10).weight(.medium))

            if segment.widgetType.supportsSparkline && hovering {
                Image(systemName: segment.showSparkline ? "chart.xyaxis.line" : "chart.line.flattrend.xyaxis")
                    .font(.system(size: 10))
                    .foregroundColor(segment.showSparkline ? accent : .secondary)
                    .padding(2)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(segment.showSparkline ? accent.opacity(0.15) : Color.clear)
                    )
                    .onTapGesture(perform: onToggleSparkline)
                    .help(segment.showSparkline ? "Hide sparkline" : "Show sparkline")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(hovering ? accent.opacity(0.1) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onRemove)
        .onHover { hovering = $0 }
        .help("Click to remove")
    }
}

// MARK: - Pool Widget Pill

struct PoolWidgetView: View {
    let widgetType: WidgetType
    @EnvironmentObject var settings: SettingsManager
    @State private var hovering = false

    var body: some View {
        let accent = settings.theme.accent
        return HStack(spacing: 4) {
            Image(systemName: widgetType.icon)
                .font(.system(size: 10))
                .foregroundColor(accent)
            Text(widgetType.displayName)
                .font(.system(size: 10))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(hovering ? accent.opacity(0.12) : Color.secondary.opacity(0.08))
        )
        .onHover { hovering = $0 }
    }
}

// MARK: - Drop Delegates

struct ActiveBarDropDelegate: DropDelegate {
    let settings: SettingsManager
    @Binding var draggingItem: WidgetType?

    func performDrop(info: DropInfo) -> Bool {
        guard let providers = info.itemProviders(for: [.plainText]).first else { return false }

        providers.loadItem(forTypeIdentifier: "public.plain-text", options: nil) { data, _ in
            guard let data = data as? Data,
                  let raw = String(data: data, encoding: .utf8),
                  let widgetType = WidgetType(rawValue: raw) else { return }

            DispatchQueue.main.async {
                var segs = settings.menuBarSegments
                // If already active, this is a reorder (handled by the drag source removing it)
                if !segs.contains(where: { $0.widgetType == widgetType }) {
                    segs.append(MenuBarSegment(widgetType: widgetType))
                    settings.menuBarSegments = segs
                }
                draggingItem = nil
            }
        }
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

struct PoolDropDelegate: DropDelegate {
    let settings: SettingsManager
    @Binding var draggingItem: WidgetType?

    func performDrop(info: DropInfo) -> Bool {
        guard let providers = info.itemProviders(for: [.plainText]).first else { return false }

        providers.loadItem(forTypeIdentifier: "public.plain-text", options: nil) { data, _ in
            guard let data = data as? Data,
                  let raw = String(data: data, encoding: .utf8),
                  let widgetType = WidgetType(rawValue: raw) else { return }

            DispatchQueue.main.async {
                var segs = settings.menuBarSegments
                segs.removeAll { $0.widgetType == widgetType }
                settings.menuBarSegments = segs
                draggingItem = nil
            }
        }
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
