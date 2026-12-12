import AppKit
import CoreLocation
import MapKit
import SwiftUI
#if !DEBUG
import Security
import WeatherKit
#endif

struct TodayWeatherCity: Codable, Hashable, Identifiable, Sendable {
    let name: String
    let region: String
    let latitude: Double
    let longitude: Double

    var id: String { "\(name):\(latitude):\(longitude)" }
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }

    init(name: String, region: String = "", coordinate: CLLocationCoordinate2D) {
        self.name = name
        self.region = region
        latitude = (coordinate.latitude * 10).rounded() / 10
        longitude = (coordinate.longitude * 10).rounded() / 10
    }

    static let common = [
        Self(name: "上海", region: "中国", coordinate: .init(latitude: 31.2, longitude: 121.5)),
        Self(name: "北京", region: "中国", coordinate: .init(latitude: 39.9, longitude: 116.4)),
        Self(name: "杭州", region: "中国", coordinate: .init(latitude: 30.3, longitude: 120.2)),
        Self(name: "成都", region: "中国", coordinate: .init(latitude: 30.7, longitude: 104.1)),
    ]
}

struct TodayWeatherReading: Sendable {
    let temperature: Double
    let condition: String
    let symbol: String
#if !DEBUG
    let attribution: WeatherAttribution
#endif
}

@MainActor
@Observable
final class TodayWeather: NSObject, @preconcurrency CLLocationManagerDelegate {
    enum State {
        case idle, loading, loaded(TodayWeatherReading), unavailable
    }

    private static let cityKey = "today.weather.city"
    private static let readingLifetime: TimeInterval = 15 * 60
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let load: @Sendable (TodayWeatherCity) async throws -> TodayWeatherReading
    @ObservationIgnored private var weatherTask: Task<Void, Never>?
    @ObservationIgnored private var reverseTask: Task<Void, Never>?
    @ObservationIgnored private var manager: CLLocationManager?
    @ObservationIgnored private var hasRequestedCoordinates = false
    @ObservationIgnored private var fetchedAt: Date?

    private(set) var city: TodayWeatherCity?
    private(set) var state: State = .idle
    private(set) var locating = false
    private(set) var locationUnavailable = false

    init(defaults: UserDefaults = .standard,
         load: @escaping @Sendable (TodayWeatherCity) async throws -> TodayWeatherReading = TodayWeather.read) {
        self.defaults = defaults
        self.load = load
        if let data = defaults.data(forKey: Self.cityKey),
           let saved = try? JSONDecoder().decode(TodayWeatherCity.self, from: data),
           !saved.name.isEmpty, CLLocationCoordinate2DIsValid(saved.coordinate) {
            city = TodayWeatherCity(name: saved.name, region: saved.region, coordinate: saved.coordinate)
        }
        super.init()
    }

    func refreshIfNeeded(now: Date = .now) {
        guard let city else { return }
        if case .loading = state { return }
        if let fetchedAt,
           (0..<Self.readingLifetime).contains(now.timeIntervalSince(fetchedAt)),
           Calendar.autoupdatingCurrent.isDate(now, inSameDayAs: fetchedAt) { return }
        fetch(city)
    }

    func retry() {
        if case .unavailable = state, let city { fetch(city) }
    }

    func choose(_ city: TodayWeatherCity) {
        guard CLLocationCoordinate2DIsValid(city.coordinate) else { return }
        stopLocating()
        locationUnavailable = false
        self.city = city
        if let data = try? JSONEncoder().encode(city) { defaults.set(data, forKey: Self.cityKey) }
        fetch(city)
    }

    private func fetch(_ city: TodayWeatherCity) {
        weatherTask?.cancel()
        fetchedAt = nil
        state = .loading
        let load = load
        weatherTask = Task { [weak self] in
            do {
                let result = try await load(city)
                guard !Task.isCancelled else { return }
                self?.fetchedAt = .now
                self?.state = .loaded(result)
            } catch {
                guard !Task.isCancelled else { return }
                self?.state = .unavailable
            }
        }
    }

