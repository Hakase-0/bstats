import SwiftUI

// MARK: - Metric Row

struct MetricRow: View {
    let icon: String
    let label: String
    let value: String
    let detail: String
    let progress: Double
    let tint: Color

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .frame(width: 20)
                    .foregroundColor(tint)
                Text(label)
                    .font(.callout)
                Spacer()
                HStack(spacing: 8) {
                    Text(value)
                        .font(.callout.monospacedDigit().bold())
                    Text(detail)
                        .font(.callout.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }
            UsageBar(percent: progress * 100, color: tint)
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - Usage Bar

/// Themed horizontal bar for a percentage.
///
/// Used instead of `ProgressView`, whose macOS bar ignores `.tint` in a non-key
/// window (the menu bar popover usually is one) and falls back to the system
/// accent color — blue by default. Values above 100% stay visible: the scale
/// stretches to fit, a tick marks 100%, and the part past it is drawn in the
/// overflow color.
struct UsageBar: View {
    let percent: Double
    let color: Color
    var overflowColor: Color = Color(red: 0.95, green: 0.35, blue: 0.35)
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let p = percent.isFinite ? max(percent, 0) : 0
            let scale = max(p, 100)
            let fillW = w * CGFloat(p / scale)
            let mark = w * CGFloat(100 / scale)
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.secondary.opacity(0.15))
                Rectangle().fill(color).frame(width: min(fillW, mark))
                if p > 100 {
                    Rectangle().fill(overflowColor)
                        .frame(width: fillW - mark)
                        .offset(x: mark)
                    Rectangle().fill(Color.primary.opacity(0.8))
                        .frame(width: 1.5)
                        .offset(x: mark - 0.75)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: height / 2))
        }
        .frame(height: height)
    }
}

// MARK: - Sparkline

struct SparklineView: View {
    let data: [Double]
    let height: CGFloat
    let color: Color
    /// Smallest vertical range shown. Without it the graph auto-zooms to the data,
    /// so a 99↔100% wobble is drawn as a full-height zigzag.
    var minSpan: Double = 1
    /// Upper bound the zoomed window may not extend past (e.g. 100 for percentages)
    /// unless the data itself exceeds it. The floor is always 0.
    var upperLimit: Double? = nil
    /// When set, the min and max snap outward to multiples of this (e.g. 1000 →
    /// 1000–2000 RPM) so the axis shows round numbers.
    var snapStep: Double? = nil
    var formatValue: ((Double) -> String)? = nil
    @EnvironmentObject var settings: SettingsManager

    private let labelWidth: CGFloat = 38

    /// Visible y-range: the data's min…max, widened to `minSpan` around its middle
    /// and kept within 0…upperLimit.
    private var bounds: (lo: Double, hi: Double) {
        let dMax = data.max() ?? 1, dMin = data.min() ?? 0
        var hi = max(dMax, 1), lo = dMin
        if hi - lo < minSpan {
            let mid = (hi + lo) / 2
            hi = mid + minSpan / 2
            lo = mid - minSpan / 2
            let top = max(upperLimit ?? .infinity, dMax)
            if hi > top { lo -= hi - top; hi = top }
            if lo < 0 { hi = min(hi - lo, top); lo = 0 }
        }
        if let step = snapStep, step > 0 {
            lo = max((lo / step).rounded(.down) * step, 0)
            hi = (hi / step).rounded(.up) * step
            if hi <= lo { hi = lo + step }
            return (lo, hi)
        }
        return (lo, max(hi, lo + 1))
    }

