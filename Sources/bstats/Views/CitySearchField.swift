import SwiftUI

/// A city search field that queries Open-Meteo's geocoding API for suggestions.
struct CitySearchField: View {
    @EnvironmentObject var settings: SettingsManager
    @EnvironmentObject var weather: WeatherService

    @State private var query = ""
    @State private var results: [CityResult] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Current location display
            HStack {
                Text("Location")
                    .font(.body)
                Spacer()

                if !settings.weatherCity.isEmpty {
                    HStack(spacing: 4) {
                        Text(settings.weatherCity)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(settings.theme.accent)
                            .lineLimit(1)
                        Button {
                            settings.weatherCity = ""
                            query = ""
                            results = []
                            weather.updateCity("")
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(settings.theme.accent.opacity(0.1))
                    )
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "location.fill")
                            .font(.system(size: 9))
                            .foregroundColor(settings.theme.accent)
                        Text(weather.weather.locationName.isEmpty
                             ? "Auto-detect"
                             : weather.weather.locationName)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            if settings.weatherCity.isEmpty, !weather.locationStatus.isEmpty {
                Text(weather.locationStatus)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }

            // Search field
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField("Search city...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onSubmit { triggerSearch(query) }
                    .onChange(of: query) { _, newValue in
                        debounceSearch(newValue)
                    }
                if isSearching {
                    ProgressView()
                        .controlSize(.mini)
                }
                if !query.isEmpty {
                    Button {
                        query = ""
                        results = []
                        searchTask?.cancel()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: .textBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.2), lineWidth: 0.5)
                    )
            )

            // Results list
            if !results.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(results.enumerated()), id: \.element.uniqueId) { index, city in
                        if index > 0 { Divider().padding(.leading, 28) }
                        cityRow(city)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .shadow(color: .black.opacity(0.08), radius: 3, y: 2)
                )
            }
        }
    }

    // MARK: - City Row

    private func cityRow(_ city: CityResult) -> some View {
        Button {
            selectCity(city)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "mappin.circle")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 1) {
                    Text(city.name)
                        .font(.system(size: 12, weight: .medium))
                    Text(city.subtitle)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }

                Spacer()

                if city.population > 0 {
                    Text(formatPopulation(city.population))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.secondary.opacity(0.5))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Search Logic

    private func debounceSearch(_ text: String) {
        searchTask?.cancel()
        guard text.count >= 2 else {
            results = []
            return
        }
        searchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await performSearch(text)
        }
    }

    private func triggerSearch(_ text: String) {
        searchTask?.cancel()
        guard text.count >= 2 else { return }
        searchTask = Task { @MainActor in
            await performSearch(text)
        }
    }

    @MainActor
    private func performSearch(_ text: String) async {
        isSearching = true
        defer { isSearching = false }

        guard let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://geocoding-api.open-meteo.com/v1/search?name=\(encoded)&count=8&language=en&format=json") else {
            results = []
            return
        }

        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            if Task.isCancelled { return }

            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let items = json["results"] as? [[String: Any]] {
                results = items.enumerated().compactMap { index, item in
                    guard let name = item["name"] as? String,
                          let lat = item["latitude"] as? Double,
                          let lon = item["longitude"] as? Double else { return nil }
                    return CityResult(
                        index: index,
                        name: name,
                        admin: item["admin1"] as? String,
                        country: item["country"] as? String ?? "",
                        countryCode: item["country_code"] as? String ?? "",
                        latitude: lat,
                        longitude: lon,
                        population: item["population"] as? Int ?? 0
                    )
                }
            } else {
                results = []
            }
        } catch {
            if !Task.isCancelled { results = [] }
        }
    }

    private func selectCity(_ city: CityResult) {
        let displayName = "\(city.name), \(city.subtitle)"
        // Use the exact coordinates from the search result — re-geocoding the
        // text can resolve to a different city with the same name.
        weather.setManualCity(displayName, lat: city.latitude, lon: city.longitude)
        query = ""
        results = []
    }

    private func formatPopulation(_ pop: Int) -> String {
        if pop >= 1_000_000 { return String(format: "%.1fM", Double(pop) / 1_000_000) }
        if pop >= 1_000 { return String(format: "%.0fK", Double(pop) / 1_000) }
        return "\(pop)"
    }
}

