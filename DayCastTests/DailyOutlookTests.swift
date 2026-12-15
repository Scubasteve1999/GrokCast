import XCTest

@testable import DayCast

final class DailyOutlookTests: XCTestCase {
  private var chicago: TimeZone { TimeZone(identifier: "America/Chicago")! }

  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = chicago
    return calendar
  }

  func testSentenceNamesTheDayAndAvoidsFalseCertainty() {
    let day = DailyForecast(
      date: calendar.date(from: DateComponents(year: 2026, month: 8, day: 25))!,
      high: 94,
      low: 74,
      precipChance: 57,
      weatherCode: 95,
      symbolName: "cloud.bolt.rain.fill",
      uvMax: 8,
      rainSum: nil,
      showersSum: nil,
      snowfallSum: nil,
      sunrise: nil,
      sunset: nil
    )
    let sentence = DailyOutlook.sentence(
      day: day, unit: .fahrenheit, calendar: calendar, timeZone: chicago)
    XCTAssertTrue(sentence.contains("57%"))
    XCTAssertTrue(sentence.localizedCaseInsensitiveContains("thunderstorm"))
    XCTAssertFalse(sentence.localizedCaseInsensitiveContains("will definitely"))
    XCTAssertFalse(sentence.localizedCaseInsensitiveContains("minutecast"))
  }

  func testLowPrecipOmitsChanceClause() {
    let day = DailyForecast(
      date: calendar.date(from: DateComponents(year: 2026, month: 8, day: 26))!,
      high: 90,
      low: 71,
      precipChance: 5,
      weatherCode: 1,
      symbolName: "sun.max.fill",
      uvMax: 7,
      rainSum: nil,
      showersSum: nil,
      snowfallSum: nil,
      sunrise: nil,
      sunset: nil
    )
    let sentence = DailyOutlook.sentence(
      day: day, unit: .fahrenheit, calendar: calendar, timeZone: chicago)
    XCTAssertFalse(sentence.contains("%"))
    XCTAssertTrue(sentence.contains("High 90°"))
  }

  // MARK: - Rest of today

  /// 11:10 PM today, so `isDateInToday` holds whenever the suite runs.
  private var lateTonight: Date {
    calendar.date(bySettingHour: 23, minute: 10, second: 0, of: Date())!
  }

  private func rainyDay(
    _ date: Date, chance: Int = 75, hourlyPrecipMax: Int?? = nil
  ) -> DailyForecast {
    let resolvedHourlyMax = hourlyPrecipMax ?? chance
    return DailyForecast(
      date: calendar.startOfDay(for: date), high: 52, low: 36, precipChance: chance,
      weatherCode: 61, symbolName: "cloud.rain.fill", uvMax: nil, rainSum: 0.4, showersSum: nil,
      snowfallSum: nil, sunrise: nil, sunset: nil, hourlyPrecipMax: resolvedHourlyMax)
  }

  private func hour(_ hour: Int, chance: Int, code: Int, on date: Date) -> HourlyForecast {
    HourlyForecast(
      time: calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date)!,
      temp: 40, precipChance: chance, weatherCode: code, symbolName: "", rain: nil, showers: nil,
      snowfall: nil)
  }

  func testRainThatAlreadyPassedIsNotStillForecastLateTonight() throws {
    let now = lateTonight
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
    let today = rainyDay(now)
    let rest = DailyOutlook.restOfToday(
      today,
      hourly: [
        hour(9, chance: 75, code: 61, on: now),
        hour(23, chance: 5, code: 3, on: now),
        hour(3, chance: 60, code: 61, on: tomorrow),
      ],
      now: now, calendar: calendar)
    XCTAssertEqual(rest?.precipChance, 5)
    XCTAssertEqual(rest?.weatherCode, 3)
    XCTAssertEqual(rest?.high, 52)

    let sentence = DailyOutlook.sentence(
      day: try XCTUnwrap(rest), unit: .fahrenheit, calendar: calendar, timeZone: chicago, isRestOfToday: true)
    XCTAssertEqual(sentence, "Rest of today overcast. High 52°, low 36°.")
  }

  func testDryRestOfTodayNeverNamesRain() {
    // Open-Meteo can pair a rain code with a tiny chance.
    let now = lateTonight
    let rest = DailyOutlook.restOfToday(
      rainyDay(now), hourly: [hour(23, chance: 10, code: 61, on: now)], now: now,
      calendar: calendar)
    XCTAssertEqual(rest?.weatherCode, 3)
  }

  func testRainStillAheadKeepsTheDayForecast() {
    let now = lateTonight
    XCTAssertNil(
      DailyOutlook.restOfToday(
        rainyDay(now), hourly: [hour(23, chance: 75, code: 61, on: now)], now: now,
        calendar: calendar))
  }

  func testLowerRemainingRainChanceIsStated() throws {
    let now = lateTonight
    let rest = DailyOutlook.restOfToday(
      rainyDay(now), hourly: [hour(23, chance: 30, code: 61, on: now)], now: now,
      calendar: calendar)
    let sentence = DailyOutlook.sentence(
      day: try XCTUnwrap(rest), unit: .fahrenheit, calendar: calendar, timeZone: chicago, isRestOfToday: true)
    XCTAssertTrue(sentence.contains("30% chance of rain"), sentence)
  }

  func testOtherDaysAndMissingHoursAreLeftAlone() {
    let now = lateTonight
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
    let dryNow = [hour(23, chance: 0, code: 0, on: now)]
    XCTAssertNil(
      DailyOutlook.restOfToday(rainyDay(tomorrow), hourly: dryNow, now: now, calendar: calendar))
    XCTAssertNil(
      DailyOutlook.restOfToday(rainyDay(now), hourly: [], now: now, calendar: calendar))
  }

  func testHigherDailyAPIChanceDoesNotNarrowWhileHourlyPeakIsAhead() {
    let morning = calendar.date(bySettingHour: 9, minute: 15, second: 0, of: Date())!
    let today = rainyDay(morning, chance: 60, hourlyPrecipMax: .some(40))
    let rest = DailyOutlook.restOfToday(
      today,
      hourly: [
        hour(9, chance: 10, code: 3, on: morning),
        hour(15, chance: 40, code: 61, on: morning),
      ],
      now: morning, calendar: calendar)
    XCTAssertNil(rest)
  }

  func testJustAfterMidnightNeverNarrowsToday() {
    let midnight = calendar.date(bySettingHour: 0, minute: 15, second: 0, of: Date())!
    let today = rainyDay(midnight, chance: 60, hourlyPrecipMax: .some(40))
    let rest = DailyOutlook.restOfToday(
      today,
      hourly: [hour(15, chance: 30, code: 61, on: midnight)],
      now: midnight, calendar: calendar)
    XCTAssertNil(rest)
  }

  func testMissingHourlyProbabilitiesDoNotNarrowToday() {
    let now = lateTonight
    let today = rainyDay(now, chance: 60, hourlyPrecipMax: .some(nil))
    XCTAssertNil(
      DailyOutlook.restOfToday(
        today, hourly: [hour(23, chance: 0, code: 3, on: now)], now: now, calendar: calendar))

    let incompleteSlices = [
      OpenMeteoDailyDerivation.HourlySlice(time: now, precipChance: 40, weatherCode: 61),
      OpenMeteoDailyDerivation.HourlySlice(time: now, precipChance: nil, weatherCode: 61),
    ]
    XCTAssertNil(OpenMeteoDailyDerivation.derivedHourlyPrecipMax(slices: incompleteSlices))
  }

  func testPassedLowRainChanceDropsWetCode() throws {
    let now = lateTonight
    let today = rainyDay(now, chance: 18)
    let rest = DailyOutlook.restOfToday(
      today, hourly: [hour(23, chance: 5, code: 3, on: now)], now: now, calendar: calendar)
    XCTAssertEqual(rest?.precipChance, 5)
    XCTAssertEqual(rest?.weatherCode, 3)

    let sentence = DailyOutlook.sentence(
      day: try XCTUnwrap(rest), unit: .fahrenheit, calendar: calendar, timeZone: chicago,
      isRestOfToday: true)
    XCTAssertEqual(sentence, "Rest of today overcast. High 52°, low 36°.")
  }
}
