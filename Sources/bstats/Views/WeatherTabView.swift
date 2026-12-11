import SwiftUI

struct WeatherTabView: View {
    @EnvironmentObject var weather: WeatherService
    @EnvironmentObject var settings: SettingsManager

    private var w: WeatherData { weather.weather }

    /// Filter daily forecast to only include today and future days
    private var futureDays: [DailyForecast] {
        let startOfToday = Calendar.current.startOfDay(for: Date())
        return w.daily.filter { $0.date >= startOfToday }
    }

    private enum Element: String, TabElement {
        case details, hourly, daily

        static let orderKey = "weatherTabOrder"

        func isDivided(from previous: Element?) -> Bool { true }
    }

    private func isShown(_ element: Element) -> Bool {
        switch element {
        case .details: return true
        case .hourly: return settings.showHourlyForecast && !w.hourly.isEmpty
        case .daily: return settings.showDailyForecast && !w.daily.isEmpty
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            if !w.isAvailable {
                VStack(spacing: 8) {
                    Image(systemName: "cloud.fill")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("Weather data unavailable")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            } else {
                // Current conditions header
                currentConditions

                RearrangeableStack(Element.self, isShown: isShown) { element in
                    switch element {
                    case .details: detailGrid
                    case .hourly: hourlyForecast
                    case .daily: dailyForecast
                    }
                }
            }

            Spacer()
        }
        .padding(12)
    }

    // MARK: - Current Conditions

    private var currentConditions: some View {
        VStack(spacing: 6) {
            HStack {
                weatherIcon(w.conditionIcon, code: w.conditionCode, size: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.formatTemp(w.temperature))
                        .font(.title2.monospacedDigit().bold())
                    Text(w.conditionText)
                        .font(.callout)
                        .foregroundColor(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    if !w.locationName.isEmpty {
                        Text(w.locationName)
                            .font(.callout.bold())
                    }
                    Text("Feels like \(settings.formatTemp(w.feelsLike))")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    // MARK: - Detail Grid

    private var detailGrid: some View {
        let columns = [
            GridItem(.flexible()),
            GridItem(.flexible()),
            GridItem(.flexible()),
        ]
        return LazyVGrid(columns: columns, spacing: 8) {
            // Always show humidity and wind
            detailCell(icon: "humidity", color: .cyan, label: "Humidity", value: "\(w.humidity)%")
            detailCell(icon: "wind", color: .mint, label: "Wind", value: settings.windSpeedUnit.format(w.windSpeed))

            if settings.showUVIndex {
                detailCell(icon: "sun.max.fill", color: .yellow, label: "UV Index", value: uvDescription(w.uvIndex))
            }
            if settings.showPressure {
                detailCell(icon: pressureGaugeIcon(w.pressure), color: .gray, label: "Pressure", value: settings.pressureUnit.format(w.pressure))
            }
            if settings.showVisibility {
                detailCell(icon: "eye", color: .blue, label: "Visibility", value: settings.visibilityUnit.format(w.visibility))
            }
            if settings.showDewPoint {
                detailCell(icon: "drop.halffull", color: .cyan, label: "Dew Point", value: settings.formatTemp(w.dewPoint))
            }
            if settings.showSunriseSunset {
                if let sunrise = w.sunrise {
                    detailCell(icon: "sunrise.fill", color: .orange, label: "Sunrise", value: timeString(sunrise))
                }
                if let sunset = w.sunset {
                    detailCell(icon: "sunset.fill", color: .orange, label: "Sunset", value: timeString(sunset))
                }
            }
        }
    }

    private func detailCell(icon: String, color: Color, label: String, value: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            Text(value)
                .font(.callout.monospacedDigit().bold())
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    // MARK: - Hourly Forecast

    private var hourlyForecast: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Next 24 Hours")
                .font(.callout.bold())
                .foregroundColor(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(w.hourly) { hour in
                        VStack(spacing: 3) {
                            Text(hourString(hour.time))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            // Symbols differ in height; a fixed frame keeps the rows level
                            weatherIcon(hour.conditionIcon, code: hour.conditionCode, size: 14)
                                .frame(height: 18)
                            Text(settings.formatTemp(hour.temperature))
                                .font(.callout.monospacedDigit().bold())
                            if hour.precipitationProbability > 0 {
                                Text("\(hour.precipitationProbability)%")
                                    .font(.system(size: 10))
                                    .foregroundColor(settings.theme.accent)
                            }
                        }
                        .frame(width: 38)
                    }
                }
            }
        }
    }

    // MARK: - Daily Forecast

    private var dailyForecast: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("10-Day Forecast")
                .font(.callout.bold())
                .foregroundColor(.secondary)
                .padding(.bottom, 6)

            ForEach(Array(futureDays.prefix(10))) { day in
                HStack(spacing: 0) {
                    Text(dayString(day.date))
                        .font(.callout)
                        .frame(width: 44, alignment: .leading)

                    // Fixed-size frame ensures equal row heights
                    weatherIcon(day.conditionIcon, code: day.conditionCode, size: 14)
                        .frame(width: 22, height: 18, alignment: .center)

                    // Space between icon and precip %
                    Spacer().frame(width: 4)

                    if day.precipitationProbability > 0 {
                        Text("\(day.precipitationProbability)%")
                            .font(.system(size: 11))
                            .foregroundColor(settings.theme.accent)
                            .frame(width: 30, alignment: .leading)
                    } else {
                        Spacer().frame(width: 30)
                    }

                    Spacer()

                    Text(settings.formatTemp(day.tempMin))
                        .font(.callout.monospacedDigit().bold())
                        .foregroundColor(.secondary)
                        .frame(width: 36, alignment: .trailing)

                    tempBar(low: day.tempMin, high: day.tempMax)
                        .frame(width: 80, height: 4)
                        .padding(.horizontal, 6)

                    Text(settings.formatTemp(day.tempMax))
                        .font(.callout.monospacedDigit().bold())
                        .frame(width: 36, alignment: .trailing)
                }
                .frame(height: 22)  // Fixed row height for even spacing
            }
        }
    }

    // MARK: - Weather Icon

    private func pressureGaugeIcon(_ hPa: Double) -> String {
        // Pressure is sea-level (pressure_msl), so compare against standard atmosphere
        let expectedPressure = 1013.25
        let deviation = hPa - expectedPressure
        let pct = (deviation + 30) / 60
        switch pct {
        case ..<0.15:       return "gauge.with.dots.needle.0percent"
        case 0.15..<0.40:   return "gauge.with.dots.needle.33percent"
        case 0.40..<0.60:   return "gauge.with.dots.needle.50percent"
        case 0.60..<0.80:   return "gauge.with.dots.needle.67percent"
        default:            return "gauge.with.dots.needle.100percent"
        }
    }

    @ViewBuilder
    private func weatherIcon(_ systemName: String, code: Int, size: CGFloat) -> some View {
        // Use multicolor for ALL weather icons — SF Symbols handles sun (yellow),
        // clouds (gray), rain (blue), snow (white) consistently in multicolor mode.
        // This ensures cloud colors are identical whether it's overcast or rainy.
        Image(systemName: systemName)
            .font(.system(size: size))
            .symbolRenderingMode(.multicolor)
    }

    // MARK: - Temp Bar

    private func tempBar(low: Double, high: Double) -> some View {
        GeometryReader { geo in
            // Use absolute temperature scale for the full bar width.
            // The bar track represents the forecast's overall range,
            // and the gradient colors map to absolute temperatures
            // (blue=cold, green=mild, yellow=warm, red=hot).
            let days = futureDays
            let allMin = days.map(\.tempMin).min() ?? low
            let allMax = days.map(\.tempMax).max() ?? high
            let range = max(allMax - allMin, 1)

            let startFrac = CGFloat((low - allMin) / range)
            let endFrac = CGFloat((high - allMin) / range)
            let barWidth = max(geo.size.width * (endFrac - startFrac), 4)

            // Gradient based on ABSOLUTE temperature of this day's range
            let steps = 6
            let gradientColors: [Color] = (0...steps).map { i in
                let t = Double(i) / Double(steps)
                let temp = low + t * (high - low)
                return tempColor(temp)
            }

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.12))

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: gradientColors,
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: barWidth)
                    .offset(x: geo.size.width * startFrac)
            }
        }
    }

    private func tempColor(_ celsius: Double) -> Color {
        let stops: [(Double, Double, Double, Double)] = [
            (-10, 0.30, 0.45, 1.00),
            (  0, 0.40, 0.65, 0.95),
            ( 10, 0.35, 0.80, 0.55),
            ( 18, 0.55, 0.85, 0.30),
            ( 24, 0.95, 0.80, 0.20),
            ( 30, 1.00, 0.55, 0.15),
            ( 40, 0.95, 0.25, 0.20),
        ]

        if celsius <= stops.first!.0 {
            let s = stops.first!
            return Color(red: s.1, green: s.2, blue: s.3)
        }
        if celsius >= stops.last!.0 {
            let s = stops.last!
            return Color(red: s.1, green: s.2, blue: s.3)
        }

        for i in 0..<(stops.count - 1) {
            let lo = stops[i]
            let hi = stops[i + 1]
            if celsius >= lo.0 && celsius <= hi.0 {
                let t = (celsius - lo.0) / (hi.0 - lo.0)
                return Color(
                    red:   lo.1 + t * (hi.1 - lo.1),
                    green: lo.2 + t * (hi.2 - lo.2),
                    blue:  lo.3 + t * (hi.3 - lo.3)
                )
            }
        }
        return .gray
    }

    // MARK: - Helpers

    private func uvDescription(_ uv: Double) -> String {
        let val = String(format: "%.0f", uv)
        switch uv {
        case 0..<3:  return "\(val) Low"
        case 3..<6:  return "\(val) Mod"
        case 6..<8:  return "\(val) High"
        case 8..<11: return "\(val) V.High"
        default:     return "\(val) Ext"
        }
    }

    private func timeString(_ date: Date) -> String {
        CachedDateFormatter.string(date, format: "h:mm a")
    }

    private func hourString(_ date: Date) -> String {
        CachedDateFormatter.string(date, format: "ha").lowercased()
    }

    private func dayString(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        return CachedDateFormatter.string(date, format: "EEE")
    }
}