    func useLocation() {
        guard !locating else { return }
        locationUnavailable = false
        locating = true
        let manager = CLLocationManager()
        self.manager = manager
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            locationManagerDidChangeAuthorization(manager)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === self.manager else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            guard !hasRequestedCoordinates else { return }
            hasRequestedCoordinates = true
            manager.requestLocation()
        case .notDetermined:
            break
        default:
            failLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager else { return }
        guard let coordinate = locations.last?.coordinate, CLLocationCoordinate2DIsValid(coordinate) else {
            failLocation()
            return
        }
        manager.delegate = nil
        self.manager = nil
        let approximate = TodayWeatherCity(name: String(localized: "当前位置"), coordinate: coordinate)
        reverseTask = Task { [weak self] in
            let places = try? await CLGeocoder().reverseGeocodeLocation(approximate.location)
            guard !Task.isCancelled, let self else { return }
            let place = places?.first
            let city = TodayWeatherCity(name: place?.locality ?? approximate.name,
                                        region: place?.administrativeArea ?? "", coordinate: approximate.coordinate)
            self.choose(city)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if manager === self.manager { failLocation() }
    }

    private func failLocation() {
        stopLocating()
        locationUnavailable = true
    }

    private func stopLocating() {
        manager?.delegate = nil
        manager = nil
        hasRequestedCoordinates = false
        reverseTask?.cancel()
        reverseTask = nil
        locating = false
    }

    static func search(_ query: String) async throws -> [TodayWeatherCity] {
        let common = TodayWeatherCity.common.filter { $0.name.localizedCaseInsensitiveContains(query) }
        if !common.isEmpty { return common }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = .address
        let response = try await MKLocalSearch(request: request).start()
        var seen: Set<String> = []
        return response.mapItems.compactMap { item in
            let place = item.placemark
            guard let name = place.locality ?? item.name, !name.isEmpty,
                  CLLocationCoordinate2DIsValid(place.coordinate) else { return nil }
            let region = [place.administrativeArea, place.country].compactMap { $0 }
                .filter { $0 != name }.joined(separator: " · ")
            let city = TodayWeatherCity(name: name, region: region, coordinate: place.coordinate)
            return seen.insert(city.id).inserted ? city : nil
        }
    }

    nonisolated static func read(_ city: TodayWeatherCity) async throws -> TodayWeatherReading {
#if DEBUG
        struct Response: Decodable {
            struct Current: Decodable {
                let temperature_2m: Double
                let weather_code: Int
                let is_day: Int
            }
            let current: Current
        }
        // Debug only: the public Open-Meteo API permits non-commercial use.
        let url = URL(string: "https://api.open-meteo.com/v1/forecast")!.appending(queryItems: [
            .init(name: "latitude", value: String(city.latitude)),
            .init(name: "longitude", value: String(city.longitude)),
            .init(name: "current", value: "temperature_2m,weather_code,is_day"),
        ])
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 12))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let current = try JSONDecoder().decode(Response.self, from: data).current
        let description: (String, String)
        switch current.weather_code {
        case 0: description = (String(localized: "晴"), current.is_day == 1 ? "sun.max" : "moon.stars")
        case 1, 2: description = (String(localized: "多云"), current.is_day == 1 ? "cloud.sun" : "cloud.moon")
        case 3: description = (String(localized: "阴"), "cloud")
        case 45, 48: description = (String(localized: "雾"), "cloud.fog")
        case 51...67, 80...82: description = (String(localized: "雨"), "cloud.rain")
        case 71...77, 85, 86: description = (String(localized: "雪"), "cloud.snow")
        case 95...99: description = (String(localized: "雷雨"), "cloud.bolt.rain")
        default: description = (String(localized: "天气"), "cloud")
        }
        return TodayWeatherReading(temperature: current.temperature_2m, condition: description.0, symbol: description.1)
#else
        guard let task = SecTaskCreateFromSelf(nil),
              SecTaskCopyValueForEntitlement(task, "com.apple.developer.weatherkit" as CFString, nil) as? Bool == true else {
            throw URLError(.unsupportedURL)
        }
        let service = WeatherService.shared
        async let current = service.weather(for: city.location, including: .current)
        async let attribution = service.attribution
        let (weather, source) = try await (current, attribution)
        return TodayWeatherReading(temperature: weather.temperature.converted(to: .celsius).value,
                                   condition: weather.condition.description, symbol: weather.symbolName, attribution: source)
#endif
    }
}

