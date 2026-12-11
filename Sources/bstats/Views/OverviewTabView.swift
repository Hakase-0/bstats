import SwiftUI

struct OverviewTabView: View {
    let snapshot: SystemSnapshot
    @EnvironmentObject var settings: SettingsManager
    @EnvironmentObject var weather: WeatherService

    private enum Element: String, TabElement {
        case weather
        case cpuGraph, cpuBar
        case gpuGraph, gpuBar
        case memoryGraph, memoryBar
        case disk, networkGraph, battery, fans, thermalPressure, mlx

        static let orderKey = "overviewOrder"

        func isDivided(from previous: Element?) -> Bool {
            previous == .weather || (self == .weather && previous != nil)
        }
    }

    var body: some View {
        RearrangeableStack(Element.self, isShown: isShown, content: content)
            .padding(12)
    }

    // MARK: - Elements

    private func isShown(_ element: Element) -> Bool {
        switch element {
        case .weather: return settings.showWeather && weather.weather.isAvailable
        case .cpuGraph: return settings.showCPUGraph
        case .cpuBar: return settings.showCPUBar
        case .gpuGraph: return settings.showGPUGraph
        case .gpuBar: return settings.showGPUBar
        case .memoryGraph: return settings.showMemoryGraph
        case .memoryBar: return settings.showMemoryBar
        case .disk: return settings.showDiskBar
        case .networkGraph: return settings.showNetworkGraph
        case .battery: return settings.showBatteryBar && snapshot.batteryLevel > 0
        case .fans: return settings.showFans && !snapshot.fanSpeeds.isEmpty
        case .thermalPressure: return settings.showThermalPressure && snapshot.thermalPressure != .nominal
        case .mlx: return settings.showMLXIndicator && snapshot.mlxActive
        }
    }

