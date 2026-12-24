import Foundation

/// One city's calendar year so far, built from Open-Meteo's historical archive.
/// No Grok here: every number is computed from observed reanalysis data.
struct YearInWeather: Equatable {
  /// A single day's record value, e.g. the hottest high of the year.
  struct DayRecord: Equatable {
    let date: Date
    let value: Double
  }

  /// Average high for one calendar month that has data.
  struct MonthHigh: Identifiable, Equatable {
    /// 1 = January.
    let month: Int
    let averageHigh: Double
    var id: Int { month }
  }

  let year: Int
  let locationName: String
  let unit: TemperatureUnit
  let timeZone: TimeZone
  /// First and last day with a recorded high.
  let firstDay: Date
  let lastDay: Date
  let dayCount: Int

  let hottest: DayRecord
  let coldest: DayRecord
  let averageHigh: Double
  let averageLow: Double
  /// Highs at or above 90°F / 32°C.
  let hotDays: Int
  /// Lows at or below 32°F / 0°C.
  let freezingNights: Int

  /// Inches (°F) or millimetres (°C), matching the archive request.
  let totalPrecipitation: Double
  let wetDays: Int
  let wettest: DayRecord?
  /// Inches (°F) or centimetres (°C) — Open-Meteo reports snow in cm in metric.
  let totalSnowfall: Double
  /// mph (°F) or km/h (°C).
  let windiest: DayRecord?

  let monthlyHighs: [MonthHigh]

  var hottestMonth: MonthHigh? { monthlyHighs.max { $0.averageHigh < $1.averageHigh } }
  var coldestMonth: MonthHigh? { monthlyHighs.min { $0.averageHigh < $1.averageHigh } }
}

// MARK: - Season

extension YearInWeather {
  /// The recap is a year-end feature: it shows from Dec 1 through Jan 15 only.
  /// Dec 1–31 of year Y recaps Y; Jan 1–15 of year Y+1 recaps Y (the year that
  /// just ended). Outside that window this returns nil and both entries hide.
  ///
  /// Uses the device's local date. Gregorian on purpose, so the year number is
  /// the one the archive is addressed by whatever calendar the device uses.
  static func recapYear(
    for date: Date = Date(),
    calendar: Calendar = YearInWeather.localGregorianCalendar
  ) -> Int? {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
    if month == 12 { return year }
    if month == 1 && day <= 15 { return year - 1 }
    return nil
  }

  static var localGregorianCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    return calendar
  }
}

// MARK: - Builder

extension YearInWeather {
  static func hotThreshold(for unit: TemperatureUnit) -> Double {
    unit == .fahrenheit ? 90 : 32
  }

  static func freezeThreshold(for unit: TemperatureUnit) -> Double {
    unit == .fahrenheit ? 32 : 0
  }

  /// Reanalysis smears light drizzle across many days, so the 0.01 in gauge minimum
  /// counts roughly half the year as wet. 0.04 in (1 mm) counts days that felt wet.
  static func wetDayThreshold(for unit: TemperatureUnit) -> Double {
    unit == .fahrenheit ? 0.04 : 1
  }

  /// "0.04 in" / "1 mm", for the label under the wet-day count.
  var wetDayThresholdLabel: String {
    unit == .fahrenheit ? "0.04 in" : "1 mm"
  }

  /// Builds the recap from parallel daily arrays. Missing (null) values are skipped,
  /// so the archive's few-day lag at the end of the range does not skew anything.
  /// Returns nil when no day has both a high and a low.
  static func build(
    year: Int,
    locationName: String,
    unit: TemperatureUnit,
    timeZone: TimeZone,
    dates: [Date],
    highs: [Double?],
    lows: [Double?],
    precipitation: [Double?],
    snowfall: [Double?],
    gusts: [Double?]
  ) -> YearInWeather? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone

    func value(_ array: [Double?], _ index: Int) -> Double? {
      index < array.count ? array[index] : nil
    }

    var hottest: DayRecord?
    var coldest: DayRecord?
    var wettest: DayRecord?
    var windiest: DayRecord?
    var highSum = 0.0
    var lowSum = 0.0
    var tempDays = 0
    var hotDays = 0
    var freezingNights = 0
    var precipTotal = 0.0
    var wetDays = 0
    var snowTotal = 0.0
    var monthSums: [Int: (sum: Double, count: Int)] = [:]
    var firstDay: Date?
    var lastDay: Date?

