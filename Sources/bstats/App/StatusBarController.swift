import AppKit
import SwiftUI
import Combine

class StatusBarController: NSObject, ObservableObject {
    private var statusItem: NSStatusItem
    private var popover: NSPopover
    private var cancellables = Set<AnyCancellable>()
    private let aggregator: MonitorAggregator
    private let settings: SettingsManager
    private let weather: WeatherService

    init(aggregator: MonitorAggregator, settings: SettingsManager, weather: WeatherService) {
        self.aggregator = aggregator
        self.settings = settings
        self.weather = weather
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()

        super.init()

        popover.contentSize = NSSize(width: settings.popoverWidth, height: settings.popoverHeight)
        popover.behavior = settings.closeOnClickOutside ? .transient : .applicationDefined
        popover.animates = true

        let contentView = MainPopoverView(aggregator: aggregator, weatherService: weather)
            .environmentObject(settings)
            .environmentObject(weather)

        let hosting = NSHostingController(rootView: contentView)
        hosting.sizingOptions = []   // size is driven explicitly below
        popover.contentViewController = hosting

        // Edge-drag resizing: follow the pointer without the popover's resize animation
        NotificationCenter.default.publisher(for: .popoverSizeChanged)
            .compactMap { $0.object as? NSSize }
            .sink { [weak self] size in
                guard let self else { return }
                let animates = self.popover.animates
                self.popover.animates = false
                self.popover.contentSize = size
                self.popover.animates = animates
            }
            .store(in: &cancellables)

        if let button = statusItem.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
            button.setAccessibilityLabel("bstats")
            menuBarView.frame = button.bounds
            menuBarView.autoresizingMask = [.width, .height]
            button.addSubview(menuBarView)
            updateStatusBar(snapshot: aggregator.menuBarSnapshot.value)
        }