    var body: some View {
        HStack(spacing: 4) {
            // Y-axis labels (outside the graph)
            if let fmt = formatValue {
                let (minVal, maxVal) = bounds
                VStack {
                    Text(fmt(maxVal))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(fmt(minVal))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(.secondary)
                }
                .frame(width: labelWidth)
            }

            // Chart area
            GeometryReader { geo in
                if data.count >= 2 {
                    let (minVal, maxVal) = bounds
                    let range = maxVal - minVal

                    RoundedRectangle(cornerRadius: 4)
                        .fill(settings.graphBackground.color)

                    Path { path in
                        for (index, value) in data.enumerated() {
                            let x = geo.size.width * CGFloat(index) / CGFloat(data.count - 1)
                            let y = geo.size.height * (1 - CGFloat((value - minVal) / range))

                            if index == 0 {
                                path.move(to: CGPoint(x: x, y: y))
                            } else {
                                path.addLine(to: CGPoint(x: x, y: y))
                            }
                        }
                    }
                    .stroke(color, lineWidth: 1.5)

                    // Filled area
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: geo.size.height))
                        for (index, value) in data.enumerated() {
                            let x = geo.size.width * CGFloat(index) / CGFloat(data.count - 1)
                            let y = geo.size.height * (1 - CGFloat((value - minVal) / range))
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                        path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [color.opacity(0.3), color.opacity(0.05)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                } else {
                    // Not enough data
                    RoundedRectangle(cornerRadius: 4)
                        .fill(settings.graphBackground.color)
                        .overlay(
                            Text("Collecting data...")
                                .font(.callout)
                                .foregroundColor(.secondary)
                        )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .frame(height: height)
    }
}

// MARK: - Process Icon

/// Returns the app icon for a process name, or a generic gear icon if not found.
/// Looks up the running NSRunningApplication list, then falls back to
/// searching /Applications and /System/Applications.
struct ProcessIconView: View {
    let processName: String
    let size: CGFloat

    var body: some View {
        Image(nsImage: Self.icon(for: processName))
            .resizable()
            .frame(width: size, height: size)
    }

    private static var iconCache: [String: NSImage] = [:]

    static func icon(for name: String) -> NSImage {
        if let cached = iconCache[name] { return cached }

        let icon = thumbnail(lookupIcon(for: name))
        iconCache[name] = icon
        return icon
    }

    /// A 16 pt (32 px) bitmap of an icon. App icons carry representations up to
    /// 1024 px; drawing those at 16 pt meant resampling a large image for every
    /// row on every refresh and scroll.
    static func thumbnail(_ image: NSImage, points: CGFloat = 16) -> NSImage {
        let px = Int(points * 2)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return image }
        rep.size = NSSize(width: points, height: points)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: points, height: points))
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: rep.size)
        out.addRepresentation(rep)
        return out
    }

    private static func lookupIcon(for name: String) -> NSImage {
        let lowerName = name.lowercased()

        // Check running apps first
        for app in NSWorkspace.shared.runningApplications {
            let bundleName = app.localizedName?.lowercased() ?? ""
            let execName = app.executableURL?.lastPathComponent.lowercased() ?? ""
            if bundleName == lowerName || execName == lowerName {
                if let icon = app.icon { return icon }
            }
        }

        // Search common app directories
        let searchDirs = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            "/Applications/Utilities",
        ]
        for dir in searchDirs {
            if let contents = try? FileManager.default.contentsOfDirectory(atPath: dir) {
                for item in contents where item.hasSuffix(".app") {
                    let appName = (item as NSString).deletingPathExtension.lowercased()
                    if appName == lowerName || appName.contains(lowerName) || lowerName.contains(appName) {
                        let path = "\(dir)/\(item)"
                        let icon = NSWorkspace.shared.icon(forFile: path)
                        return icon
                    }
                }
            }
        }

        // Fallback: generic executable icon
        return NSWorkspace.shared.icon(for: .executable)
    }
}

// MARK: - Bluetooth Icon

/// The official Bluetooth rune logo as a filled SwiftUI Shape.
/// Path data sourced from UXWing (public domain, no attribution required).
/// Original viewBox: 0 0 2070 3333
struct BluetoothIcon: Shape {
    func path(in rect: CGRect) -> Path {
        // Scale from SVG coordinates (2070 × 3333) to the given rect
        let sx = rect.width / 2070.0
        let sy = rect.height / 3333.0
        let ox = rect.minX
        let oy = rect.minY

        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * sx, y: oy + y * sy)
        }

        var p = Path()
        // Main shape
        p.move(to: pt(789, 1064))
        p.addLine(to: pt(789, 0))
        p.addLine(to: pt(2070, 1012))
        p.addLine(to: pt(1368, 1655))
        p.addLine(to: pt(2070, 2316))
        p.addLine(to: pt(778, 3334))
        p.addLine(to: pt(790, 2211))
        p.addLine(to: pt(246, 2743))
        p.addLine(to: pt(0, 2509))
        p.addLine(to: pt(789, 1772))
        p.addLine(to: pt(789, 1509))
        p.addLine(to: pt(5, 778))
        p.addLine(to: pt(251, 527))
        p.addLine(to: pt(789, 1064))
        p.closeSubpath()
        // Upper-right notch
        p.move(to: pt(1133, 712))
        p.addLine(to: pt(1496, 1017))
        p.addLine(to: pt(1133, 1309))
        p.addLine(to: pt(1133, 712))
        p.closeSubpath()
        // Lower-right notch
        p.move(to: pt(1133, 2016))
        p.addLine(to: pt(1496, 2321))
        p.addLine(to: pt(1133, 2613))
        p.addLine(to: pt(1133, 2016))
        p.closeSubpath()
        return p
    }
}

