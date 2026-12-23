import Foundation

/// NWS winter precipitation products. One list for the Today / Forecast strip and the
/// radar outlines. Exact names only: "Freezing Fog", "Freeze" and "Extreme Cold"
/// products are not precipitation. Snow Squall Warning stays a storm box.
enum WinterPrecipAlert: Equatable {
  case iceStormWarning
  case winterStormWarning
  case watch
  case advisory

  init?(event: String) {
    switch NWSAlertGrouping.normalizedEvent(event) {
    case "ice storm warning":
      self = .iceStormWarning
    case "winter storm warning", "blizzard warning", "lake effect snow warning":
      self = .winterStormWarning
    case "winter storm watch", "blizzard watch", "lake effect snow watch", "ice storm watch":
      self = .watch
    case "winter weather advisory", "freezing rain advisory", "freezing drizzle advisory",
      "lake effect snow advisory":
      self = .advisory
    default:
      return nil
    }
  }

  /// Products about ice itself. Their name leads the strip. First match wins.
  static let leadingEvents = ["ice storm warning", "freezing rain advisory"]
}

/// Rain / freezing rain / sleet / snow story for the next 24 hours. Pure template, no Grok.
/// Freezing rain is only named when the forecast code says so, never from temperature alone.
struct WinterPrecipOutlook: Equatable {
  enum Precip: Equatable, CaseIterable {
    case rain
    case freezingRain
    case sleet
    /// Snowfall in an hour the code calls rain.
    case mix
    case snow

    var noun: String {
      switch self {
      case .rain: return "rain"
      case .freezingRain: return "freezing rain"
      case .sleet: return "sleet"
      case .mix: return "rain-snow mix"
      case .snow: return "snow"
      }
    }

    var capitalizedNoun: String { noun.prefix(1).uppercased() + noun.dropFirst() }
  }

  /// Consecutive wet hours of one type.
  struct Segment: Equatable {
    let type: Precip
    let start: Date
    fileprivate(set) var end: Date
    let startTemp: Double
    fileprivate(set) var endTemp: Double
  }

  struct Transition: Equatable {
    let from: Precip
    let to: Precip
    let time: Date
    /// False when dry hours separate the two types.
    let isContinuous: Bool
  }

  struct FirstWetHour: Equatable {
    let type: Precip
    let time: Date
    let chance: Int
  }

  let segments: [Segment]
  let transitions: [Transition]
  let headline: String
  let caveat: String?
  let firstWetHour: FirstWetHour?

  static let lookaheadHours = 24
  static let maxTransitions = 2

  var sentence: String { [headline, caveat].compactMap { $0 }.joined(separator: " ") }

  /// The strip owns the precip time on screen, even while a warning owns the summary line.
  var statesTiming: Bool { firstWetHour != nil }

  static func make(
    weather: DayCastWeather, alerts: [NWSAlert], fallbackUnit: TemperatureUnit, now: Date = Date()
  ) -> WinterPrecipOutlook? {
    make(
      hourly: weather.hourly,
      unit: weather.temperatureUnitRawValue.flatMap(TemperatureUnit.init(rawValue:))
        ?? fallbackUnit,
      alerts: alerts,
      now: now,
      calendar: weather.locationCalendar)
  }