    for (index, date) in dates.enumerated() {
      if let high = value(highs, index), let low = value(lows, index) {
        tempDays += 1
        highSum += high
        lowSum += low
        if firstDay == nil { firstDay = date }
        lastDay = date
        if hottest == nil || high > hottest!.value { hottest = DayRecord(date: date, value: high) }
        if coldest == nil || low < coldest!.value { coldest = DayRecord(date: date, value: low) }
        if high >= hotThreshold(for: unit) { hotDays += 1 }
        if low <= freezeThreshold(for: unit) { freezingNights += 1 }
        let month = calendar.component(.month, from: date)
        let running = monthSums[month] ?? (0, 0)
        monthSums[month] = (running.sum + high, running.count + 1)
      }
      if let precip = value(precipitation, index) {
        precipTotal += precip
        if precip >= wetDayThreshold(for: unit) { wetDays += 1 }
        if precip > 0, wettest == nil || precip > wettest!.value {
          wettest = DayRecord(date: date, value: precip)
        }
      }
      if let snow = value(snowfall, index) {
        snowTotal += snow
      }
      if let gust = value(gusts, index), windiest == nil || gust > windiest!.value {
        windiest = DayRecord(date: date, value: gust)
      }
    }

    guard let hottest, let coldest, let firstDay, let lastDay, tempDays > 0 else { return nil }

    let monthlyHighs = monthSums.keys.sorted().map { month in
      let entry = monthSums[month]!
      return MonthHigh(month: month, averageHigh: entry.sum / Double(entry.count))
    }

    return YearInWeather(
      year: year,
      locationName: locationName,
      unit: unit,
      timeZone: timeZone,
      firstDay: firstDay,
      lastDay: lastDay,
      dayCount: tempDays,
      hottest: hottest,
      coldest: coldest,
      averageHigh: highSum / Double(tempDays),
      averageLow: lowSum / Double(tempDays),
      hotDays: hotDays,
      freezingNights: freezingNights,
      totalPrecipitation: precipTotal,
      wetDays: wetDays,
      wettest: wettest,
      totalSnowfall: snowTotal,
      windiest: windiest,
      monthlyHighs: monthlyHighs
    )
  }
}

// MARK: - Copy

extension YearInWeather {
  var title: String { "Your \(year) in weather" }

  var precipitationUnitLabel: String { unit == .fahrenheit ? "in" : "mm" }
  var snowfallUnitLabel: String { unit == .fahrenheit ? "in" : "cm" }

  func formatPrecipitation(_ value: Double) -> String {
    if unit == .fahrenheit { return String(format: "%.1f in", value) }
    // Whole millimetres read cleanly for yearly totals, but would show a dry
    // climate's wettest day as "0 mm".
    return value < 10 ? String(format: "%.1f mm", value) : "\(Int(value.rounded())) mm"
  }

  func formatSnowfall(_ value: Double) -> String {
    unit == .fahrenheit
      ? String(format: "%.1f in", value)
      : String(format: "%.1f cm", value)
  }

  /// "Jul 28" in the city's own time zone.
  func dayLabel(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "MMM d"
    return formatter.string(from: date)
  }

  /// "Jan 1 – Dec 13".
  var rangeLabel: String { "\(dayLabel(firstDay)) – \(dayLabel(lastDay))" }

