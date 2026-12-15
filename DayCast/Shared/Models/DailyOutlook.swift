import Foundation

/// Template day blurb for This Week / Daily. No Grok. No invented storms.
enum DailyOutlook {
  /// Today narrowed to the hours still ahead, or nil when the full-day forecast still
  /// holds. Open-Meteo's daily chance covers the whole calendar day, so without this,
  /// morning rain still reads as "75% chance of rain" at 11 PM.
  static func restOfToday(
    _ day: DailyForecast,
    hourly: [HourlyForecast],
    now: Date = Date(),
    calendar: Calendar
  ) -> DailyForecast? {
    guard
      day.precipChance >= 15,
      let hourlyPeak = day.hourlyPrecipMax,
      hourlyPeak >= 15,
      calendar.isDate(day.date, inSameDayAs: now)
    else { return nil }
    let thisHour = calendar.dateInterval(of: .hour, for: now)?.start ?? now
    guard thisHour > calendar.startOfDay(for: now) else { return nil }
    let ahead = hourly.filter {
      $0.time >= thisHour && calendar.isDate($0.time, inSameDayAs: now)
    }
    guard let chance = ahead.map(\.precipChance).max(), chance < hourlyPeak else {
      return nil
    }

    // Below 20% the sentence gives no rain chance, so it must not name rain either.
    let code =
      chance >= 20
      ? ahead.first { $0.precipChance == chance }?.weatherCode
      : ahead.first { !TonightOutlook.isWetCode($0.weatherCode) }?.weatherCode
    let condition = WeatherCondition(fromWMO: code ?? 3)
    return DailyForecast(
      date: day.date, high: day.high, low: day.low, precipChance: chance,
      weatherCode: code ?? 3, symbolName: condition.symbolName(), uvMax: day.uvMax,
      rainSum: day.rainSum, showersSum: day.showersSum, snowfallSum: day.snowfallSum,
      sunrise: day.sunrise, sunset: day.sunset, hourlyPrecipMax: day.hourlyPrecipMax)
  }

  static func sentence(
    day: DailyForecast,
    unit: TemperatureUnit,
    calendar: Calendar,
    timeZone: TimeZone,
    isRestOfToday: Bool = false
  ) -> String {
    let condition = WeatherCondition(fromWMO: day.weatherCode)
    let weekday =
      isRestOfToday
      ? "Rest of today"
      : heading(date: day.date, calendar: calendar, timeZone: timeZone)
    let sky = condition.displayText
    let high = unit.formatShort(day.high)
    let low = unit.formatShort(day.low)
    var line = "\(weekday) \(sky.lowercased()). High \(high), low \(low)."
    if day.precipChance >= 20 {
      let type = condition.rowPrecipTypeLabel(precipChance: day.precipChance).lowercased()
      line += " \(day.precipChance)% chance of \(type)."
    }
    return line
  }

  static func heading(date: Date, calendar: Calendar, timeZone: TimeZone) -> String {
    if calendar.isDateInToday(date) { return "Today" }
    return LocationTimezone.formatter(dateFormat: "EEE, MMM d", timeZone: timeZone)
      .string(from: date)
  }

  static func weekday(date: Date, calendar: Calendar, timeZone: TimeZone) -> String {
    if calendar.isDateInToday(date) { return "Today" }
    return LocationTimezone.formatter(dateFormat: "EEE", timeZone: timeZone)
      .string(from: date)
  }

  static func dayNumber(date: Date, timeZone: TimeZone) -> String {
    LocationTimezone.formatter(dateFormat: "d", timeZone: timeZone).string(from: date)
  }
}