  /// `unit` is the unit the hourly temps are stored in.
  static func make(
    hourly: [HourlyForecast], unit: TemperatureUnit, alerts: [NWSAlert], now: Date,
    calendar: Calendar
  ) -> WinterPrecipOutlook? {
    let start = RefsAgreement.floorHour(now)
    let end = start.addingTimeInterval(Double(lookaheadHours) * 3_600)
    let wet: [(hour: HourlyForecast, type: Precip)] =
      hourly
      .filter { $0.time >= start && $0.time < end && isWet($0) }
      .sorted { $0.time < $1.time }
      .compactMap { hour in precip(for: hour).map { (hour, $0) } }
    let events = alerts
      .filter { !$0.isExpired(at: now) && WinterPrecipAlert(event: $0.event) != nil }
      .map(\.event)

    let limits = Limits(unit: unit)
    let isWinter = wet.contains { hour, type in
      switch type {
      case .freezingRain, .sleet, .mix: return true
      case .snow: return hour.temp >= limits.nearFreezingSnow
      case .rain: return hour.temp <= limits.coldRain
      }
    }
    guard isWinter || !events.isEmpty else { return nil }

    guard let first = wet.first, let peak = wet.map(\.hour.precipChance).max() else {
      guard let event = leadingEvent(in: events) ?? events.first else { return nil }
      return WinterPrecipOutlook(
        segments: [], transitions: [], headline: "\(event) in effect.",
        caveat: "The hourly forecast has no clear timing yet. Follow NWS.", firstWetHour: nil)
    }

    let segments = segments(from: wet)
    let transitions = transitions(between: segments)
    let coldestRain = wet.filter { $0.type == .rain && $0.hour.temp <= limits.coldRain }
      .map(\.hour.temp).min()
    let label = { (date: Date) in timeLabel(date, now: now, calendar: calendar) }

    var headline = sayingTomorrowOnce(
      forecastLine(
        segments: segments, transitions: transitions, coldestRain: coldestRain, unit: unit,
        now: now, label: label))
    if let event = leadingEvent(in: events) {
      headline = "\(event) in effect. \(headline)"
    }

    var caveats: [String] = []
    let types = Set(wet.map(\.type))
    // Only two changes fit the headline. Ice is the one type that must never fall off the end.
    if first.type != .freezingRain, !transitions.contains(where: { $0.to == .freezingRain }),
      let ice = segments.first(where: { $0.type == .freezingRain })
    {
      caveats.append("Freezing rain is also forecast around \(label(ice.start)).")
    }
    if let coldestRain, !transitions.isEmpty, types.isDisjoint(with: [.freezingRain, .sleet]) {
      caveats.append(
        "Freezing rain or sleet is possible near \(unit.format(coldestRain)).")
    } else if types == [.snow], wet.contains(where: { $0.hour.temp >= limits.nearFreezingSnow }) {
      caveats.append("Rain or sleet could mix in near freezing.")
    }
    if peak < TodaySummaryLine.likelyChance {
      caveats.append("Chance peaks at \(peak)%.")
    }

    return WinterPrecipOutlook(
      segments: segments,
      transitions: transitions,
      headline: headline,
      caveat: caveats.isEmpty ? nil : caveats.joined(separator: " "),
      firstWetHour: FirstWetHour(
        type: first.type, time: first.hour.time, chance: first.hour.precipChance))
  }

  // MARK: - Hours

  private struct Limits {
    let coldRain: Double
    let nearFreezingSnow: Double

    init(unit: TemperatureUnit) {
      switch unit {
      case .fahrenheit: (coldRain, nearFreezingSnow) = (35, 30)
      case .celsius: (coldRain, nearFreezingSnow) = (1.7, -1)
      }
    }
  }

  private static func isWet(_ hour: HourlyForecast) -> Bool {
    if hour.precipChance >= 30 { return true }
    return hour.precipChance >= 20 && (hour.liquidPrecip >= 0.01 || (hour.snowfall ?? 0) >= 0.1)
  }

  /// Code first, then amounts. Nil when neither names a type: a missing code is stored as 0,
  /// so a high chance alone must not be called rain.
  static func precip(for hour: HourlyForecast) -> Precip? {
    let snow = (hour.snowfall ?? 0) > 0
    let liquid = hour.liquidPrecip > 0
    switch WeatherCondition(fromWMO: hour.weatherCode) {
    case .freezingRain: return .freezingRain
    case .sleet: return .sleet
    case .snow, .snowGrains, .snowShowers: return .snow
    case .drizzle, .rain, .rainShowers: return snow ? .mix : .rain
    case .thunderstorm:
      if snow { return liquid ? .mix : .snow }
      return .rain
    case .clear, .mainlyClear, .overcast, .fog, .unknown:
      if snow { return liquid ? .mix : .snow }
      return liquid ? .rain : nil
    }
  }