/// A View wrapper that renders the Bluetooth icon with a given size and color,
/// matching the visual weight of SF Symbol icons.
struct BluetoothIconView: View {
    var size: CGFloat = 12
    var color: Color = .primary

    // The SVG's native aspect ratio: 2070 / 3333 ≈ 0.621
    private let aspect: CGFloat = 2070.0 / 3333.0

    var body: some View {
        BluetoothIcon()
            .fill(color, style: FillStyle(eoFill: true))
            .aspectRatio(aspect, contentMode: .fit)
            .frame(height: size)
    }
}

// MARK: - Byte Formatting (global helper)

/// Byte count from a measured Double (graph values). Clamps negatives, NaN/∞ and
/// absurd values instead of trapping on the UInt64 conversion.
func formatBytes(_ bytes: Double) -> String {
    guard bytes.isFinite, bytes > 0 else { return formatBytes(UInt64(0)) }
    return formatBytes(UInt64(min(bytes, 1e18)))
}

func formatBytes(_ bytes: UInt64) -> String {
    let tb = 1_099_511_627_776.0
    let gb = 1_073_741_824.0
    let mb = 1_048_576.0
    let val = Double(bytes)
    if val >= tb {
        return String(format: "%.1f TB", val / tb)
    } else if val >= gb {
        // Show one decimal for < 10 GB, zero decimals for >= 10 GB
        if val >= 10 * gb {
            return String(format: "%.0f GB", val / gb)
        }
        return String(format: "%.1f GB", val / gb)
    } else if val >= mb {
        return String(format: "%.1f MB", val / mb)
    } else if val >= 1024 {
        return String(format: "%.1f KB", val / 1024)
    }
    return "\(bytes) B"
}

// MARK: - Themed Button

/// Button drawn in the theme's colors.
///
/// Used instead of `.borderedProminent` / `.bordered`, which in the menu bar
/// popover (a non-key window) ignore `.tint` and render in the system accent or
/// flat gray, and whose `.small` control size makes them shorter than the text
/// around them.
struct ThemedButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }
    var color: Color
    var kind: Kind = .primary

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, color: color, kind: kind)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        let color: Color
        let kind: Kind
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let primary = kind == .primary
            configuration.label
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(minWidth: 56)
                .foregroundColor(primary ? color.readableText : .primary)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(primary ? color : Color.secondary.opacity(0.15))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.black.opacity(configuration.isPressed ? 0.15 : 0))
                )
                .contentShape(RoundedRectangle(cornerRadius: 6))
                .opacity(isEnabled ? 1 : 0.4)
        }
    }
}

extension Color {
    /// Black or white, whichever reads better on this color.
    var readableText: Color {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return .white }
        let lum = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
        return lum > 0.6 ? .black : .white
    }
}

// MARK: - Temperature Graph

/// Titled temperature history (data in °C, labels in the user's unit).
struct TemperatureGraph: View {
    let title: String
    let data: [Double]
    @EnvironmentObject var settings: SettingsManager

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.callout.bold())
                .foregroundColor(.secondary)
            SparklineView(data: data, height: 50, color: settings.theme.warning, minSpan: 5) { v in
                settings.formatTemp(v)
            }
        }
    }
}

// MARK: - Process List Expansion

enum ProcessList {
    /// Rows shown before "Show all"
    static let collapsed = 10
    /// Most rows the monitors collect for "Show all"
    static let max = 100
}

extension Array {
    /// The rows to display for a collapsible process list.
    func shown(expanded: Bool) -> [Element] {
        expanded ? self : Array(prefix(ProcessList.collapsed))
    }
}

/// "Show all (N)" / "Show less" toggle under a process list; hidden when the
/// list already fits.
struct ShowAllButton: View {
    @Binding var expanded: Bool
    let total: Int
    let color: Color

    var body: some View {
        if total > ProcessList.collapsed {
            Button { expanded.toggle() } label: {
                HStack(spacing: 4) {
                    Text(expanded ? "Show less" : "Show all (\(total))")
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
                .font(.callout)
                .foregroundColor(color)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