  /// `Calendar(identifier:)` has no locale, so its month symbols come back as
  /// placeholders ("M07", "7") until one is set.
  private static let monthSymbolCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = Locale(identifier: "en_US")
    return calendar
  }()

  static func monthInitial(_ month: Int) -> String {
    let symbols = monthSymbolCalendar.veryShortMonthSymbols
    return symbols.indices.contains(month - 1) ? symbols[month - 1] : ""
  }

  static func monthName(_ month: Int) -> String {
    let symbols = monthSymbolCalendar.monthSymbols
    return symbols.indices.contains(month - 1) ? symbols[month - 1] : ""
  }

  /// Two or three plain sentences from the numbers alone. Used when Grok is unavailable
  /// and as the fallback when Grok returns nothing usable.
  var localSummary: String {
    var sentences: [String] = []
    sentences.append(
      "\(locationName) peaked at \(unit.format(hottest.value)) on \(dayLabel(hottest.date)) "
        + "and dropped to \(unit.format(coldest.value)) on \(dayLabel(coldest.date)).")
    // Precipitation is melted water; snowfall is depth. Keep them in separate
    // sentences so the snow never reads as part of the precipitation total.
    sentences.append(
      "\(formatPrecipitation(totalPrecipitation)) of precipitation fell, "
        + (wetDays == 1 ? "with 1 wet day." : "with \(wetDays) wet days."))
    if totalSnowfall >= (unit == .fahrenheit ? 0.1 : 0.3) {
      sentences.append("Snowfall added up to \(formatSnowfall(totalSnowfall)).")
    }
    return sentences.joined(separator: " ")
  }

  /// Facts block handed to Grok. Grok may only restate these numbers.
  var promptFacts: String {
    var lines = [
      "City: \(locationName)",
      "Period: \(rangeLabel), \(year) (\(dayCount) days of data)",
      "Hottest high: \(unit.format(hottest.value)) on \(dayLabel(hottest.date))",
      "Coldest low: \(unit.format(coldest.value)) on \(dayLabel(coldest.date))",
      "Average high / low: \(unit.format(averageHigh)) / \(unit.format(averageLow))",
      "Days at or above \(unit.format(Self.hotThreshold(for: unit))): \(hotDays)",
      "Nights at or below \(unit.format(Self.freezeThreshold(for: unit))): \(freezingNights)",
      "Total precipitation: \(formatPrecipitation(totalPrecipitation)) over \(wetDays) wet days (\(wetDayThresholdLabel) or more)",
      "Total snowfall: \(formatSnowfall(totalSnowfall))",
    ]
    if let wettest {
      lines.append(
        "Wettest day: \(formatPrecipitation(wettest.value)) on \(dayLabel(wettest.date))")
    }
    if let windiest {
      lines.append(
        "Strongest gust: \(unit.formatWind(windiest.value)) on \(dayLabel(windiest.date))")
    }
    if let hottestMonth, let coldestMonth {
      lines.append(
        "Warmest month: \(Self.monthName(hottestMonth.month)) "
          + "(avg high \(unit.format(hottestMonth.averageHigh)))")
      lines.append(
        "Coolest month: \(Self.monthName(coldestMonth.month)) "
          + "(avg high \(unit.format(coldestMonth.averageHigh)))")
    }
    return lines.joined(separator: "\n")
  }

  /// Plain text for the share sheet: title, summary, headline numbers, App Store link.
  func shareText(summary: String) -> String {
    var lines = ["\(locationName): \(title)", "", summary, ""]
    lines.append(
      "Hottest \(unit.format(hottest.value)) · Coldest \(unit.format(coldest.value)) · "
        + "\(formatPrecipitation(totalPrecipitation)) precipitation")
    lines.append("")
    lines.append(ShareAttribution.footer(for: .yearInWeather))
    return lines.joined(separator: "\n")
  }
}

// MARK: - Grok write failures

/// Why "Write it with Grok" failed on the recap, so the summary card can say
/// something specific when today's Grok allowance is used up.
enum YearInWeatherGrokFailure: Equatable {
  case dailyLimit
  case other

  static let genericMessage = "Grok couldn't write this one, so here are the numbers."
  static let dailyLimitMessage =
    "You've used today's Grok writes. Your recap above is still yours to share — try again tomorrow."

  /// The device-side limiter throws `GrokAPIError.dailyLimitReached`; the proxy
  /// answers 429, or an error body that says the limit was reached.
  static func classify(_ error: Error) -> YearInWeatherGrokFailure {
    if let error = error as? GrokAPIError, case .dailyLimitReached = error {
      return .dailyLimit
    }
    if let error = error as? GrokAPIServiceError {
      switch error {
      case .apiError(let statusCode, let message):
        if statusCode == 429 || message.lowercased().contains("limit reached") {
          return .dailyLimit
        }
      case .invalidResponse(let statusCode):
        if statusCode == 429 { return .dailyLimit }
      case .missingAPIKey:
        break
      }
    }
    return .other
  }

  var message: String {
    switch self {
    case .dailyLimit: Self.dailyLimitMessage
    case .other: Self.genericMessage
    }
  }
}