struct TodayWeatherButton: View {
    @State private var weather = TodayWeather()
    @State private var showingCities = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Button {
                showingCities.toggle()
            } label: {
                weatherLabel
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .help("城市天气")
            .accessibilityIdentifier("weather.chooseCity")
            .popover(isPresented: $showingCities, arrowEdge: .top) {
                TodayWeatherPicker(weather: weather)
            }
#if !DEBUG
            if case .loaded(let reading) = weather.state {
                let source = reading.attribution
                Link(destination: source.legalPageURL) {
                    AsyncImage(url: colorScheme == .dark ? source.combinedMarkDarkURL : source.combinedMarkLightURL) { image in
                        image.resizable().scaledToFit()
                    } placeholder: {
                        Text("Apple Weather").font(.caption2)
                    }
                    .frame(height: 12)
                }
                .accessibilityLabel("Apple Weather · 数据来源")
                .accessibilityIdentifier("weather.attribution")
            }
#endif
        }
        .task { weather.refreshIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            weather.refreshIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            weather.refreshIfNeeded()
        }
    }

    @ViewBuilder private var weatherLabel: some View {
#if !DEBUG
        if case .loaded(let reading) = weather.state {
            VStack(alignment: .trailing, spacing: 2) {
                TodayWeatherConditions(reading: reading)
                if let city = weather.city { Text(verbatim: city.name).font(.caption).foregroundStyle(.secondary) }
            }
        } else {
            cityStatus
        }
#else
        cityStatus
#endif
    }

    private var cityStatus: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Label {
                if let city = weather.city { Text(verbatim: city.name) }
                else { Text("选择城市") }
            } icon: { Image(systemName: "cloud.sun") }
                .font(.callout.weight(.medium))
                .lineLimit(1)
            switch weather.state {
            case .loading: Text("正在更新…").foregroundStyle(.secondary).font(.caption)
            case .unavailable: Text("天气暂不可用").foregroundStyle(.secondary).font(.caption)
            default: EmptyView()
            }
        }
    }
}

private struct TodayWeatherConditions: View {
    let reading: TodayWeatherReading

    var body: some View {
        Label {
            Text("\(reading.temperature, format: .number.precision(.fractionLength(0)))° · \(reading.condition)")
        } icon: {
            Image(systemName: reading.symbol)
        }
        .font(.callout.weight(.medium))
        .lineLimit(1)
    }
}

private struct TodayWeatherPicker: View {
    let weather: TodayWeather
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var cities: [TodayWeatherCity] = []
    @State private var searching = false
    @State private var searchFailed = false

    private var searchText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("城市天气").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("关闭") { dismiss() }.buttonStyle(.borderless)
            }
            VStack(alignment: .leading, spacing: 4) {
                currentStatus
#if DEBUG
                Link("Open-Meteo · 数据许可", destination: URL(string: "https://open-meteo.com/en/licence")!)
                    .accessibilityIdentifier("weather.attribution")
                Text("天气数据由 Open-Meteo 提供。温度取整，天气状况转为文字描述。")
                    .font(.caption).foregroundStyle(.secondary)
#endif
            }
            TextField("搜索城市", text: $query, prompt: Text("例如：北京"))
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("weather.search")
            Button {
                weather.useLocation()
            } label: {
                if weather.locating { ProgressView("正在定位…").controlSize(.small) }
                else { Label("使用当前位置", systemImage: "location") }
            }
            .buttonStyle(.borderless)
            .disabled(weather.locating)
            .accessibilityIdentifier("weather.useLocation")
            if weather.locationUnavailable {
                Text("定位不可用，可以搜索并选择城市。").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            cityResults
        }
        .padding(16)
        .frame(width: 300)
        .task(id: searchText) { await searchCities() }
    }

    @ViewBuilder private var currentStatus: some View {
        switch weather.state {
        case .loading:
            ProgressView("正在更新…").controlSize(.small)
        case .unavailable:
            HStack {
                Text("天气暂不可用").foregroundStyle(.secondary)
                Spacer()
                Button("重试", action: weather.retry)
            }
        case .loaded(let reading):
#if DEBUG
            HStack {
                if let city = weather.city { Text(verbatim: city.name) }
                Spacer()
                TodayWeatherConditions(reading: reading)
            }
#else
            if let city = weather.city { Text(verbatim: city.name).foregroundStyle(.secondary) }
#endif
        case .idle: EmptyView()
        }
    }

    @ViewBuilder private var cityResults: some View {
        if searching {
            ProgressView().controlSize(.small)
        } else if searchFailed {
            Text("暂时无法搜索城市，请稍后重试。").foregroundStyle(.secondary)
        } else if !searchText.isEmpty && cities.isEmpty {
            Text("未找到城市").foregroundStyle(.secondary)
        } else {
            if searchText.isEmpty { Text("常用城市").font(.subheadline).foregroundStyle(.secondary) }
            ForEach(searchText.isEmpty ? TodayWeatherCity.common : cities) { city in
                Button {
                    weather.choose(city)
                    query = ""
                } label: {
                    HStack {
                        Text(verbatim: city.name)
                        if !city.region.isEmpty { Text(verbatim: city.region).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if city == weather.city { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("weather.city.\(city.name)")
            }
        }
    }

    private func searchCities() async {
        let query = searchText
        cities = []
        searchFailed = false
        searching = !query.isEmpty
        guard searching else { return }
        do {
            try await Task.sleep(for: .milliseconds(275))
            let results = try await TodayWeather.search(query)
            guard !Task.isCancelled else { return }
            cities = Array(results.prefix(6))
            searching = false
        } catch {
            guard !Task.isCancelled else { return }
            searchFailed = true
            searching = false
        }
    }
}