  private static func segments(
    from wet: [(hour: HourlyForecast, type: Precip)]
  ) -> [Segment] {
    var result: [Segment] = []
    for (hour, type) in wet {
      let hourEnd = hour.time.addingTimeInterval(3_600)
      if let last = result.last, last.type == type, last.end == hour.time {
        result[result.count - 1].end = hourEnd
        result[result.count - 1].endTemp = hour.temp
      } else {
        result.append(
          Segment(
            type: type, start: hour.time, end: hourEnd, startTemp: hour.temp, endTemp: hour.temp))
      }
    }
    return result
  }

  private static func transitions(between segments: [Segment]) -> [Transition] {
    zip(segments, segments.dropFirst())
      .filter { $0.type != $1.type }
      .prefix(maxTransitions)
      .map {
        Transition(from: $0.type, to: $1.type, time: $1.start, isContinuous: $0.end == $1.start)
      }
  }

  // MARK: - Copy

  private static func forecastLine(
    segments: [Segment], transitions: [Transition], coldestRain: Double?, unit: TemperatureUnit,
    now: Date, label: (Date) -> String
  ) -> String {
    let first = segments[0]
    let opening =
      first.start <= now
      ? first.type.capitalizedNoun : "\(first.type.capitalizedNoun) around \(label(first.start))"

    guard let change = transitions.first else {
      if first.type == .rain, let coldestRain {
        return
          "Rain, but freezing rain or sleet is possible near \(unit.format(coldestRain))."
      }
      let when = first.start <= now ? "\(first.type.capitalizedNoun) now" : opening
      return "\(when), with temps near \(unit.format(first.startTemp))."
    }

    if transitions.count > 1 {
      let next = transitions[1]
      return
        "\(opening), then \(change.to.noun) around \(label(change.time)), \(next.to.noun) by \(label(next.time))."
    }
    guard change.isContinuous else {
      return "\(opening), then \(change.to.noun) around \(label(change.time))."
    }
    return
      "\(change.from.capitalizedNoun) changes to \(change.to.noun) around \(label(change.time))\(tempClause(at: change, segments: segments, unit: unit))."
  }

  /// Only says temps drop or rise when the two shown numbers really differ.
  private static func tempClause(
    at change: Transition, segments: [Segment], unit: TemperatureUnit
  ) -> String {
    guard let before = segments.first(where: { $0.end == change.time }),
      let after = segments.first(where: { $0.start == change.time })
    else { return "" }
    let was = before.endTemp.rounded()
    let becomes = after.startTemp.rounded()
    if becomes < was { return " as temps drop to \(unit.format(after.startTemp))" }
    if becomes > was { return " as temps rise to \(unit.format(after.startTemp))" }
    return ""
  }

  /// "2am" overnight; "10am tomorrow" once the hour could be mistaken for today.
  private static func timeLabel(_ date: Date, now: Date, calendar: Calendar) -> String {
    let hour = RefsAgreement.hourLabel(date, timeZone: calendar.timeZone)
    guard !calendar.isDate(date, inSameDayAs: now), calendar.component(.hour, from: date) >= 6
    else { return hour }
    return "\(hour) tomorrow"
  }

  /// Times run forward, so the first "tomorrow" covers the ones after it.
  private static func sayingTomorrowOnce(_ line: String) -> String {
    let word = " tomorrow"
    guard let first = line.range(of: word) else { return line }
    return line[..<first.upperBound]
      + line[first.upperBound...].replacingOccurrences(of: word, with: "")
  }

  /// Summary line for the same first wet hour, e.g. "Freezing rain likely around 9pm".
  func summary(now: Date, calendar: Calendar) -> TodaySummaryLine.Precip? {
    guard let firstWetHour else { return nil }
    return TodaySummaryLine.Precip(
      noun: firstWetHour.type.capitalizedNoun,
      odds: firstWetHour.chance >= TodaySummaryLine.likelyChance ? "likely" : "possible",
      when: firstWetHour.time <= now
        ? "now" : "around \(Self.timeLabel(firstWetHour.time, now: now, calendar: calendar))",
      start: firstWetHour.time)
  }

  private static func leadingEvent(in events: [String]) -> String? {
    WinterPrecipAlert.leadingEvents.lazy.compactMap { name in
      events.first { NWSAlertGrouping.normalizedEvent($0) == name }
    }.first
  }
}