        aggregator.menuBarSnapshot
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] snapshot in
                self?.updateStatusBar(snapshot: snapshot)
            }
            .store(in: &cancellables)

        aggregator.setMenuBarShowsGPU(settings.menuBarSegments.contains { $0.widgetType == .gpu })

        // Detect popover closing via transient behavior (click outside)
        NotificationCenter.default.publisher(for: NSPopover.didCloseNotification, object: popover)
            .sink { [weak self] _ in
                self?.aggregator.setPopoverVisible(false)
                self?.settings.isPopoverVisibleForRGB = false
            }
            .store(in: &cancellables)

        // React to close-on-click-outside setting changes
        // Use a debounce to avoid constant popover behavior changes
        settings.objectWillChange
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                // Redraw so theme / widget changes show up immediately
                self.updateStatusBar(snapshot: self.aggregator.menuBarSnapshot.value)
                self.aggregator.setMenuBarShowsGPU(self.settings.menuBarSegments.contains { $0.widgetType == .gpu })
                let newBehavior: NSPopover.Behavior = self.settings.closeOnClickOutside ? .transient : .applicationDefined
                if self.popover.behavior != newBehavior {
                    self.popover.behavior = newBehavior
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Status Bar Update

    /// Fingerprint of what's currently drawn in the menu bar. Every image swap
    /// makes the system MenuBarAgent re-composite (and possibly re-lay out) the
    /// menu bar, so skip the swap when nothing visible changed.
    private var lastRenderSignature: String?

    /// Histories the menu bar graphs were last drawn from. Graphs advance every
    /// ~3 s while the numbers keep the poll rate: with a sparkline shown, the
    /// shifting history otherwise changes the pixels — and costs a menu bar
    /// redraw — on every single poll.
    private var graphSource: SystemSnapshot?
    private var lastGraphRefresh: TimeInterval = 0
    private static let graphRefreshInterval: TimeInterval = 2.9

    private func updateStatusBar(snapshot: SystemSnapshot) {
        guard let button = statusItem.button else { return }

        var snapshot = snapshot
        let now = ProcessInfo.processInfo.systemUptime
        if let source = graphSource, settings.updateInterval < 2,
           now - lastGraphRefresh < Self.graphRefreshInterval {
            snapshot.cpuHistory = source.cpuHistory
            snapshot.gpuHistory = source.gpuHistory
            snapshot.memoryHistory = source.memoryHistory
            snapshot.networkDownHistory = source.networkDownHistory
            snapshot.networkUpHistory = source.networkUpHistory
            snapshot.powerHistory = source.powerHistory
        } else {
            graphSource = snapshot
            lastGraphRefresh = now
        }

        let segments = buildSegments(snapshot: snapshot)
        let signature = renderSignature(segments)
        guard signature != lastRenderSignature else { return }
        lastRenderSignature = signature

        // Configure once; never clear the image first. Setting image = nil collapsed
        // the variable-width item to zero and forced a menu bar relayout, then a
        // second one when the new image arrived.
        if !button.title.isEmpty { button.title = "" }
        if button.imagePosition != .imageLeading { button.imagePosition = .imageLeading }

        if segments.isEmpty {
            menuBarView.image = nil
            if statusItem.length != NSStatusItem.variableLength { statusItem.length = NSStatusItem.variableLength }
            if button.image == nil {
                button.image = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent",
                                       accessibilityDescription: "bstats")
            }
        } else {
            // Fixed length + a subview that's only marked for display. Swapping
            // button.image invalidated the button's intrinsic size, so every update
            // ran a layout pass in the status bar window; now the item is resized
            // only when the rendered width actually changes.
            if button.image != nil { button.image = nil }
            let image = renderSegments(segments)
            let length = ceil(image.size.width) + 2 * Self.itemPadding
            if statusItem.length != length { statusItem.length = length }
            menuBarView.image = image
        }
    }

    /// Horizontal padding NSStatusBarButton adds around an image (measured: 8 pt).
    private static let itemPadding: CGFloat = 8
    private let menuBarView = StatusContentView()

    /// Draws the rendered menu bar image. Clicks pass through to the button.
    private final class StatusContentView: NSView {
        var image: NSImage? { didSet { needsDisplay = true } }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let image else { return }
            var size = image.size
            if size.height > bounds.height, size.height > 0 {  // scale down like the button did
                size = NSSize(width: size.width * bounds.height / size.height, height: bounds.height)
            }
            let origin = NSPoint(x: ((bounds.width - size.width) / 2).rounded(),
                                 y: ((bounds.height - size.height) / 2).rounded())
            image.draw(in: NSRect(origin: origin, size: size))
        }
    }

    /// Cheap description of everything that affects the rendered pixels:
    /// text, graph bar heights quantized to the ~20 px graph height, colors, font.
    private func renderSignature(_ segments: [Segment]) -> String {
        var sig = "\(settings.menuBarFont.fontName)|\(settings.menuBarFont.pointSize)|"
            + "\(settings.menuBarTextColor.rawValue)|\(settings.graphBackground.rawValue)"
        for seg in segments {
            sig += "#\(seg.widgetType?.rawValue ?? "")|\(seg.label ?? "")|\(seg.text)"
            if let rows = seg.stackedRows { sig += rows.map { $0.number + $0.suffix }.joined(separator: ",") }
            if let icon = seg.icon { sig += "|i\(icon.accessibilityDescription ?? "")" }
            for g in seg.graphs ?? [] {
                let maxV = max(g.maxValue, 1)
                sig += "|g\(g.color.description)"
                for v in g.data.suffix(40) { sig += ",\(Int((min(v / maxV, 1) * 20).rounded()))" }
            }
        }
        return sig
    }

    // MARK: - Segment Building

    private struct StackedRow {
        var number: String   // right-aligned portion (e.g. "12.3G")
        var suffix: String   // left-aligned portion (e.g. "used")
    }

    private enum GraphStyle {
        case sparkline
        case barChart
    }

    private struct GraphSeries {
        var data: [Double]
        var maxValue: Double
        var color: NSColor
    }

    private struct Segment {
        var widgetType: WidgetType?  // used to compute fixed width
        var label: String?  // small label above value (e.g. "CPU", "MEM")
        var text: String    // main value text
        var icon: NSImage?  // SF Symbol rendered as NSImage
        var graphs: [GraphSeries]?
        var graphStyle: GraphStyle = .sparkline
        var stackedRows: [StackedRow]?  // if set, renders rows with right-aligned numbers + left-aligned labels
    }

    /// Theme colors as NSColors for menu bar drawing (matches the popover:
    /// accent = CPU / primary series, secondary = GPU / upload, tertiary = memory)
    private var themeNS: (accent: NSColor, secondary: NSColor, tertiary: NSColor) {
        let t = settings.theme
        return (NSColor(t.accent),
                NSColor(settings.effectiveSecondary),
                NSColor(settings.effectiveTertiary))
    }

    private func buildSegments(snapshot: SystemSnapshot) -> [Segment] {
        settings.menuBarSegments.compactMap { seg in
            segmentFor(seg, snapshot: snapshot)
        }
    }

    private func segmentFor(_ seg: MenuBarSegment, snapshot: SystemSnapshot) -> Segment {
        switch seg.widgetType {
        case .cpu:
            return Segment(
                widgetType: .cpu,
                label: "CPU",
                text: String(format: "%.0f%%", snapshot.cpuUsage),
                graphs: seg.showSparkline && snapshot.cpuHistory.count >= 2
                    ? [GraphSeries(data: snapshot.cpuHistory, maxValue: percentScale(snapshot.cpuHistory), color: themeNS.accent)] : nil
            )
        case .memory:
            let used = Double(snapshot.memoryUsed) / 1_073_741_824
            let free = Double(snapshot.memoryTotal - snapshot.memoryUsed) / 1_073_741_824
            return Segment(
                widgetType: .memory,
                label: nil,
                text: "",
                graphs: seg.showSparkline && snapshot.memoryHistory.count >= 2
                    ? [GraphSeries(data: snapshot.memoryHistory, maxValue: percentScale(snapshot.memoryHistory), color: themeNS.tertiary)] : nil,
                stackedRows: [
                    StackedRow(number: String(format: "%.1fG", used), suffix: " used"),
                    StackedRow(number: String(format: "%.1fG", free), suffix: " free"),
                ]
            )
        case .gpu:
            return Segment(
                widgetType: .gpu,
                label: "GPU",
                text: String(format: "%.0f%%", snapshot.gpuUsage),
                graphs: seg.showSparkline && snapshot.gpuHistory.count >= 2
                    ? [GraphSeries(data: snapshot.gpuHistory, maxValue: percentScale(snapshot.gpuHistory), color: themeNS.secondary)] : nil
            )
        case .network:
            let hasDown = snapshot.networkDownHistory.count >= 2
            let hasUp = snapshot.networkUpHistory.count >= 2
            let sharedMax = max(
                snapshot.networkDownHistory.max() ?? 1,
                snapshot.networkUpHistory.max() ?? 1,
                1
            )
            var netGraphs: [GraphSeries] = []
            if seg.showSparkline {
                if hasDown { netGraphs.append(GraphSeries(data: snapshot.networkDownHistory, maxValue: sharedMax, color: themeNS.accent)) }
                if hasUp { netGraphs.append(GraphSeries(data: snapshot.networkUpHistory, maxValue: sharedMax, color: themeNS.secondary)) }
            }
            return Segment(
                widgetType: .network,
                label: nil,
                text: "",
                graphs: netGraphs.isEmpty ? nil : netGraphs,
                stackedRows: [
                    StackedRow(number: "↓", suffix: formatRate(snapshot.downloadRate)),
                    StackedRow(number: "↑", suffix: formatRate(snapshot.uploadRate)),
                ]
            )
        case .battery:
            return Segment(
                widgetType: .battery,
                label: "BAT",
                text: String(format: "%.0f%%", snapshot.batteryLevel)
                    + (snapshot.isCharging ? "⚡" : snapshot.isPluggedIn ? "\u{23F8}\u{FE0E}" : "")  // ⏸ (text style) = plugged in, not charging
            )
        case .weather:
            let w = weather.weather
            if w.isAvailable {
                let icon = NSImage(systemSymbolName: w.conditionIcon, accessibilityDescription: w.conditionText)
                return Segment(widgetType: .weather, text: settings.formatTemp(w.temperature), icon: icon)
            } else {
                return Segment(widgetType: .weather, text: "--")
            }
        case .temperature:
            return Segment(
                widgetType: .temperature,
                text: settings.formatTemp(snapshot.cpuTemperature),
                graphs: seg.showSparkline && snapshot.cpuHistory.count >= 2
                    ? [GraphSeries(data: snapshot.cpuHistory, maxValue: 100, color: themeNS.accent)] : nil
            )
        case .power:
            // Total system power (SMC PSTR) with a sparkline of recent draw
            let w = snapshot.systemPower
            let text = w <= 0 ? "--" : w < 10 ? String(format: "%.1fW", w) : String(format: "%.0fW", w)
            let hist = snapshot.powerHistory
            return Segment(
                widgetType: .power,
                label: "pwr",
                text: text,
                graphs: seg.showSparkline && hist.count >= 2
                    // Auto-scale with 20% headroom; floor at 10 W so idle noise stays flat
                    ? [GraphSeries(data: hist, maxValue: max((hist.max() ?? 0) * 1.2, 10),
                                   color: NSColor(settings.theme.warning))] : nil
            )
        case .disk:
            return Segment(
                widgetType: .disk,
                label: formatBytes(snapshot.diskUsed),
                text: formatBytes(snapshot.diskTotal)
            )
        }
    }

    // MARK: - Rendering

    private func renderSegments(_ segments: [Segment]) -> NSImage {
        let font = settings.menuBarFont
        let textColor = settings.menuBarTextColor.nsColor
        let fontSize = font.pointSize
        let stackedSize = fontSize * 0.72
        let labelFont = NSFont.monospacedDigitSystemFont(ofSize: stackedSize, weight: .regular)
        let smallFont = NSFont.monospacedDigitSystemFont(ofSize: stackedSize, weight: .regular)

        let mainAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: textColor
        ]
        let stackedAttrs: [NSAttributedString.Key: Any] = [
            .font: smallFont,
            .foregroundColor: textColor
        ]

        let graphWidth: CGFloat = 40
        let graphHeight: CGFloat = 22
        let iconSize: CGFloat = fontSize + 2
        let gap: CGFloat = 2
        let sectionGap: CGFloat = 6

        // Measure total width
        var totalWidth: CGFloat = 0
        for (i, seg) in segments.enumerated() {
            if i > 0 { totalWidth += sectionGap }
            if seg.graphs != nil {
                totalWidth += graphWidth + gap
            }
            if seg.icon != nil {
                totalWidth += iconSize + gap
            }
            totalWidth += self.fixedWidthForSegment(seg, mainAttrs: mainAttrs, labelAttrs: labelAttrs, stackedAttrs: stackedAttrs)
        }

        let height: CGFloat = max(fontSize + 6, 22)

        let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { rect in
            var x: CGFloat = 0

            for (i, seg) in segments.enumerated() {
                if i > 0 { x += sectionGap }

                // Draw graph(s)
                if let series = seg.graphs {
                    let graphY = (rect.height - graphHeight) / 2
                    let graphRect = NSRect(x: x, y: graphY, width: graphWidth, height: graphHeight)
                    switch seg.graphStyle {
                    case .barChart:
                        if let s = series.first {
                            self.drawMiniBarChart(in: graphRect, data: s.data, maxValue: s.maxValue, color: s.color)
                        }
                    case .sparkline:
                        self.drawMiniSparklines(in: graphRect, series: series)
                    }
                    x += graphWidth + gap
                }

                // Draw icon
                if let icon = seg.icon {
                    let config = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .regular)
                    let configured = icon.withSymbolConfiguration(config) ?? icon
                    let iconRect = NSRect(
                        x: x,
                        y: (rect.height - iconSize) / 2,
                        width: iconSize,
                        height: iconSize
                    )
                    configured.draw(in: iconRect)
                    x += iconSize + gap
                }

                // Draw text content
                let fixedW = self.fixedWidthForSegment(seg, mainAttrs: mainAttrs, labelAttrs: labelAttrs, stackedAttrs: stackedAttrs)

                if let rows = seg.stackedRows {
                    // Draw rows with right-aligned numbers and left-aligned suffixes
                    let lineH = ("0" as NSString).size(withAttributes: stackedAttrs).height
                    let totalH = lineH * CGFloat(rows.count)
                    var textY = (rect.height + totalH) / 2

                    // Find the max number width for right-alignment
                    let maxNumW = rows.map { ($0.number as NSString).size(withAttributes: stackedAttrs).width }.max() ?? 0

                    for row in rows {
                        textY -= lineH
                        let numW = (row.number as NSString).size(withAttributes: stackedAttrs).width
                        let numX = x + (maxNumW - numW)  // right-align numbers
                        (row.number as NSString).draw(at: NSPoint(x: numX, y: textY), withAttributes: stackedAttrs)
                        let suffixX = x + maxNumW  // suffix starts right after number column
                        (row.suffix as NSString).draw(at: NSPoint(x: suffixX, y: textY), withAttributes: stackedAttrs)
                    }

                    x += fixedW
                } else if seg.label != nil {
                    var drawOps: [(String, [NSAttributedString.Key: Any], CGFloat)] = []

                    if let label = seg.label {
                        let labelSize = (label as NSString).size(withAttributes: labelAttrs)
                        drawOps.append((label, labelAttrs, labelSize.height))
                    }

                    // Only take first line of text for the value row
                    let valueLine = seg.text.components(separatedBy: "\n").first ?? seg.text
                    if !valueLine.isEmpty {
                        let lineSize = (valueLine as NSString).size(withAttributes: stackedAttrs)
                        drawOps.append((valueLine, stackedAttrs, lineSize.height))
                    }

                    let totalTextHeight = drawOps.reduce(CGFloat(0)) { $0 + $1.2 }
                    var textY = (rect.height + totalTextHeight) / 2

                    for (str, attrs, lineH) in drawOps {
                        textY -= lineH
                        let lineWidth = (str as NSString).size(withAttributes: attrs).width
                        let lineX = x + (fixedW - lineWidth) / 2  // center each line in fixed width
                        (str as NSString).draw(at: NSPoint(x: lineX, y: textY), withAttributes: attrs)
                    }

                    x += fixedW
                } else if !seg.text.isEmpty {
                    let textSize = (seg.text as NSString).size(withAttributes: mainAttrs)
                    let textY = (rect.height - textSize.height) / 2
                    let textX = x + (fixedW - textSize.width) / 2  // center in fixed width
                    (seg.text as NSString).draw(at: NSPoint(x: textX, y: textY), withAttributes: mainAttrs)
                    x += fixedW
                }
            }

            return true
        }

        return image
    }

    /// Returns the fixed minimum width for a segment based on its widget type,
    /// so the status bar doesn't jitter when values change.
    private func fixedWidthForSegment(_ seg: Segment, mainAttrs: [NSAttributedString.Key: Any], labelAttrs: [NSAttributedString.Key: Any], stackedAttrs: [NSAttributedString.Key: Any]) -> CGFloat {
        guard let widgetType = seg.widgetType else {
            return measuredTextWidth(seg, mainAttrs: mainAttrs, labelAttrs: labelAttrs, stackedAttrs: stackedAttrs)
        }
        // stackedRows types: measure number + suffix widths
        if widgetType == .memory {
            let templateRows = [
                StackedRow(number: "00.0G", suffix: " used"),
                StackedRow(number: "00.0G", suffix: " free"),
            ]
            let maxNumW = templateRows.map { ($0.number as NSString).size(withAttributes: stackedAttrs).width }.max() ?? 0
            let maxSuffixW = templateRows.map { ($0.suffix as NSString).size(withAttributes: stackedAttrs).width }.max() ?? 0
            return maxNumW + maxSuffixW
        }
        if widgetType == .network {
            let templateRows = [
                StackedRow(number: "↓", suffix: " 000.0 MB/s"),
                StackedRow(number: "↑", suffix: " 000.0 MB/s"),
            ]
            let maxNumW = templateRows.map { ($0.number as NSString).size(withAttributes: stackedAttrs).width }.max() ?? 0
            let maxSuffixW = templateRows.map { ($0.suffix as NSString).size(withAttributes: stackedAttrs).width }.max() ?? 0
            return maxNumW + maxSuffixW
        }

        let templates: (label: String?, text: String)
        switch widgetType {
        case .cpu:       templates = ("CPU", "100%")
        case .gpu:       templates = ("GPU", "100%")
        case .battery:   templates = ("BAT", "100%⚡")
        case .memory:    templates = (nil, "")  // handled above
        case .network:   templates = ("↓000.0MB/s", "↑000.0MB/s")
        case .temperature: templates = (nil, "-000°F")
        case .weather:   templates = (nil, "-000°F")
        case .disk:      templates = ("0.00 TB", "0.00 TB")
        case .power:     templates = ("pwr", "88.8W")
        }
        let templateSeg = Segment(widgetType: widgetType, label: templates.label, text: templates.text)
        return measuredTextWidth(templateSeg, mainAttrs: mainAttrs, labelAttrs: labelAttrs, stackedAttrs: stackedAttrs)
    }

    private func measuredTextWidth(_ seg: Segment, mainAttrs: [NSAttributedString.Key: Any], labelAttrs: [NSAttributedString.Key: Any], stackedAttrs: [NSAttributedString.Key: Any]) -> CGFloat {
        if seg.label != nil {
            var maxW: CGFloat = 0
            if let label = seg.label {
                maxW = max(maxW, (label as NSString).size(withAttributes: labelAttrs).width)
            }
            let valueLine = seg.text.components(separatedBy: "\n").first ?? seg.text
            if !valueLine.isEmpty {
                maxW = max(maxW, (valueLine as NSString).size(withAttributes: stackedAttrs).width)
            }
            return maxW
        } else if !seg.text.isEmpty {
            return (seg.text as NSString).size(withAttributes: mainAttrs).width
        }
        return 0
    }

    private func drawMiniSparklines(in rect: NSRect, series: [GraphSeries]) {
        // Background fill
        let bgPath = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        settings.graphBackground.nsColor.setFill()
        bgPath.fill()

        // Border
        NSColor.labelColor.withAlphaComponent(0.6).setStroke()
        bgPath.lineWidth = 1.5
        bgPath.stroke()

        // Inset the drawing area inside the border
        let inset = rect.insetBy(dx: 1.5, dy: 1.5)

        for s in series {
            let points = Array(s.data.suffix(Int(rect.width)))
            guard points.count >= 2 else { continue }

            let clampedMax = max(s.maxValue, 1)
            let step = inset.width / CGFloat(points.count - 1)

            // Filled area
            let fillPath = NSBezierPath()
            fillPath.move(to: NSPoint(x: inset.minX, y: inset.minY))
            for (i, value) in points.enumerated() {
                let x = inset.minX + CGFloat(i) * step
                let y = inset.minY + CGFloat(min(value / clampedMax, 1.0)) * inset.height
                fillPath.line(to: NSPoint(x: x, y: y))
            }
            fillPath.line(to: NSPoint(x: inset.minX + CGFloat(points.count - 1) * step, y: inset.minY))
            fillPath.close()
            s.color.withAlphaComponent(0.45).setFill()
            fillPath.fill()

            // Line
            let linePath = NSBezierPath()
            linePath.lineWidth = 1.25
            for (i, value) in points.enumerated() {
                let x = inset.minX + CGFloat(i) * step
                let y = inset.minY + CGFloat(min(value / clampedMax, 1.0)) * inset.height
                if i == 0 {
                    linePath.move(to: NSPoint(x: x, y: y))
                } else {
                    linePath.line(to: NSPoint(x: x, y: y))
                }
            }
            s.color.setStroke()
            linePath.stroke()
        }
    }

    private func drawMiniBarChart(in rect: NSRect, data: [Double], maxValue: Double, color: NSColor) {
        let points = Array(data.suffix(20))  // show last 20 bars
        guard !points.isEmpty else { return }

        let clampedMax = max(maxValue, 1)

        // Background fill
        let bgPath = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        settings.graphBackground.nsColor.setFill()
        bgPath.fill()

        // Border
        NSColor.labelColor.withAlphaComponent(0.6).setStroke()
        bgPath.lineWidth = 1.5
        bgPath.stroke()

        // Inset the drawing area inside the border
        let inset = rect.insetBy(dx: 1.5, dy: 1.5)
        let barWidth = inset.width / CGFloat(points.count)
        let barGap: CGFloat = max(barWidth * 0.15, 0.5)

        for (i, value) in points.enumerated() {
            let fraction = CGFloat(min(value / clampedMax, 1.0))
            let barH = max(fraction * inset.height, fraction > 0 ? 1 : 0)
            let barX = inset.minX + CGFloat(i) * barWidth + barGap / 2
            let barW = barWidth - barGap

            let barRect = NSRect(x: barX, y: inset.minY, width: barW, height: barH)

            // Color intensity based on value
            let intensity = 0.4 + fraction * 0.6
            color.withAlphaComponent(intensity).setFill()
            NSBezierPath(rect: barRect).fill()
        }
    }

    /// Graph scale for a percentage history: 0–100%, stretched when a value exceeds it.
    private func percentScale(_ data: [Double]) -> Double {
        max(100, data.max() ?? 0)
    }

    // MARK: - Text Helpers

    private func cpuStr(_ s: SystemSnapshot) -> String {
        String(format: "CPU %.0f%%", s.cpuUsage)
    }

    private func memStr(_ s: SystemSnapshot) -> String {
        let used = Double(s.memoryUsed) / 1_073_741_824
        let free = Double(s.memoryTotal - s.memoryUsed) / 1_073_741_824
        return String(format: "%.1f\n%.1f", used, free)
    }

    private func netStr(_ s: SystemSnapshot) -> String {
        "↓\(formatRate(s.downloadRate)) ↑\(formatRate(s.uploadRate))"
    }

    /// Fixed-width rate string: always "NNN.N XX/s" (right-aligned number, fixed-width unit)
    private func formatRate(_ bytesPerSec: Double) -> String {
        let value: String
        let unit: String
        if bytesPerSec >= 1_073_741_824 {
            value = String(format: "%5.1f", bytesPerSec / 1_073_741_824)
            unit = "GB/s"
        } else if bytesPerSec >= 1_048_576 {
            value = String(format: "%5.1f", bytesPerSec / 1_048_576)
            unit = "MB/s"
        } else if bytesPerSec >= 1024 {
            value = String(format: "%5.1f", bytesPerSec / 1024)
            unit = "KB/s"
        } else {
            value = String(format: "%5.0f", bytesPerSec)
            unit = " B/s"
        }
        return "\(value) \(unit)"
    }

    // MARK: - Popover

    func showPopover() {
        if !popover.isShown { togglePopover(nil) }
    }

    func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    @objc func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            popover.performClose(sender)
            aggregator.setPopoverVisible(false)
            settings.isPopoverVisibleForRGB = false
        } else if let button = statusItem.button {
            // Activate BEFORE showing so the popover renders with active colors on the first frame
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            aggregator.setPopoverVisible(true)
            settings.isPopoverVisibleForRGB = true
            // Ensure the popover window is key so SwiftUI accent colors render correctly
            popover.contentViewController?.view.window?.makeKey()

            // Override the window's appearance to prevent dimming when unfocused
            if let window = popover.contentViewController?.view.window {
                window.appearance = NSAppearance(named: .darkAqua)
                window.isOpaque = false
            }
        }
    }
}