    @ViewBuilder
    private func content(_ element: Element) -> some View {
        switch element {
        case .weather:
            weatherRow
        case .cpuGraph:
            graphSection(title: "CPU History", data: snapshot.cpuHistory) { v in
                v.graphAxisPercent
            }
        case .cpuBar:
            MetricRow(
                icon: "cpu",
                label: "CPU",
                value: String(format: "%.0f%%", snapshot.cpuUsage),
                detail: settings.formatTemp(snapshot.cpuTemperature),
                progress: snapshot.cpuUsage / 100.0,
                tint: settings.usageColor(snapshot.cpuUsage)
            )
        case .gpuGraph:
            graphSection(title: "GPU History", data: snapshot.gpuHistory) { v in
                v.graphAxisPercent
            }
        case .gpuBar:
            MetricRow(
                icon: "rectangle.3.group",
                label: "GPU",
                value: String(format: "%.0f%%", snapshot.gpuUsage),
                detail: settings.formatTemp(snapshot.gpuTemperature),
                progress: snapshot.gpuUsage / 100.0,
                tint: settings.usageColor(snapshot.gpuUsage)
            )
        case .memoryGraph:
            graphSection(title: "Memory History", data: snapshot.memoryHistory) { v in
                v.graphAxisPercent
            }
        case .memoryBar:
            let memPct = snapshot.memoryTotal > 0
                ? Double(snapshot.memoryUsed) / Double(snapshot.memoryTotal) * 100 : 0
            MetricRow(
                icon: "memorychip",
                label: "Memory",
                value: String(format: "%.1f GB", Double(snapshot.memoryUsed) / 1_073_741_824),
                detail: String(format: "/ %.0f GB", Double(snapshot.memoryTotal) / 1_073_741_824),
                progress: memPct / 100.0,
                tint: settings.usageColor(memPct)
            )
        case .disk:
            let diskPct = snapshot.diskTotal > 0
                ? Double(snapshot.diskUsed) / Double(snapshot.diskTotal) * 100 : 0
            MetricRow(
                icon: "internaldrive",
                label: "Disk",
                value: formatBytes(snapshot.diskUsed),
                detail: "/ \(formatBytes(snapshot.diskTotal))",
                progress: diskPct / 100.0,
                tint: settings.usageColor(diskPct)
            )
        case .networkGraph:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text("Network")
                        .font(.callout.bold())
                    Spacer()
                    if let network = snapshot.activeNetwork {
                        Image(systemName: network.icon)
                            .font(.system(size: 10))
                        Text(network.name)
                            .font(.callout)
                            .lineLimit(1)
                    } else {
                        Text("Not connected")
                            .font(.callout)
                    }
                }
                .foregroundColor(.secondary)
                SparklineView(data: snapshot.networkDownHistory, height: 50,
                              color: settings.theme.accent) { v in
                    formatBytes(v) + "/s"
                }
            }
            .padding(.horizontal, 4)
        case .battery:
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    ZStack {
                        Image(systemName: batteryIcon)
                            .frame(width: 20)
                            .foregroundColor(batteryColor(snapshot.batteryLevel))
                        if snapshot.isCharging || snapshot.isPluggedIn {
                            // Lightning bolt whenever on AC (charging, on hold, or full)
                            let glyph = "bolt.fill"
                            // Knockout outline in the background color separates the
                            // bolt from the battery fill (like Apple's native icon)
                            Image(systemName: glyph)
                                .font(.system(size: 15, weight: .black))
                                .foregroundColor(Color(nsColor: .windowBackgroundColor))
                                .scaleEffect(x: 0.75, y: 1)
                            // Bolt in the theme's secondary color — the battery color
                            // matched the fill behind it and disappeared
                            Image(systemName: glyph)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(settings.effectiveSecondary)
                                .scaleEffect(x: 0.75, y: 1)
                        }
                    }
                    Text("Battery")
                        .font(.callout)
                    Spacer()
                    HStack(spacing: 8) {
                        Text(String(format: "%.0f%%", snapshot.batteryLevel))
                            .font(.callout.monospacedDigit().bold())
                        if snapshot.isChargeOnHold {
                            HStack(spacing: 3) {
                                Image(systemName: "pause.circle.fill")
                                Text("On hold")
                            }
                            .font(.callout)
                            .foregroundColor(settings.effectiveSecondary)
                            .help("Plugged in, but macOS is holding the charge (charge limit or Optimized Battery Charging)")
                        } else {
                            Text(batteryDetail)
                                .font(.callout.monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                    }
                }
                UsageBar(percent: snapshot.batteryLevel, color: batteryColor(snapshot.batteryLevel))
            }
            .padding(.horizontal, 4)
        case .fans:
            let fastest = snapshot.fanSpeeds.map { $0.maxRPM > 0 ? Double($0.currentRPM) / Double($0.maxRPM) : 0 }.max() ?? 0
            let allIdle = snapshot.fanSpeeds.allSatisfy { $0.currentRPM == 0 }
            HStack {
                // Fills in while the fans spin, like the Fans tab icon
                Image(systemName: allIdle ? "fan" : "fan.fill")
                    .foregroundColor(settings.fanColor(fastest))
                    .frame(width: 20)
                Text("Fans")
                    .font(.callout)
                Spacer()
                if allIdle {
                    Text("Idle")
                        .font(.callout.monospacedDigit())
                        .foregroundColor(.secondary)
                } else {
                    ForEach(snapshot.fanSpeeds, id: \.id) { fan in
                        Text("\(fan.currentRPM) RPM")
                            .font(.callout.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(.horizontal, 4)
        case .thermalPressure:
            let thermalIcon: String = {
                switch snapshot.thermalPressure {
                case .critical: return "thermometer.sun.fill"
                case .serious:  return "thermometer.high"
                case .fair:     return "thermometer.medium"
                default:        return "thermometer.low"
                }
            }()
            HStack {
                Image(systemName: thermalIcon)
                    .foregroundColor(settings.theme.danger)
                Text("Thermal Pressure: \(snapshot.thermalPressure.rawValue)")
                    .font(.callout)
                    .foregroundColor(settings.theme.danger)
                Spacer()
            }
            .padding(.horizontal, 4)
        case .mlx:
            HStack {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .foregroundColor(settings.effectiveTertiary)
                Text("MLX Active")
                    .font(.callout)
                Spacer()
                Text(formatBytes(snapshot.mlxTotalGPUMemory))
                    .font(.callout.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Graph Section Helper

    @ViewBuilder
    private func graphSection(title: String, data: [Double],
                              formatValue: @escaping (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.callout.bold())
                .foregroundColor(.secondary)
            SparklineView(data: data, height: 50, color: settings.theme.accent,
                          minSpan: 5, upperLimit: 100, formatValue: formatValue)
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Helpers

    private func batteryColor(_ pct: Double) -> Color {
        // In RGB mode, always use the cycling accent color
        if settings.themePreset == .rgb { return settings.theme.accent }
        if pct < 20 { return settings.theme.danger }
        if pct < 50 { return settings.theme.warning }
        return (snapshot.isCharging || snapshot.isPluggedIn) ? settings.effectiveSecondary : settings.theme.accent
    }

    private var batteryIcon: String {
        let level = snapshot.batteryLevel
        if level <= 10 { return "battery.0percent" }
        else if level <= 37 { return "battery.25percent" }
        else if level <= 62 { return "battery.50percent" }
        else if level <= 87 { return "battery.75percent" }
        else { return "battery.100percent" }
    }

    private var batteryDetail: String {
        if snapshot.isCharging {
            if snapshot.timeToCharge > 0 {
                return "\(formatDuration(snapshot.timeToCharge)) to full"
            }
            return "Charging"
        } else if snapshot.isPluggedIn {
            return snapshot.isFullyCharged || snapshot.batteryLevel >= 99.5 ? "Fully charged" : "Plugged in"
        } else {
            if snapshot.timeRemaining > 0 {
                return "\(formatDuration(snapshot.timeRemaining)) remaining"
            }
            return ""
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return "\(hours):\(String(format: "%02d", minutes))"
    }

    // MARK: - Weather

    private var weatherRow: some View {
        let w = weather.weather
        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: w.conditionIcon)
                    .font(.system(size: 18))
                    .symbolRenderingMode(.multicolor)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(w.conditionText)
                        .font(.callout.bold())
                    if !w.locationName.isEmpty {
                        Text(w.locationName)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(settings.formatTemp(w.temperature))
                        .font(.callout.monospacedDigit().bold())
                    HStack(spacing: 6) {
                        Text("\(w.humidity)%")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(.secondary)
                        Text(settings.windSpeedUnit.format(w.windSpeed))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                }
            }

            // Optional extra weather details
            let extras = weatherExtras(w)
            if !extras.isEmpty {
                HStack(spacing: 10) {
                    ForEach(extras, id: \.label) { extra in
                        HStack(spacing: 2) {
                            Image(systemName: extra.icon)
                                .font(.system(size: 9))
                                .foregroundColor(.secondary)
                            Text(extra.value)
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.leading, 28)
            }
        }
        .padding(.horizontal, 4)
    }

    private struct WeatherExtra: Hashable {
        let label: String
        let icon: String
        let value: String
    }

    private func weatherExtras(_ w: WeatherData) -> [WeatherExtra] {
        var extras: [WeatherExtra] = []
        if settings.showFeelsLike {
            // Only show feels-like when it differs notably from actual (≥2° difference)
            let diff = abs(w.feelsLike - w.temperature)
            if diff >= 2 {
                extras.append(WeatherExtra(label: "feels", icon: tempIcon(w.feelsLike),
                                           value: "Feels \(settings.formatTemp(w.feelsLike))"))
            }
        }
        if settings.showUVIndex {
            extras.append(WeatherExtra(label: "uv", icon: "sun.max.fill",
                                       value: String(format: "UV %.0f", w.uvIndex)))
        }
        if settings.showVisibility {
            extras.append(WeatherExtra(label: "vis", icon: "eye",
                                       value: settings.visibilityUnit.format(w.visibility)))
        }
        if settings.showPressure {
            extras.append(WeatherExtra(label: "hpa", icon: pressureGaugeIcon(w.pressure),
                                       value: settings.pressureUnit.format(w.pressure)))
        }
        if settings.showDewPoint {
            extras.append(WeatherExtra(label: "dew", icon: "drop",
                                       value: settings.formatTemp(w.dewPoint)))
        }
        if settings.showSunriseSunset, let rise = w.sunrise, let set = w.sunset {
            let fmt = CachedDateFormatter.formatter("H:mm")
            extras.append(WeatherExtra(label: "sun", icon: "sunrise",
                                       value: "\(fmt.string(from: rise))–\(fmt.string(from: set))"))
        }
        return extras
    }

    /// Dynamic thermometer icon based on temperature value.
    private func tempIcon(_ tempC: Double) -> String {
        switch tempC {
        case ..<0:    return "thermometer.snowflake"
        case 0..<10:  return "thermometer.low"
        case 10..<25: return "thermometer.medium"
        case 25..<35: return "thermometer.high"
        default:      return "thermometer.sun.fill"
        }
    }

    /// Dynamic gauge icon based on actual barometric pressure, adjusted for location elevation.
    /// Maps sea-level pressure's deviation from 1013.25 hPa to the gauge needle position.
    private func pressureGaugeIcon(_ hPa: Double) -> String {
        // Pressure is sea-level (pressure_msl), so compare against standard atmosphere
        let expectedPressure = 1013.25
        // Typical deviation: ±30 hPa from expected
        let deviation = hPa - expectedPressure  // negative = low pressure, positive = high
        let pct = (deviation + 30) / 60  // maps -30..+30 to 0..1
        switch pct {
        case ..<0.15:       return "gauge.with.dots.needle.0percent"
        case 0.15..<0.40:   return "gauge.with.dots.needle.33percent"
        case 0.40..<0.60:   return "gauge.with.dots.needle.50percent"
        case 0.60..<0.80:   return "gauge.with.dots.needle.67percent"
        default:            return "gauge.with.dots.needle.100percent"
        }
    }

    private func weatherIconColor(_ code: Int) -> Color {
        switch code {
        case 0, 1:           return .yellow       // Clear / mostly clear
        case 2:              return .orange        // Partly cloudy
        case 3:              return Color(white: 0.7) // Overcast — bright cloud
        case 45, 48:         return Color(white: 0.65) // Fog
        case 51, 53, 55:     return .cyan          // Drizzle
        case 56, 57:         return .blue          // Freezing drizzle
        case 61, 63, 80, 81: return .blue          // Rain
        case 65, 82:         return Color(red: 0.2, green: 0.3, blue: 0.9) // Heavy rain
        case 66, 67:         return .indigo        // Freezing rain
        case 71, 73, 85:     return .cyan          // Snow
        case 75, 77, 86:     return .white         // Heavy snow
        case 95:             return .purple         // Thunderstorm
        case 96, 99:         return .purple         // Thunderstorm + hail
        default:             return .secondary
        }
    }
}