// MARK: - City Result Model

struct CityResult: Equatable {
    let index: Int          // position in results for unique ID
    let name: String
    let admin: String?      // state/region (full name from API)
    let country: String
    let countryCode: String
    let latitude: Double
    let longitude: Double
    let population: Int

    /// Unique ID for ForEach — index ensures uniqueness even for same-name cities
    var uniqueId: String { "\(index)-\(latitude),\(longitude)" }

    /// Abbreviated subtitle: "WA, US" or "England, GB" or just "JP"
    var subtitle: String {
        let region = abbreviatedAdmin
        if region.isEmpty {
            return countryCode.uppercased()
        }
        return "\(region), \(countryCode.uppercased())"
    }

    /// Abbreviate US/CA/AU state names, keep others short
    private var abbreviatedAdmin: String {
        guard let admin = admin, !admin.isEmpty else { return "" }
        let upper = countryCode.uppercased()
        // Use standard abbreviations for known countries
        if upper == "US", let abbr = Self.usStates[admin] { return abbr }
        if upper == "CA", let abbr = Self.caProvinces[admin] { return abbr }
        if upper == "AU", let abbr = Self.auStates[admin] { return abbr }
        // For other countries, truncate long names
        if admin.count > 12 {
            return String(admin.prefix(10)) + "…"
        }
        return admin
    }

    // US state abbreviations
    private static let usStates: [String: String] = [
        "Alabama": "AL", "Alaska": "AK", "Arizona": "AZ", "Arkansas": "AR",
        "California": "CA", "Colorado": "CO", "Connecticut": "CT", "Delaware": "DE",
        "Florida": "FL", "Georgia": "GA", "Hawaii": "HI", "Idaho": "ID",
        "Illinois": "IL", "Indiana": "IN", "Iowa": "IA", "Kansas": "KS",
        "Kentucky": "KY", "Louisiana": "LA", "Maine": "ME", "Maryland": "MD",
        "Massachusetts": "MA", "Michigan": "MI", "Minnesota": "MN", "Mississippi": "MS",
        "Missouri": "MO", "Montana": "MT", "Nebraska": "NE", "Nevada": "NV",
        "New Hampshire": "NH", "New Jersey": "NJ", "New Mexico": "NM", "New York": "NY",
        "North Carolina": "NC", "North Dakota": "ND", "Ohio": "OH", "Oklahoma": "OK",
        "Oregon": "OR", "Pennsylvania": "PA", "Rhode Island": "RI", "South Carolina": "SC",
        "South Dakota": "SD", "Tennessee": "TN", "Texas": "TX", "Utah": "UT",
        "Vermont": "VT", "Virginia": "VA", "Washington": "WA", "West Virginia": "WV",
        "Wisconsin": "WI", "Wyoming": "WY", "District of Columbia": "DC",
    ]

    // Canadian province abbreviations
    private static let caProvinces: [String: String] = [
        "Alberta": "AB", "British Columbia": "BC", "Manitoba": "MB",
        "New Brunswick": "NB", "Newfoundland and Labrador": "NL",
        "Nova Scotia": "NS", "Ontario": "ON", "Prince Edward Island": "PE",
        "Quebec": "QC", "Saskatchewan": "SK",
        "Northwest Territories": "NT", "Nunavut": "NU", "Yukon": "YT",
    ]

    // Australian state abbreviations
    private static let auStates: [String: String] = [
        "New South Wales": "NSW", "Victoria": "VIC", "Queensland": "QLD",
        "South Australia": "SA", "Western Australia": "WA", "Tasmania": "TAS",
        "Northern Territory": "NT", "Australian Capital Territory": "ACT",
    ]
}
