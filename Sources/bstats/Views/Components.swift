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

    // Drawn in a Canvas rather than laid out with a GeometryReader: a
    // GeometryReader re-runs its content whenever its position changes, which
    // inside a ScrollView is every frame of scrolling (×18 bars on the CPU tab).
    var body: some View {
        let p = percent.isFinite ? max(percent, 0) : 0
        let color = color, overflowColor = overflowColor, height = height
        Canvas { ctx, size in
            let w = size.width
            let scale = max(p, 100)
            let fillW = w * CGFloat(p / scale)
            let mark = w * CGFloat(100 / scale)
            ctx.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: height / 2))
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.secondary.opacity(0.15)))
            ctx.fill(Path(CGRect(x: 0, y: 0, width: min(fillW, mark), height: size.height)), with: .color(color))
            if p > 100 {
                ctx.fill(Path(CGRect(x: mark, y: 0, width: fillW - mark, height: size.height)), with: .color(overflowColor))
                ctx.fill(Path(CGRect(x: mark - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(.primary.opacity(0.8)))
            }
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

            // Chart area — a Canvas, not a GeometryReader (see UsageBar)
            if data.count >= 2 {
                let (minVal, maxVal) = bounds
                let data = data, color = color, background = settings.graphBackground.color
                Canvas { ctx, size in
                    let range = maxVal - minVal
                    let step = size.width / CGFloat(data.count - 1)
                    func y(_ v: Double) -> CGFloat { size.height * (1 - CGFloat((v - minVal) / range)) }

                    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(background))

                    var line = Path()
                    for (i, v) in data.enumerated() {
                        let pt = CGPoint(x: step * CGFloat(i), y: y(v))
                        if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                    }
                    var area = line
                    area.addLine(to: CGPoint(x: size.width, y: size.height))
                    area.addLine(to: CGPoint(x: 0, y: size.height))
                    area.closeSubpath()
                    ctx.fill(area, with: .linearGradient(
                        Gradient(colors: [color.opacity(0.3), color.opacity(0.05)]),
                        startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                    ctx.stroke(line, with: .color(color), lineWidth: 1.5)
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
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

// MARK: - Process Row

/// One read-only process row. Every input is display-ready (formatted text,
/// resolved colors), so when a poll doesn't change what a row shows, the
/// Equatable check (`.equatable()` at the call site) skips its body and text
/// layout. Rows are not hit-tested, which keeps scrolling long lists cheap.
struct ProcessRow: View, Equatable {
    struct Column: Equatable {
        var text: String
        var width: CGFloat
        var color: Color = .secondary
    }

    let name: String
    let columns: [Column]

    static let height: CGFloat = 16

    // One Canvas per row instead of ~8 nested views (stack, icon, texts, frames,
    // spacer). While scrolling, SwiftUI re-measures the scroll view's content on
    // every frame, and that cost scales with the number of views; a Canvas is a
    // single fixed-height leaf, and it only redraws when its inputs change.
    var body: some View {
        let icon = Image(nsImage: ProcessIconView.icon(for: name))
        let name = name, columns = columns
        Canvas { ctx, size in
            let h = size.height
            let midY = h / 2
            ctx.draw(icon, in: CGRect(x: 4, y: (h - 16) / 2, width: 16, height: 16))

            // Value columns, right-aligned, from the trailing edge
            var x = size.width - 4
            for column in columns.reversed() {
                let text = ctx.resolve(Text(column.text).font(.callout.monospacedDigit()).foregroundColor(column.color))
                ctx.draw(text, at: CGPoint(x: x, y: midY), anchor: .trailing)
                x -= column.width + 6
            }

            // Name fills what's left, truncated with an ellipsis
            let nameX: CGFloat = 4 + 16 + 6
            ctx.draw(Self.truncated(name, width: x - nameX, in: ctx), at: CGPoint(x: nameX, y: midY), anchor: .leading)
        }
        .frame(height: Self.height)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(([name] + columns.map(\.text)).joined(separator: ", "))
    }

    private static func truncated(_ string: String, width: CGFloat, in ctx: GraphicsContext) -> GraphicsContext.ResolvedText {
        func resolve(_ s: String) -> GraphicsContext.ResolvedText { ctx.resolve(Text(s).font(.callout)) }
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let full = resolve(string)
        guard width > 0, full.measure(in: unbounded).width > width else { return full }
        // Longest prefix that fits with "…" (binary search on characters)
        let chars = Array(string)
        var lo = 0, hi = chars.count
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if resolve(String(chars[..<mid]) + "…").measure(in: unbounded).width <= width { lo = mid } else { hi = mid - 1 }
        }
        return resolve(String(chars[..<lo]) + "…")
    }
}

/// Process rows. A plain VStack, not a LazyVStack: with up to 100 single-Canvas
/// rows, eager layout is cheap, whereas a lazy stack re-places its rows on every
/// scroll frame (measured: ~26% CPU scrolling vs ~17% eager, before the Canvas rows).
struct ProcessRows<Item: Identifiable>: View {
    let items: [Item]
    let row: (Item) -> ProcessRow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                row(item).equatable()
            }
        }
    }
}

// MARK: - Cached Date Formatters

/// DateFormatter is expensive to create (it loads locale and calendar data), and
/// views were creating one per render. Formatting with a shared instance is
/// thread-safe; the cache itself is lock-guarded.
enum CachedDateFormatter {
    private static var cache: [String: DateFormatter] = [:]
    private static let lock = NSLock()

    static func formatter(_ format: String) -> DateFormatter {
        lock.lock(); defer { lock.unlock() }
        if let f = cache[format] { return f }
        let f = DateFormatter()
        f.dateFormat = format
        cache[format] = f
        return f
    }

    static func string(_ date: Date, format: String) -> String {
        formatter(format).string(from: date)
    }
}

// MARK: - Flow Layout

/// Packs views left to right, wrapping to a new row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    /// Between rows; the same as `spacing` unless set.
    var rowSpacing: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, origin) in zip(subviews, arrange(subviews, width: bounds.width).origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for size in subviews.map({ $0.sizeThatFits(.unspecified) }) {
            // The half point absorbs rounding, so a row measured as fitting still fits when placed
            if x > 0, x + size.width > width + 0.5 {
                x = 0
                y += rowHeight + (rowSpacing ?? spacing)
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            maxX = max(maxX, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (origins, CGSize(width: maxX, height: y + rowHeight))
    }
}
