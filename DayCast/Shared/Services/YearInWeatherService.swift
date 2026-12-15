import Foundation

/// Fetches one city's year so far from Open-Meteo's historical archive
/// (ERA5 reanalysis) and reduces it to a `YearInWeather`.
///
/// The archive trails real time by a few days; trailing days come back null and
/// `YearInWeather.build` skips them, so the recap simply ends a little before today.
enum YearInWeatherService {
  enum FetchError: LocalizedError {
    case noData

    var errorDescription: String? {
      switch self {
      case .noData: "There isn't enough weather history for this place yet."
      }
    }
  }

  struct ArchiveResponse: Decodable {
    let timezone: String?
    let daily: Daily?

    struct Daily: Decodable {
      let time: [String]
      let temperature_2m_max: [Double?]?
      let temperature_2m_min: [Double?]?
      let precipitation_sum: [Double?]?
      let snowfall_sum: [Double?]?
      let wind_gusts_10m_max: [Double?]?
    }
  }

  static let archiveURL = URL(string: "https://archive-api.open-meteo.com/v1/archive")!

  /// Jan 1 through the device's today (or Dec 31 for a past year). The city's time
  /// zone is only known from the response, so this deliberately asks for one day too
  /// many for cities behind the device; `recap` then drops the city's unfinished day.
  /// The archive also rejects an `end_date` after today's UTC date, so the end is
  /// capped there too (devices east of UTC are a day ahead of it each morning).
  static func dateRange(year: Int, now: Date, timeZone: TimeZone) -> (start: String, end: String)? {
    let start = String(format: "%04d-01-01", year)
    let yearEnd = String(format: "%04d-12-31", year)
    let deviceToday = dayFormatter(timeZone: timeZone).string(from: now)
    let utcToday = dayFormatter(timeZone: TimeZone(identifier: "UTC")!).string(from: now)
    // yyyy-MM-dd strings sort the same as the days they name.
    let end = min(yearEnd, deviceToday, utcToday)
    guard end >= start else { return nil }
    return (start, end)
  }

  static func makeURL(
    for location: SavedLocation,
    year: Int,
    unit: TemperatureUnit,
    now: Date = Date(),
    timeZone: TimeZone = .current
  ) -> URL? {
    guard let range = dateRange(year: year, now: now, timeZone: timeZone) else { return nil }
    var components = URLComponents(url: archiveURL, resolvingAgainstBaseURL: false)!
    components.queryItems = [
      URLQueryItem(name: "latitude", value: "\(location.latitude)"),
      URLQueryItem(name: "longitude", value: "\(location.longitude)"),
      URLQueryItem(name: "start_date", value: range.start),
      URLQueryItem(name: "end_date", value: range.end),
      URLQueryItem(
        name: "daily",
        value:
          "temperature_2m_max,temperature_2m_min,precipitation_sum,snowfall_sum,wind_gusts_10m_max"
      ),
      URLQueryItem(name: "timezone", value: "auto"),
      URLQueryItem(name: "temperature_unit", value: unit.openMeteoTemperatureUnit),
      URLQueryItem(name: "wind_speed_unit", value: unit.openMeteoWindSpeedUnit),
      URLQueryItem(name: "precipitation_unit", value: unit == .fahrenheit ? "inch" : "mm"),
    ]
    return components.url
  }

  static func fetch(
    for location: SavedLocation,
    year: Int,
    unit: TemperatureUnit,
    session: URLSession = .shared
  ) async throws -> YearInWeather {
    guard let url = makeURL(for: location, year: year, unit: unit) else {
      throw FetchError.noData
    }
    let (data, response) = try await session.data(from: url)
    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
      throw URLError(
        .badServerResponse,
        userInfo: [NSLocalizedDescriptionKey: "Weather history returned HTTP \(http.statusCode)"]
      )
    }
    let decoded = try JSONDecoder().decode(ArchiveResponse.self, from: data)
    guard
      let recap = recap(
        from: decoded, year: year, locationName: location.name, unit: unit)
    else { throw FetchError.noData }
    return recap
  }

  static func recap(
    from response: ArchiveResponse,
    year: Int,
    locationName: String,
    unit: TemperatureUnit,
    now: Date = Date()
  ) -> YearInWeather? {
    guard let daily = response.daily else { return nil }
    let timeZone = response.timezone.flatMap(TimeZone.init(identifier:)) ?? .current
    let formatter = dayFormatter(timeZone: timeZone)
    let parsed = daily.time.compactMap { formatter.date(from: $0) }
    // A date that fails to parse would shift every later value onto the wrong day.
    guard parsed.count == daily.time.count else { return nil }

    // Keep only days that have ended in the city itself.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let cityToday = calendar.startOfDay(for: now)
    let kept = parsed.prefix { $0 < cityToday }.count
    func trimmed(_ values: [Double?]?) -> [Double?] { Array((values ?? []).prefix(kept)) }

    return YearInWeather.build(
      year: year,
      locationName: locationName,
      unit: unit,
      timeZone: timeZone,
      dates: Array(parsed.prefix(kept)),
      highs: trimmed(daily.temperature_2m_max),
      lows: trimmed(daily.temperature_2m_min),
      precipitation: trimmed(daily.precipitation_sum),
      snowfall: trimmed(daily.snowfall_sum),
      gusts: trimmed(daily.wind_gusts_10m_max)
    )
  }

  private static func dayFormatter(timeZone: TimeZone) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
  }
}
