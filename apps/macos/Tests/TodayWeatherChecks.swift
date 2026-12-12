import CoreLocation
import Foundation

@main
@MainActor
struct TodayWeatherChecks {
    private actor Forecast {
        private var pending: [String: CheckedContinuation<TodayWeatherReading, Error>] = [:]
        private(set) var count = 0

        func read(_ city: TodayWeatherCity) async throws -> TodayWeatherReading {
            count += 1
            return try await withCheckedThrowingContinuation { pending[city.name] = $0 }
        }

        func hasRequest(_ city: TodayWeatherCity) -> Bool { pending[city.name] != nil }

        func finish(_ city: TodayWeatherCity, result: Result<TodayWeatherReading, Error>) {
            guard let request = pending.removeValue(forKey: city.name) else {
                preconditionFailure("No pending forecast for \(city.name)")
            }
            request.resume(with: result)
        }
    }

    static func main() async throws {
        let suite = "life.yohar.tests.today-weather.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let forecast = Forecast()
        let weather = TodayWeather(defaults: defaults, load: forecast.read)
        let beijing = TodayWeatherCity(name: "北京", coordinate: .init(latitude: 39.94, longitude: 116.44))
        let shanghai = TodayWeatherCity(name: "上海", coordinate: .init(latitude: 31.23, longitude: 121.47))
        precondition(beijing.latitude == 39.9 && beijing.longitude == 116.4)

        weather.refreshIfNeeded()
        precondition(weather.city == nil)
        weather.choose(beijing)
        try await wait { await forecast.hasRequest(beijing) }
        weather.choose(shanghai)
        try await wait { await forecast.hasRequest(shanghai) }
        await forecast.finish(shanghai, result: .failure(URLError(.notConnectedToInternet)))
        try await wait { if case .unavailable = weather.state { true } else { false } }
        precondition(weather.city == shanghai)
        await forecast.finish(beijing, result: .success(reading(99)))

        weather.retry()
        try await wait { await forecast.hasRequest(shanghai) }
        await forecast.finish(shanghai, result: .success(reading(12)))
        try await wait { if case .loaded = weather.state { true } else { false } }
        guard case .loaded(let current) = weather.state, current.temperature == 12 else {
            preconditionFailure("Late result overwrote the current city")
        }
        let loadedAt = Date.now
        weather.refreshIfNeeded(now: loadedAt)
        let count = await forecast.count
        precondition(count == 3)
        weather.refreshIfNeeded(now: loadedAt.addingTimeInterval(16 * 60))
        weather.refreshIfNeeded(now: loadedAt.addingTimeInterval(16 * 60))
        try await wait { await forecast.hasRequest(shanghai) }
        guard case .loading = weather.state else { preconditionFailure("Expired reading remained visible") }
        let afterExpiry = await forecast.count
        precondition(afterExpiry == 4)
        await forecast.finish(shanghai, result: .success(reading(11)))
        try await wait { if case .loaded = weather.state { true } else { false } }
        weather.refreshIfNeeded(now: loadedAt.addingTimeInterval(24 * 60 * 60))
        try await wait { await forecast.hasRequest(shanghai) }
        await forecast.finish(shanghai, result: .success(reading(10)))
        precondition(TodayWeather(defaults: defaults, load: forecast.read).city == shanghai)
        print("macOS Today weather checks passed")
    }

    private static func reading(_ temperature: Double) -> TodayWeatherReading {
        TodayWeatherReading(temperature: temperature, condition: "晴", symbol: "sun.max")
    }

    private static func wait(_ ready: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await ready() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Weather fixture timed out")
    }
}
