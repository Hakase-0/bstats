import Foundation
import CoreLocation

struct HourlyForecast: Identifiable {
    var id: Date { time }
    var time: Date
    var temperature: Double             // Celsius
    var conditionCode: Int
    var conditionIcon: String
    var precipitationProbability: Int    // %
}

struct DailyForecast: Identifiable {
    var id: Date { date }
    var date: Date
    var tempMax: Double                 // Celsius
    var tempMin: Double                 // Celsius
    var conditionCode: Int
    var conditionIcon: String
    var precipitationProbability: Int    // %
}

struct WeatherData {
    var temperature: Double = 0         // Celsius
    var feelsLike: Double = 0           // Celsius
    var humidity: Int = 0               // %
    var windSpeed: Double = 0           // km/h
    var conditionCode: Int = 0          // WMO weather code
    var conditionText: String = ""
    var conditionIcon: String = ""      // SF Symbol name
    var locationName: String = ""
    var isAvailable: Bool = false
    var hourly: [HourlyForecast] = []
    var daily: [DailyForecast] = []
    var uvIndex: Double = 0
    var visibility: Double = 0          // km
    var pressure: Double = 0            // hPa
    var dewPoint: Double = 0            // Celsius
    var elevation: Double = 0           // meters above sea level
    var sunrise: Date?
    var sunset: Date?
}

