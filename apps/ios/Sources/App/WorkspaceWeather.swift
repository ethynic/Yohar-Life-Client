import CoreLocation
import MapKit
import SafariServices
import SwiftUI
import WeatherKit

#if DEBUG
private let openMeteoLicenceURL = URL(string: "https://open-meteo.com/en/licence")!
#endif

@MainActor
@Observable
final class WorkspaceWeather: NSObject, @preconcurrency CLLocationManagerDelegate {
    struct City: Codable, Hashable, Identifiable {
        let name: String
        let region: String
        let latitude: Double
        let longitude: Double
        var id: String { "\(name):\(latitude):\(longitude)" }

        init(name: String, region: String = "", coordinate: CLLocationCoordinate2D) {
            self.name = name
            self.region = region
            latitude = (coordinate.latitude * 10).rounded() / 10
            longitude = (coordinate.longitude * 10).rounded() / 10
        }

        var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }
    }

    struct Reading {
        let temperature: Double
        let condition: String
        let symbol: String
#if !DEBUG
        let attribution: WeatherAttribution
#endif
    }

    private struct Selection: Codable {
        var city: City
        var automatic: Bool
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let locationManager = CLLocationManager()
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    @ObservationIgnored private var reverseTask: Task<Void, Never>?
    private let selectionKey = "workspace.weather.selection"
    private var selection: Selection?
    private var refreshedAt: Date?

    private(set) var reading: Reading?
    private(set) var loading = false
    private(set) var locating = false
    private(set) var unavailable = false
    private(set) var locationNotice: String?

    var city: City? { selection?.city }
    var automatic: Bool { selection?.automatic == true }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selection = defaults.data(forKey: selectionKey).flatMap { try? JSONDecoder().decode(Selection.self, from: $0) }
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func refresh() {
        if loading || locating { return }
        if let refreshedAt, Date.now.timeIntervalSince(refreshedAt) < 15 * 60 { return }
        if automatic { requestLocation(interactive: false) }
        else if let city { fetch(city) }
    }

    func useLocation() {
        requestLocation(interactive: true)
    }

    func selectCity(_ city: City) {
        locating = false
        reverseTask?.cancel()
        locationNotice = nil
        select(city, automatic: false)
    }

    private func requestLocation(interactive: Bool) {
        guard !locating else { return }
        locationNotice = nil
        switch locationManager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            locating = true
            locationManager.requestLocation()
        case .notDetermined where interactive:
            locating = true
            locationManager.requestWhenInUseAuthorization()
        default:
            locationNotice = String(localized: "定位不可用，可以搜索并选择城市。")
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard locating else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
        case .denied, .restricted: locationFailed()
        case .notDetermined: break
        @unknown default: locationFailed()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard locating, let coordinate = locations.last?.coordinate, CLLocationCoordinate2DIsValid(coordinate) else {
            if locating { locationFailed() }
            return
        }
        reverseTask?.cancel()
        reverseTask = Task {
            let approximate = City(name: String(localized: "当前位置"), coordinate: coordinate)
            let request = MKReverseGeocodingRequest(location: approximate.location)
            let mapItems = try? await request?.mapItems
            guard !Task.isCancelled, locating else { return }
            let place = mapItems?.first?.addressRepresentations
            let city = City(name: place?.cityName ?? approximate.name, region: place?.regionName ?? "", coordinate: coordinate)
            locating = false
            select(city, automatic: true)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if locating { locationFailed() }
    }

    private func locationFailed() {
        locating = false
        reverseTask?.cancel()
        locationNotice = String(localized: "定位不可用，可以搜索并选择城市。")
    }

    private func select(_ city: City, automatic: Bool) {
        if selection?.city != city {
            reading = nil
            refreshedAt = nil
        }
        let selection = Selection(city: city, automatic: automatic)
        self.selection = selection
        if let data = try? JSONEncoder().encode(selection) { defaults.set(data, forKey: selectionKey) }
        fetch(city)
    }

    private func fetch(_ city: City) {
        fetchTask?.cancel()
        loading = true
        unavailable = false
        fetchTask = Task {
            do {
                let result = try await Self.conditions(at: city)
                guard !Task.isCancelled else { return }
                reading = result
                refreshedAt = .now
                loading = false
            } catch {
                guard !Task.isCancelled else { return }
                reading = nil
                loading = false
                unavailable = true
            }
        }
    }

    static let suggestedCities: [City] = [
        City(name: "上海", region: "中国", coordinate: .init(latitude: 31.2, longitude: 121.5)),
        City(name: "北京", region: "中国", coordinate: .init(latitude: 39.9, longitude: 116.4)),
        City(name: "杭州", region: "中国", coordinate: .init(latitude: 30.3, longitude: 120.2)),
        City(name: "成都", region: "中国", coordinate: .init(latitude: 30.7, longitude: 104.1)),
    ]

    static func searchCities(_ query: String) async throws -> [City] {
        if let exact = suggestedCities.first(where: { $0.name == query }) { return [exact] }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = .address
        request.addressFilter = MKAddressFilter(including: [.locality])
        let response = try await MKLocalSearch(request: request).start()
        var seen = Set<String>()
        return response.mapItems.compactMap { item in
            let address = item.addressRepresentations
            guard let name = address?.cityName ?? item.name, !name.isEmpty else { return nil }
            let city = City(name: name, region: address?.cityWithContext ?? address?.regionName ?? "",
                            coordinate: item.location.coordinate)
            return seen.insert(city.id).inserted ? city : nil
        }
    }

    nonisolated private static func conditions(at city: City) async throws -> Reading {
#if DEBUG
        struct Response: Decodable {
            struct Current: Decodable {
                let temperature_2m: Double
                let weather_code: Int
                let is_day: Int
            }
            let current: Current
        }
        let url = URL(string: "https://api.open-meteo.com/v1/forecast")!.appending(queryItems: [
            .init(name: "latitude", value: String(city.latitude)),
            .init(name: "longitude", value: String(city.longitude)),
            .init(name: "current", value: "temperature_2m,weather_code,is_day")
        ])
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 12))
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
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
        return Reading(temperature: current.temperature_2m, condition: description.0, symbol: description.1)
#else
        let service = WeatherService.shared
        async let current = service.weather(for: city.location, including: .current)
        async let attribution = service.attribution
        let (weather, source) = try await (current, attribution)
        return Reading(temperature: weather.temperature.converted(to: .celsius).value,
                       condition: weather.condition.description, symbol: weather.symbolName, attribution: source)
#endif
    }
}

