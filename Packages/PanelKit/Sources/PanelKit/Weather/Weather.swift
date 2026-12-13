import CoreLocation
import Foundation
#if canImport(WeatherKit)
import WeatherKit
#endif

public enum SkyCondition: String, Codable, CaseIterable, Sendable {
    case clear, partlyCloudy, cloudy, fog, drizzle, rain, heavyRain, snow, sleet, thunderstorm, windy

    public var title: String {
        switch self {
        case .clear: return "Clear"
        case .partlyCloudy: return "Partly cloudy"
        case .cloudy: return "Cloudy"
        case .fog: return "Fog"
        case .drizzle: return "Drizzle"
        case .rain: return "Rain"
        case .heavyRain: return "Heavy rain"
        case .snow: return "Snow"
        case .sleet: return "Sleet"
        case .thunderstorm: return "Thunderstorm"
        case .windy: return "Windy"
        }
    }
}

public struct WeatherSnapshot: Equatable, Codable, Sendable {
    public var condition: SkyCondition
    public var temperatureC: Double
    public var isDaylight: Bool
    public var windKph: Double
    public var fetchedAt: Date
    public var source: String

    public init(condition: SkyCondition, temperatureC: Double, isDaylight: Bool, windKph: Double = 0, fetchedAt: Date = Date(), source: String = "") {
        self.condition = condition
        self.temperatureC = temperatureC
        self.isDaylight = isDaylight
        self.windKph = windKph
        self.fetchedAt = fetchedAt
        self.source = source
    }

    public var temperatureF: Double { temperatureC * 9 / 5 + 32 }
}

public struct HomeLocation: Equatable, Codable, Sendable {
    public var name: String
    public var latitude: Double
    public var longitude: Double

    public init(name: String, latitude: Double, longitude: Double) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Salt Lake City, until the user sets their own.
    public static let saltLakeCity = HomeLocation(name: "Salt Lake City", latitude: 40.7608, longitude: -111.8910)
}

/// Fetches current conditions from Apple WeatherKit, falling back to the
/// free Open-Meteo API when WeatherKit isn't enabled for the app.
public struct WeatherProvider: Sendable {
    public var session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func current(at location: HomeLocation) async throws -> WeatherSnapshot {
        #if canImport(WeatherKit)
        if let fromApple = try? await weatherKit(location) { return fromApple }
        #endif
        return try await openMeteo(location)
    }

    #if canImport(WeatherKit)
    func weatherKit(_ location: HomeLocation) async throws -> WeatherSnapshot {
        let w = try await WeatherService.shared.weather(for: CLLocation(latitude: location.latitude, longitude: location.longitude), including: .current)
        return WeatherSnapshot(
            condition: Self.map(w.condition, windKph: w.wind.speed.converted(to: .kilometersPerHour).value),
            temperatureC: w.temperature.converted(to: .celsius).value,
            isDaylight: w.isDaylight,
            windKph: w.wind.speed.converted(to: .kilometersPerHour).value,
            source: "Apple Weather"
        )
    }

    static func map(_ c: WeatherKit.WeatherCondition, windKph: Double) -> SkyCondition {
        switch c {
        case .clear, .mostlyClear, .hot, .frigid: return windKph > 40 ? .windy : .clear
        case .partlyCloudy: return .partlyCloudy
        case .mostlyCloudy, .cloudy: return .cloudy
        case .foggy, .haze, .smoky: return .fog
        case .drizzle: return .drizzle
        case .rain, .sunShowers: return .rain
        case .heavyRain: return .heavyRain
        case .snow, .flurries, .heavySnow, .blizzard, .blowingSnow, .sunFlurries: return .snow
        case .sleet, .freezingRain, .freezingDrizzle, .wintryMix, .hail: return .sleet
        case .thunderstorms, .isolatedThunderstorms, .scatteredThunderstorms, .strongStorms, .tropicalStorm, .hurricane: return .thunderstorm
        case .windy, .breezy, .blowingDust: return .windy
        @unknown default: return .cloudy
        }
    }
    #endif

    func openMeteo(_ location: HomeLocation) async throws -> WeatherSnapshot {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: String(location.latitude)),
            .init(name: "longitude", value: String(location.longitude)),
            .init(name: "current", value: "temperature_2m,weather_code,is_day,wind_speed_10m"),
        ]
        let (data, _) = try await session.data(from: c.url!)
        return try Self.parseOpenMeteo(data)
    }

    public static func parseOpenMeteo(_ data: Data) throws -> WeatherSnapshot {
        struct Response: Decodable {
            struct Current: Decodable {
                var temperature_2m: Double
                var weather_code: Int
                var is_day: Int
                var wind_speed_10m: Double?
            }
            var current: Current
        }
        let r = try JSONDecoder().decode(Response.self, from: data).current
        let wind = r.wind_speed_10m ?? 0
        return WeatherSnapshot(
            condition: wmo(r.weather_code, windKph: wind),
            temperatureC: r.temperature_2m,
            isDaylight: r.is_day == 1,
            windKph: wind,
            source: "Open-Meteo"
        )
    }

    /// WMO weather interpretation codes, as used by Open-Meteo.
    public static func wmo(_ code: Int, windKph: Double) -> SkyCondition {
        let base: SkyCondition
        switch code {
        case 0, 1: base = .clear
        case 2: base = .partlyCloudy
        case 3: base = .cloudy
        case 45, 48: base = .fog
        case 51, 53, 55: base = .drizzle
        case 56, 57, 66, 67: base = .sleet
        case 61, 63, 80, 81: base = .rain
        case 65, 82: base = .heavyRain
        case 71, 73, 75, 77, 85, 86: base = .snow
        case 95, 96, 99: base = .thunderstorm
        default: base = .cloudy
        }
        if windKph > 40, [.clear, .partlyCloudy, .cloudy].contains(base) { return .windy }
        return base
    }
}