class WeatherService: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var weather = WeatherData()
    @Published var locationStatus: String = ""

    private let locationManager = CLLocationManager()
    private var lastLocation: CLLocation?
    private var lastFetch: Date?
    private let fetchInterval: TimeInterval = 600 // 10 minutes
    private var settings: SettingsManager?

    // Cached location keys
    private static let cachedLatKey = "weatherCachedLat"
    private static let cachedLonKey = "weatherCachedLon"
    private static let cachedCityKey = "weatherCachedCity"

    // Manual city coordinates (exact coords from the city search, no re-geocoding)
    private static let manualLatKey = "weatherManualLat"
    private static let manualLonKey = "weatherManualLon"

    /// Periodic refresh (weather + one-shot location fix)
    private var refreshTimer: Timer?
    /// Falls back to IP geolocation if CoreLocation doesn't deliver a fix in time
    private var locationTimeout: DispatchWorkItem?
    /// True once we have a precise CoreLocation fix this session (IP results won't override it)
    private var hasPreciseFix = false

    private var isManualCity: Bool {
        !(settings?.weatherCity.isEmpty ?? true)
    }

    override init() {
        super.init()
        locationManager.delegate = self
        // City-level accuracy is all weather needs; faster fix, less power
        locationManager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func startMonitoring(settings: SettingsManager? = nil) {
        self.settings = settings
        refresh()

        // Refresh every 15 min. Tolerance lets macOS coalesce wakeups.
        refreshTimer?.invalidate()
        let timer = Timer(timeInterval: 900, repeats: true) { [weak self] _ in
            self?.refresh(force: true)
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    /// Resolve location (manual city or auto) and fetch weather.
    private func refresh(force: Bool = false) {
        if force { lastFetch = nil }

        // Manual city takes priority over everything
        if let city = settings?.weatherCity, !city.isEmpty {
            let d = UserDefaults.standard
            let lat = d.double(forKey: Self.manualLatKey)
            let lon = d.double(forKey: Self.manualLonKey)
            if lat != 0 || lon != 0 {
                if weather.locationName.isEmpty {
                    weather.locationName = d.string(forKey: Self.cachedCityKey) ?? city
                }
                fetchWeather(lat: lat, lon: lon)
            } else {
                geocodeAndFetch(city: city)  // legacy setting saved before coords were stored
            }
            return
        }

        // Show cached weather immediately on launch while we get a fresh fix
        if !force {
            let d = UserDefaults.standard
            let cachedLat = d.double(forKey: Self.cachedLatKey)
            let cachedLon = d.double(forKey: Self.cachedLonKey)
            if cachedLat != 0 || cachedLon != 0 {
                weather.locationName = d.string(forKey: Self.cachedCityKey) ?? ""
                fetchWeather(lat: cachedLat, lon: cachedLon)
            }
        }

        requestAutoLocation()
    }

    /// Ask CoreLocation for a single fix; fall back to IP geolocation when unavailable.
    private func requestAutoLocation() {
        guard CLLocationManager.locationServicesEnabled() else {
            locationStatus = "Location Services off — using approximate (IP) location"
            fetchLocationByIP()
            return
        }

        switch locationManager.authorizationStatus {
        case .notDetermined:
            locationStatus = "Waiting for location permission…"
            locationManager.requestWhenInUseAuthorization()
            // Show something useful while the user decides
            if !hasPreciseFix { fetchLocationByIP() }
        case .denied, .restricted:
            locationStatus = "Location access denied — using approximate (IP) location"
            fetchLocationByIP()
        default:
            // Authorized: one-shot request (no continuous GPS/Wi-Fi scanning)
            locationStatus = ""
            locationManager.requestLocation()
            scheduleLocationTimeout()
        }
    }

    private func scheduleLocationTimeout() {
        locationTimeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isManualCity, !self.hasPreciseFix else { return }
            self.fetchLocationByIP()
        }
        locationTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
    }

    /// Set a manual city with exact coordinates (from city search).
    func setManualCity(_ displayName: String, lat: Double, lon: Double) {
        let d = UserDefaults.standard
        d.set(lat, forKey: Self.manualLatKey)
        d.set(lon, forKey: Self.manualLonKey)
        d.set(displayName, forKey: Self.cachedCityKey)
        settings?.weatherCity = displayName
        locationTimeout?.cancel()
        weather.locationName = displayName
        lastFetch = nil
        fetchWeather(lat: lat, lon: lon)
    }

    func updateCity(_ city: String) {
        settings?.weatherCity = city
        lastFetch = nil
        let d = UserDefaults.standard
        d.removeObject(forKey: Self.manualLatKey)
        d.removeObject(forKey: Self.manualLonKey)
        if city.isEmpty {
            // Back to auto-detect
            hasPreciseFix = false
            weather.locationName = ""
            requestAutoLocation()
        } else {
            geocodeAndFetch(city: city)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard settings != nil, !isManualCity else { return }
        switch manager.authorizationStatus {
        case .notDetermined:
            break
        case .denied, .restricted:
            locationStatus = "Location access denied — using approximate (IP) location"
            fetchLocationByIP()
        default:
            locationStatus = ""
            manager.requestLocation()
            scheduleLocationTimeout()
        }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !isManualCity, let location = locations.last else { return }
        locationTimeout?.cancel()
        hasPreciseFix = true
        locationStatus = ""

        // Cache location for instant weather on next launch
        let defaults = UserDefaults.standard
        defaults.set(location.coordinate.latitude, forKey: Self.cachedLatKey)
        defaults.set(location.coordinate.longitude, forKey: Self.cachedLonKey)

        // Refetch if this is a new place (>2 km) even inside the throttle window
        let moved = lastLocation.map { $0.distance(from: location) > 2000 } ?? true
        lastLocation = location
        if !moved, let last = lastFetch, Date().timeIntervalSince(last) < fetchInterval { return }
        lastFetch = Date()

        fetchWeather(lat: location.coordinate.latitude, lon: location.coordinate.longitude)
        reverseGeocode(location)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard !isManualCity else { return }
        // kCLErrorLocationUnknown is transient; requestLocation won't retry, so fall back
        locationTimeout?.cancel()
        if !hasPreciseFix { fetchLocationByIP() }
    }

    // MARK: - Location Fallbacks

    private func geocodeAndFetch(city: String) {
        CLGeocoder().geocodeAddressString(city) { [weak self] placemarks, _ in
            guard let place = placemarks?.first,
                  let coord = place.location?.coordinate else { return }
            // Build abbreviated display name
            let displayCity = place.locality ?? city
            var displayName = displayCity
            if let state = place.administrativeArea {
                let abbr = Self.abbreviateState(state, isoCode: place.isoCountryCode)
                displayName = "\(displayCity), \(abbr)"
            }
            DispatchQueue.main.async {
                let d = UserDefaults.standard
                d.set(coord.latitude, forKey: Self.manualLatKey)
                d.set(coord.longitude, forKey: Self.manualLonKey)
                d.set(displayName, forKey: Self.cachedCityKey)
                self?.weather.locationName = displayName
                self?.fetchWeather(lat: coord.latitude, lon: coord.longitude)
            }
        }
    }

    /// Use geojs.io (free, HTTPS, no key) to get approximate location from IP
    private func fetchLocationByIP() {
        guard let url = URL(string: "https://get.geojs.io/v1/ip/geo.json") else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let latStr = json["latitude"] as? String, let lat = Double(latStr),
                  let lonStr = json["longitude"] as? String, let lon = Double(lonStr) else { return }
            let city = json["city"] as? String ?? ""
            let region = json["region"] as? String ?? ""
            let country = json["country_code"] as? String
            var displayName = city
            if !region.isEmpty {
                let abbr = WeatherService.abbreviateState(region, isoCode: country)
                displayName = "\(city), \(abbr)"
            }
            DispatchQueue.main.async {
                guard let self, !self.isManualCity, !self.hasPreciseFix else { return }
                self.weather.locationName = displayName
                UserDefaults.standard.set(displayName, forKey: Self.cachedCityKey)
                self.fetchWeather(lat: lat, lon: lon)
            }
        }.resume()
    }

    // MARK: - Open-Meteo API (free, no key)

    private func fetchWeather(lat: Double, lon: Double) {
        let urlStr = "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)"
            + "&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m,pressure_msl,uv_index,visibility,dew_point_2m,is_day"
            + "&hourly=temperature_2m,weather_code,precipitation_probability,is_day"
            + "&daily=temperature_2m_max,temperature_2m_min,weather_code,precipitation_probability_max,sunrise,sunset"
            + "&temperature_unit=celsius&wind_speed_unit=kmh&forecast_days=14&forecast_hours=24"
            // Local days/times for the location. Without this, daily highs/lows are
            // UTC days — in the US evening "today" was actually tomorrow's forecast.
            + "&timezone=auto"
        guard let url = URL(string: urlStr) else { return }

        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            guard let data = data, error == nil else { return }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let current = json["current"] as? [String: Any] else { return }

            let elevation = json["elevation"] as? Double ?? 0
            let temp = current["temperature_2m"] as? Double ?? 0
            let feelsLike = current["apparent_temperature"] as? Double ?? 0
            let humidity = current["relative_humidity_2m"] as? Int ?? 0
            let windSpeed = current["wind_speed_10m"] as? Double ?? 0
            let code = current["weather_code"] as? Int ?? 0
            // Sea-level pressure — what weather reports and other apps show
            let pressure = current["pressure_msl"] as? Double ?? 0
            let uvIndex = current["uv_index"] as? Double ?? 0
            let visibility = (current["visibility"] as? Double ?? 0) / 1000  // m -> km
            let dewPoint = current["dew_point_2m"] as? Double ?? 0

            let isDay = (current["is_day"] as? Int ?? 1) == 1
            let (text, icon) = Self.describeWeatherCode(code, isDay: isDay)

            // Hourly / sunrise / sunset times come back in the location's local time
            // (no offset in the string), so parse them in that timezone.
            let locationTZ = (json["timezone"] as? String).flatMap(TimeZone.init(identifier:))
                ?? (json["utc_offset_seconds"] as? Int).flatMap(TimeZone.init(secondsFromGMT:))
                ?? .current
            // Open-Meteo sends "2026-12-06T06:59" — no seconds, no offset.
            // (ISO8601DateFormatter's .withTime requires seconds and returned nil,
            // which silently dropped all hourly entries and sunrise/sunset.)
            let iso = DateFormatter()
            iso.locale = Locale(identifier: "en_US_POSIX")
            iso.calendar = Calendar(identifier: .gregorian)
            iso.timeZone = locationTZ
            iso.dateFormat = "yyyy-MM-dd'T'HH:mm"
            // Daily entries are calendar dates ("2026-12-06"). Anchor them to local
            // midnight on this Mac so weekday labels and "Today" line up with the date
            // (parsing as UTC midnight shifted every label back a day in the Americas).
            let dayFmt = DateFormatter()
            dayFmt.locale = Locale(identifier: "en_US_POSIX")
            dayFmt.calendar = Calendar(identifier: .gregorian)
            dayFmt.timeZone = .current
            dayFmt.dateFormat = "yyyy-MM-dd"

            // Parse hourly
            var hourly: [HourlyForecast] = []
            if let h = json["hourly"] as? [String: Any],
               let times = h["time"] as? [String],
               let temps = h["temperature_2m"] as? [Double],
               let codes = h["weather_code"] as? [Int],
               let precip = h["precipitation_probability"] as? [Int] {
                let isDay = h["is_day"] as? [Int] ?? []
                for i in 0..<min(times.count, temps.count) {
                    guard let t = iso.date(from: times[i]) else { continue }
                    let c = i < codes.count ? codes[i] : 0
                    let (_, hIcon) = Self.describeWeatherCode(c, isDay: i < isDay.count ? isDay[i] == 1 : true)
                    hourly.append(HourlyForecast(
                        time: t, temperature: temps[i], conditionCode: c,
                        conditionIcon: hIcon,
                        precipitationProbability: i < precip.count ? precip[i] : 0
                    ))
                }
            }

            // Parse daily
            var daily: [DailyForecast] = []
            if let d = json["daily"] as? [String: Any],
               let dates = d["time"] as? [String],
               let maxTemps = d["temperature_2m_max"] as? [Double],
               let minTemps = d["temperature_2m_min"] as? [Double],
               let codes = d["weather_code"] as? [Int],
               let precip = d["precipitation_probability_max"] as? [Int] {
                let sunrises = d["sunrise"] as? [String] ?? []
                let sunsets = d["sunset"] as? [String] ?? []
                for i in 0..<min(dates.count, maxTemps.count) {
                    guard let dt = dayFmt.date(from: dates[i]) else { continue }
                    let c = i < codes.count ? codes[i] : 0
                    let (_, dIcon) = Self.describeWeatherCode(c)
                    daily.append(DailyForecast(
                        date: dt, tempMax: maxTemps[i], tempMin: minTemps[i],
                        conditionCode: c, conditionIcon: dIcon,
                        precipitationProbability: i < precip.count ? precip[i] : 0
                    ))
                    // Grab today's sunrise/sunset
                    if i == 0 {
                        let sr = i < sunrises.count ? iso.date(from: sunrises[i]) : nil
                        let ss = i < sunsets.count ? iso.date(from: sunsets[i]) : nil
                        DispatchQueue.main.async {
                            self?.weather.sunrise = sr
                            self?.weather.sunset = ss
                        }
                    }
                }
            }

            DispatchQueue.main.async {
                let locName = self?.weather.locationName ?? ""
                self?.weather = WeatherData(
                    temperature: temp,
                    feelsLike: feelsLike,
                    humidity: humidity,
                    windSpeed: windSpeed,
                    conditionCode: code,
                    conditionText: text,
                    conditionIcon: icon,
                    locationName: locName,
                    isAvailable: true,
                    hourly: hourly,
                    daily: daily,
                    uvIndex: uvIndex,
                    visibility: visibility,
                    pressure: pressure,
                    dewPoint: dewPoint,
                    elevation: elevation,
                    sunrise: self?.weather.sunrise,
                    sunset: self?.weather.sunset
                )
            }
        }.resume()
    }

    private func reverseGeocode(_ location: CLLocation) {
        CLGeocoder().reverseGeocodeLocation(location) { [weak self] placemarks, _ in
            guard let place = placemarks?.first else { return }
            let city = place.locality
                ?? place.subLocality
                ?? place.subAdministrativeArea
                ?? place.name
                ?? ""
            guard !city.isEmpty else { return }

            // Build "City, ST" format with abbreviated state/region
            var displayName = city
            if let state = place.administrativeArea {
                let abbr = Self.abbreviateState(state, isoCode: place.isoCountryCode)
                displayName = "\(city), \(abbr)"
            }

            DispatchQueue.main.async {
                self?.weather.locationName = displayName
                UserDefaults.standard.set(displayName, forKey: Self.cachedCityKey)
            }
        }
    }

    /// Abbreviate a state/region name. Uses known US/JP abbreviations, falls back to first 2 chars.
    private static func abbreviateState(_ state: String, isoCode: String?) -> String {
        // US state abbreviations
        let usStates: [String: String] = [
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
        if let abbr = usStates[state] { return abbr }
        // If already short (2-3 chars), use as-is (e.g. "WA", "NSW")
        if state.count <= 3 { return state }
        // For other countries, use first word abbreviation or truncate
        return String(state.prefix(2)).uppercased()
    }

    // MARK: - WMO Weather Code mapping

    /// Daily forecasts use the daytime icon; at night the sun becomes a moon.
    static func describeWeatherCode(_ code: Int, isDay: Bool = true) -> (text: String, icon: String) {
        switch code {
        case 0:         return ("Clear", isDay ? "sun.max.fill" : "moon.stars.fill")
        case 1:         return ("Mostly Clear", isDay ? "sun.max.fill" : "moon.stars.fill")
        case 2:         return ("Partly Cloudy", isDay ? "cloud.sun.fill" : "cloud.moon.fill")
        case 3:         return ("Overcast", "cloud.fill")
        case 45:        return ("Fog", "cloud.fog.fill")
        case 48:        return ("Freezing Fog", "cloud.fog.fill")
        case 51:        return ("Light Drizzle", "cloud.drizzle.fill")
        case 53:        return ("Drizzle", "cloud.drizzle.fill")
        case 55:        return ("Heavy Drizzle", "cloud.drizzle.fill")
        case 56:        return ("Light Freezing Drizzle", "cloud.sleet.fill")
        case 57:        return ("Freezing Drizzle", "cloud.sleet.fill")
        case 61:        return ("Light Rain", "cloud.rain.fill")
        case 63:        return ("Rain", "cloud.rain.fill")
        case 65:        return ("Heavy Rain", "cloud.heavyrain.fill")
        case 66:        return ("Light Freezing Rain", "cloud.sleet.fill")
        case 67:        return ("Heavy Freezing Rain", "cloud.sleet.fill")
        case 71:        return ("Light Snow", "cloud.snow.fill")
        case 73:        return ("Snow", "cloud.snow.fill")
        case 75:        return ("Heavy Snow", "wind.snow")
        case 77:        return ("Snow Grains", "cloud.hail.fill")
        case 80:        return ("Light Showers", isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill")
        case 81:        return ("Showers", "cloud.rain.fill")
        case 82:        return ("Heavy Showers", "cloud.heavyrain.fill")
        case 85:        return ("Light Snow Showers", "cloud.snow.fill")
        case 86:        return ("Heavy Snow Showers", "wind.snow")
        case 95:        return ("Thunderstorm", "cloud.bolt.fill")
        case 96:        return ("Thunderstorm + Light Hail", "cloud.bolt.rain.fill")
        case 99:        return ("Thunderstorm + Hail", "cloud.bolt.rain.fill")
        default:        return ("Unknown", "questionmark.circle")
        }
    }
}