struct TodayWeatherButton: View {
    let weather: WorkspaceWeather
    let palette: WorkspacePalette
    let chooseCity: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
#if DEBUG
        weatherSummary
#else
        VStack(alignment: .trailing, spacing: 0) {
            weatherSummary
            if let reading = weather.reading { weatherAttribution(reading) }
        }
#endif
    }

    private var weatherSummary: some View {
        Button(action: chooseCity) { weatherLabel }
            .buttonStyle(.plain)
            .foregroundStyle(palette.accent)
            .accessibilityIdentifier("weather.chooseCity")
    }

    private var weatherLabel: some View {
        VStack(alignment: .trailing, spacing: 1) {
            if let reading = weather.reading {
                Label {
                    Text("\(reading.temperature, format: .number.precision(.fractionLength(0)))°")
                } icon: { Image(systemName: reading.symbol).symbolRenderingMode(.multicolor) }
                .font(.subheadline.weight(.semibold))
                Text(weather.city?.name ?? "")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityLabel("\(weather.city?.name ?? "") · \(reading.condition)")
            } else {
                Label(weather.city == nil ? "选择城市" : "天气", systemImage: "cloud.sun")
                    .font(.subheadline.weight(.semibold))
                if weather.loading || weather.locating {
                    Text("正在更新…").font(.caption).foregroundStyle(.secondary)
                } else if let city = weather.city {
                    Text(weather.unavailable ? "\(city.name) · 暂不可用" : "\(city.name)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .frame(minHeight: 44, alignment: .trailing)
        .contentShape(Rectangle())
    }

#if !DEBUG
    private func weatherAttribution(_ reading: WorkspaceWeather.Reading) -> some View {
        WeatherAttributionLink(destination: reading.attribution.legalPageURL) {
            let mark = colorScheme == .dark
                ? reading.attribution.combinedMarkDarkURL : reading.attribution.combinedMarkLightURL
            AsyncImage(url: mark) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Text("Apple Weather").font(.caption2)
            }
            .frame(height: 12)
        }
    }
#endif
}

private struct WeatherAttributionLink<Label: View>: View {
    let destination: URL
    let label: Label
    @State private var showingLicense = false

    init(destination: URL, @ViewBuilder label: () -> Label) {
        self.destination = destination
        self.label = label()
    }

    var body: some View {
        Link(destination: destination) { label }
            .environment(\.openURL, OpenURLAction { _ in
                showingLicense = true
                return .handled
            })
            .accessibilityIdentifier("weather.attribution")
            .sheet(isPresented: $showingLicense) {
                WeatherAttributionBrowser(url: destination)
                    .ignoresSafeArea()
            }
    }
}

private struct WeatherAttributionBrowser: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

struct WeatherCityPicker: View {
    let weather: WorkspaceWeather
    let dismiss: () -> Void
    @State private var query = ""
    @State private var results: [WorkspaceWeather.City] = []
    @State private var searching = false
    @State private var searchFailed = false

    var body: some View {
        NavigationStack {
            List {
                Button {
                    weather.useLocation()
                } label: {
                    if weather.locating { ProgressView("正在定位…") }
                    else { Label("使用当前位置", systemImage: "location") }
                }
                .disabled(weather.locating)
                .accessibilityIdentifier("weather.useLocation")
                if let notice = weather.locationNotice {
                    Text(verbatim: notice).font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("weather.locationNotice")
                }
                TextField("搜索城市", text: $query)
                    .accessibilityIdentifier("weather.search")
                if searching { ProgressView() }
                if searchFailed {
                    Text("暂时无法搜索城市，请稍后重试。").foregroundStyle(.secondary)
                } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !searching, results.isEmpty {
                    Text("未找到城市").foregroundStyle(.secondary)
                }
                ForEach(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? WorkspaceWeather.suggestedCities : results) { city in
                    Button {
                        weather.selectCity(city)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading) {
                            Text(verbatim: city.name).foregroundStyle(.primary)
                            if city.region != city.name && !city.region.isEmpty {
                                Text(verbatim: city.region).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("weather.city.\(city.name)")
                }
#if DEBUG
                Section {
                    WeatherAttributionLink(destination: openMeteoLicenceURL) {
                        Text("Open-Meteo · 数据许可")
                    }
                } footer: {
                    Text("天气数据由 Open-Meteo 提供。温度取整，天气状况转为文字描述。")
                }
#endif
            }
            .navigationTitle("天气城市")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭", action: dismiss) } }
        }
        .task(id: query) { await search(query) }
        .onChange(of: weather.locating) { wasLocating, locating in
            if wasLocating, !locating, weather.automatic, weather.locationNotice == nil { dismiss() }
        }
        .frame(idealWidth: 335, idealHeight: 430)
    }

    private func search(_ text: String) async {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        searchFailed = false
        results = []
        searching = !name.isEmpty
        guard searching else { return }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let choices = try await WorkspaceWeather.searchCities(name)
            guard !Task.isCancelled else { return }
            results = choices
            searching = false
        } catch {
            guard !Task.isCancelled else { return }
            searchFailed = true
            searching = false
        }
    }
}
