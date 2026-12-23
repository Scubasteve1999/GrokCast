import XCTest

@testable import DayCast

final class WinterPrecipOutlookTests: XCTestCase {
  private let ct = TimeZone(identifier: "America/Chicago")!
  /// 2026-01-01 18:00 CT.
  private let now = Date(timeIntervalSince1970: 1_767_312_000)

  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = ct
    return calendar
  }

  private func hour(
    _ offset: Int, code: Int, temp: Double, chance: Int = 80, liquid: Double? = nil,
    snow: Double? = nil
  ) -> HourlyForecast {
    HourlyForecast(
      time: now.addingTimeInterval(Double(offset) * 3_600), temp: temp, precipChance: chance,
      weatherCode: code, symbolName: "cloud", rain: liquid, showers: nil, snowfall: snow)
  }

  private func alert(_ event: String, expiresIn: TimeInterval = 3_600) -> NWSAlert {
    NWSAlert(
      id: event, event: event, severity: "Severe", headline: nil, description: nil,
      instruction: nil, expires: now.addingTimeInterval(expiresIn), areaDesc: nil, latitude: nil,
      longitude: nil)
  }

  private func outlook(
    _ hours: [HourlyForecast], unit: TemperatureUnit = .fahrenheit, alerts: [NWSAlert] = [],
    at date: Date? = nil
  ) -> WinterPrecipOutlook? {
    WinterPrecipOutlook.make(
      hourly: hours, unit: unit, alerts: alerts, now: date ?? now, calendar: calendar)
  }

  // MARK: - WMO labels

  func testFreezingRainCodesAreNotCalledSleetOrVariable() {
    for code in [56, 57, 66, 67] {
      let condition = WeatherCondition(fromWMO: code)
      XCTAssertEqual(condition, .freezingRain, "\(code)")
      XCTAssertEqual(condition.displayText, "Freezing Rain")
      XCTAssertEqual(condition.symbolName(), "cloud.sleet.fill")
      XCTAssertEqual(condition.shortPrecipType, "Freezing Rain")
      XCTAssertEqual(condition.backgroundCategory, .sleet)
      XCTAssertTrue(condition.isPrecipitating)
      XCTAssertEqual(RadarFeedCopy.precipWord(for: condition), "Freezing rain")
      XCTAssertEqual(condition.rowSymbolName(precipChance: 5), "cloud.sun.fill")
      XCTAssertTrue(TonightOutlook.isWetCode(code))
    }
    for code in [68, 69, 79] {
      XCTAssertEqual(WeatherCondition(fromWMO: code), .sleet, "\(code)")
      XCTAssertTrue(TonightOutlook.isWetCode(code))
    }
  }

  // MARK: - Hidden

  func testHiddenWhenDryAndCold() {
    XCTAssertNil(outlook((0..<24).map { hour($0, code: 3, temp: 20, chance: 5) }))
  }

  func testHiddenForWarmRain() {
    XCTAssertNil(outlook([hour(1, code: 63, temp: 36, liquid: 0.1)]))
  }

  func testHiddenForPlainColdSnow() {
    XCTAssertNil(outlook([hour(1, code: 73, temp: 22, snow: 0.5)]))
  }

  func testLowChanceNeedsAMeasurableAmount() {
    XCTAssertNil(outlook([hour(1, code: 66, temp: 30, chance: 19, liquid: 0.2)]))
    XCTAssertNil(outlook([hour(1, code: 66, temp: 30, chance: 29, liquid: 0.005)]))
    XCTAssertNotNil(outlook([hour(1, code: 66, temp: 30, chance: 20, liquid: 0.01)]))
    XCTAssertNotNil(outlook([hour(1, code: 69, temp: 30, chance: 20, snow: 0.1)]))
    XCTAssertNotNil(outlook([hour(1, code: 66, temp: 30, chance: 30)]))
  }

  func testHiddenWithoutHours() {
    XCTAssertNil(outlook([]))
  }

  // MARK: - Transitions

  func testRainToFreezingRain() {
    let result = outlook([
      hour(0, code: 61, temp: 36), hour(1, code: 61, temp: 34), hour(2, code: 61, temp: 33),
      hour(3, code: 66, temp: 31),
    ])
    XCTAssertEqual(
      result?.headline, "Rain changes to freezing rain around 9pm as temps drop to 31°F.")
    XCTAssertEqual(result?.transitions.count, 1)
    XCTAssertEqual(result?.segments.map(\.type), [.rain, .freezingRain])
  }

  func testFreezingRainThenSleetThenSnow() {
    var hours = (0..<8).map { hour($0, code: 66, temp: 31) }
    hours += (8..<11).map { hour($0, code: 79, temp: 30) }
    hours += (11..<14).map { hour($0, code: 73, temp: 28) }
    XCTAssertEqual(
      outlook(hours)?.headline, "Freezing rain, then sleet around 2am, snow by 5am.")
  }

  func testLaterStartIsStated() {
    let result = outlook([
      hour(4, code: 66, temp: 31), hour(5, code: 79, temp: 30), hour(6, code: 73, temp: 28),
    ])
    XCTAssertEqual(
      result?.headline, "Freezing rain around 10pm, then sleet around 11pm, snow by 12am.")
  }

  func testAtMostTwoTransitions() {
    let result = outlook([
      hour(0, code: 61, temp: 34), hour(1, code: 66, temp: 31), hour(2, code: 79, temp: 30),
      hour(3, code: 73, temp: 28),
    ])
    XCTAssertEqual(result?.transitions.count, 2)
    XCTAssertEqual(result?.segments.count, 4)
  }

  func testTempsAreNotSaidToDropWhenTheyDoNot() {
    let steady = outlook([hour(0, code: 61, temp: 32), hour(1, code: 66, temp: 32)])
    XCTAssertEqual(steady?.headline, "Rain changes to freezing rain around 7pm.")
    let rising = outlook([hour(0, code: 66, temp: 31), hour(1, code: 61, temp: 34)])
    XCTAssertEqual(
      rising?.headline, "Freezing rain changes to rain around 7pm as temps rise to 34°F.")
  }

  func testDryGapIsNotAChangeover() {
    let result = outlook([
      hour(0, code: 61, temp: 34), hour(1, code: 3, temp: 33, chance: 0),
      hour(5, code: 66, temp: 31),
    ])
    XCTAssertEqual(result?.headline, "Rain, then freezing rain around 11pm.")
  }

  func testNextDaytimeHourSaysTomorrow() {
    let result = outlook([hour(16, code: 66, temp: 31)])
    XCTAssertEqual(
      result?.headline, "Freezing rain around 10am tomorrow, with temps near 31°F.")
  }

  func testTomorrowIsSaidOnce() {
    let result = outlook([
      hour(12, code: 73, temp: 32), hour(16, code: 67, temp: 29), hour(17, code: 75, temp: 30),
    ])
    XCTAssertEqual(
      result?.headline,
      "Snow around 6am tomorrow, then freezing rain around 10am, snow by 11am.")
  }

  func testFreezingRainPastTheSecondChangeIsStillMentioned() {
    let result = outlook([
      hour(0, code: 61, temp: 34), hour(1, code: 73, temp: 32), hour(2, code: 61, temp: 33),
      hour(3, code: 66, temp: 31),
    ])
    XCTAssertEqual(result?.headline, "Rain, then snow around 7pm, rain by 8pm.")
    XCTAssertEqual(result?.caveat, "Freezing rain is also forecast around 9pm.")
  }

  // MARK: - Classification

  func testSnowfallWithARainCodeIsAMix() {
    let result = outlook([hour(0, code: 61, temp: 34, liquid: 0.05, snow: 0.2)])
    XCTAssertEqual(result?.segments.map(\.type), [.mix])
    XCTAssertEqual(result?.headline, "Rain-snow mix now, with temps near 34°F.")
  }

  func testDrizzleAndRainFreezingCodesClassifyAlike() {
    for code in [56, 57, 66, 67] {
      XCTAssertEqual(outlook([hour(0, code: code, temp: 30)])?.segments.map(\.type), [.freezingRain])
    }
  }

  /// `OpenMeteoService` stores a missing weather_code as 0.
  func testMissingCodeFallsBackToAmountsAndNeverInventsAType() {
    XCTAssertEqual(
      outlook([hour(0, code: 0, temp: 32, liquid: 0.1, snow: 0.3)])?.segments.map(\.type), [.mix])
    XCTAssertEqual(
      outlook([hour(0, code: 0, temp: 32, snow: 0.3)])?.segments.map(\.type), [.snow])
    XCTAssertNil(outlook([hour(0, code: 0, temp: 30, chance: 90)]))
  }

  // MARK: - Borderline

  func testBorderlineRainNeverClaimsFreezingRainFromTempAlone() {
    for temp in [33.0, 34.0, 35.0] {
      let result = outlook([hour(2, code: 63, temp: temp)])
      XCTAssertEqual(
        result?.headline,
        "Rain, but freezing rain or sleet is possible near \(Int(temp))°F.")
      XCTAssertEqual(result?.segments.map(\.type), [.rain])
    }
    XCTAssertNil(outlook([hour(2, code: 63, temp: 35.2)]))
    XCTAssertEqual(
      outlook([hour(2, code: 63, temp: 29)])?.headline,
      "Rain, but freezing rain or sleet is possible near 29°F.")
  }

  func testRainToSnowNearFreezingCarriesTheIceCaveat() {
    let result = outlook([hour(0, code: 61, temp: 34), hour(1, code: 73, temp: 32)])
    XCTAssertEqual(result?.headline, "Rain changes to snow around 7pm as temps drop to 32°F.")
    XCTAssertEqual(result?.caveat, "Freezing rain or sleet is possible near 34°F.")
  }

  func testSnowNearFreezingIsShownWithACaveat() {
    let result = outlook([hour(3, code: 73, temp: 32)])
    XCTAssertEqual(result?.headline, "Snow around 9pm, with temps near 32°F.")
    XCTAssertEqual(result?.caveat, "Rain or sleet could mix in near freezing.")
    XCTAssertNotNil(outlook([hour(3, code: 73, temp: 30)]))
    XCTAssertNil(outlook([hour(3, code: 73, temp: 29.9)]))
  }

  func testLowOddsAreSaidOutLoud() {
    XCTAssertEqual(
      outlook([hour(3, code: 66, temp: 31, chance: 35)])?.caveat, "Chance peaks at 35%.")
    XCTAssertNil(outlook([hour(3, code: 66, temp: 31, chance: 50)])?.caveat)
  }

  // MARK: - Celsius

  func testCelsiusThresholdsAndFormat() {
    XCTAssertNil(outlook([hour(0, code: 63, temp: 1.8)], unit: .celsius))
    XCTAssertEqual(
      outlook([hour(0, code: 63, temp: 1.7)], unit: .celsius)?.headline,
      "Rain, but freezing rain or sleet is possible near 2°C.")
    XCTAssertNotNil(outlook([hour(0, code: 73, temp: -1)], unit: .celsius))
    XCTAssertNil(outlook([hour(0, code: 73, temp: -1.1)], unit: .celsius))
    XCTAssertEqual(
      outlook([hour(0, code: 61, temp: 2), hour(1, code: 66, temp: -1)], unit: .celsius)?.headline,
      "Rain changes to freezing rain around 7pm as temps drop to -1°C.")
  }

  // MARK: - Window

  func testPastHoursAreIgnored() {
    XCTAssertNil(outlook([hour(-3, code: 66, temp: 30), hour(-1, code: 66, temp: 30)]))
    let midHour = now.addingTimeInterval(50 * 60)
    XCTAssertEqual(
      outlook([hour(-1, code: 61, temp: 34), hour(0, code: 66, temp: 31)], at: midHour)?.headline,
      "Freezing rain now, with temps near 31°F.")
  }

  func testHoursPastTheNext24AreIgnored() {
    XCTAssertNil(outlook([hour(24, code: 66, temp: 30)]))
    XCTAssertNotNil(outlook([hour(23, code: 66, temp: 30)]))
  }

  // MARK: - Alerts

  func testIceProductsLeadWithTheNWSEvent() {
    let hours = [hour(0, code: 61, temp: 34), hour(1, code: 66, temp: 31)]
    for event in ["Ice Storm Warning", "Freezing Rain Advisory"] {
      XCTAssertEqual(
        outlook(hours, alerts: [alert(event)])?.headline,
        "\(event) in effect. Rain changes to freezing rain around 7pm as temps drop to 31°F.")
    }
  }

  func testWinterAlertShowsPlainSnowWithoutLeading() {
    let result = outlook(
      [hour(1, code: 73, temp: 20)], alerts: [alert("Winter Storm Warning")])
    XCTAssertEqual(result?.headline, "Snow around 7pm, with temps near 20°F.")
    XCTAssertNil(result?.caveat)
  }

  func testAlertWithoutWetHoursInventsNoTiming() {
    let result = outlook(
      [hour(1, code: 3, temp: 20, chance: 5)], alerts: [alert("Winter Storm Watch")])
    XCTAssertEqual(result?.headline, "Winter Storm Watch in effect.")
    XCTAssertEqual(result?.caveat, "The hourly forecast has no clear timing yet. Follow NWS.")
    XCTAssertEqual(result?.statesTiming, false)
  }

  func testNonPrecipAndExpiredAlertsDoNotShowTheStrip() {
    let dry = [hour(1, code: 3, temp: 5, chance: 5)]
    for event in ["Extreme Cold Warning", "Cold Weather Advisory", "Freeze Warning", "Tornado Warning"] {
      XCTAssertNil(outlook(dry, alerts: [alert(event)]), event)
    }
    XCTAssertNil(outlook(dry, alerts: [alert("Ice Storm Warning", expiresIn: -60)]))
  }

  // MARK: - One story

  private func summary(
    _ winter: WinterPrecipOutlook?, warning: String? = nil, refs: RefsAgreementPayload? = nil,
    disagrees: Bool = false, hours: [HourlyForecast] = []
  ) -> String? {
    TodaySummaryLine.sentence(
      warningEvent: warning, refs: refs, ensembleDisagrees: disagrees, winter: winter,
      hourly: hours, now: now, timeZone: ct)
  }

  private func refs(
    _ tier: RefsAgreementTier, from start: Int?, to end: Int = 0, divergent: Bool = false
  ) -> RefsAgreementPayload {
    RefsAgreementPayload(
      agreementTier: tier,
      timingWindow: start.map {
        RefsTimingWindow(
          startLocal: now.addingTimeInterval(Double($0) * 3_600),
          endLocal: now.addingTimeInterval(Double(end) * 3_600), widthHours: end - $0,
          softPeakLocal: nil)
      },
      sources: RefsAgreementSources(
        refsCycle: "12z", domain: "conus", hrrrCycle: nil, labels: ["REFS"]),
      divergence: divergent
        ? RefsDivergence(present: true, hrrrPeakLocal: nil, sentence: "x") : nil,
      asOf: now, parallel: false)
  }

  func testSummaryUsesTheStripNounAndHour() {
    let cases: [(Int, String)] = [
      (66, "Freezing rain"), (79, "Sleet"), (73, "Snow"), (61, "Rain"),
    ]
    for (code, noun) in cases {
      let hours = [hour(3, code: code, temp: 32)]
      let line = summary(outlook(hours), hours: hours)
      XCTAssertEqual(line, "\(noun) likely around 9pm")
      XCTAssertTrue(TodaySummaryLine.statesTiming(line), noun)
    }
    let mix = summary(outlook([hour(0, code: 61, temp: 33, snow: 0.2)]))
    XCTAssertEqual(mix, "Rain-snow mix likely now")
    XCTAssertTrue(TodaySummaryLine.statesTiming(mix))
  }

  func testSummaryNamesTheFirstWetHourNotTheChangeover() {
    let hours = [hour(1, code: 61, temp: 35), hour(4, code: 66, temp: 31)]
    XCTAssertEqual(summary(outlook(hours), hours: hours), "Rain likely around 7pm")
  }

  func testSummarySaysPossibleBelowEvenOdds() {
    let hours = [hour(3, code: 66, temp: 31, chance: 30)]
    let line = summary(outlook(hours), hours: hours)
    XCTAssertEqual(line, "Freezing rain possible around 9pm")
    XCTAssertTrue(TodaySummaryLine.statesTiming(line))
  }

  func testSummaryKeepsWarningFirst() {
    let winter = outlook([hour(3, code: 66, temp: 31)], alerts: [alert("Ice Storm Warning")])
    XCTAssertEqual(
      summary(winter, warning: "Ice Storm Warning"), "Ice Storm Warning in effect · follow NWS")
    XCTAssertEqual(winter?.statesTiming, true)
  }

  func testSummaryNeverStatesASecondEnsembleTime() {
    let winter = outlook([hour(3, code: 66, temp: 31)])
    XCTAssertEqual(
      summary(winter, refs: refs(.locked, from: 2, to: 5)),
      "Freezing rain likely around 9pm · models agree")
    XCTAssertEqual(
      summary(winter, refs: refs(.locked, from: 6, to: 8)),
      "Freezing rain likely around 9pm · timing not locked")
    XCTAssertEqual(
      summary(winter, refs: refs(.dryConsensus, from: nil)),
      "Freezing rain likely around 9pm · timing not locked")
    XCTAssertEqual(
      summary(winter, disagrees: true), "Freezing rain likely around 9pm · timing not locked")
  }

  func testRefsChipHidesOnlyWhenItContradictsTheStrip() {
    let winter = outlook([hour(3, code: 66, temp: 31)])
    XCTAssertTrue(FeedAssembler.showsRefsChip(refs(.locked, from: 2, to: 5), winter: winter))
    XCTAssertFalse(FeedAssembler.showsRefsChip(refs(.locked, from: 6, to: 8), winter: winter))
    XCTAssertFalse(FeedAssembler.showsRefsChip(refs(.dryConsensus, from: nil), winter: winter))
    XCTAssertFalse(
      FeedAssembler.showsRefsChip(refs(.split, from: 2, to: 5, divergent: true), winter: winter))
    XCTAssertTrue(FeedAssembler.showsRefsChip(refs(.dryConsensus, from: nil), winter: nil))
    XCTAssertFalse(FeedAssembler.showsRefsChip(nil, winter: nil))
  }

  func testRowSitsUnderHourlyAndAboveRefs() {
    let rows = FeedAssembler.rows(
      items: [.now, .hourly, .radar], weatherError: nil, showsRefsAgreement: true,
      showsWinterPrecip: true)
    XCTAssertEqual(
      rows, [.item(.now), .item(.hourly), .winterPrecip, .refsAgreement, .item(.radar)])
    XCTAssertFalse(
      FeedAssembler.rows(items: [.now, .radar], weatherError: nil, showsWinterPrecip: true)
        .contains(.winterPrecip))
  }

  func testOutlookDoesNotSayRainOvernightWhenItTurnsToSnow() {
    let hours = [hour(0, code: 63, temp: 38)] + (1..<6).map { hour($0, code: 75, temp: 33) }
    let result = TonightOutlook.make(
      weather: weather(code: 63, text: "Rain", hourly: hours), briefingItems: [],
      unit: .fahrenheit, now: now, isNowWet: true)
    XCTAssertTrue(result.sentence.hasPrefix("Rain to snow overnight"), result.sentence)
    XCTAssertLessThanOrEqual(result.plateSentence.count, TonightOutlook.plateCharacterCount)
  }

  func testOutlookSentenceUsesTheSameNoun() {
    let result = TonightOutlook.make(
      weather: weather(
        code: 3, text: "Overcast", hourly: (0..<6).map { hour($0, code: 66, temp: 31) }),
      briefingItems: [], unit: .fahrenheit, now: now)
    XCTAssertTrue(result.sentence.hasPrefix("Freezing rain overnight"), result.sentence)
    XCTAssertLessThanOrEqual(result.plateSentence.count, TonightOutlook.plateCharacterCount)
  }

  private func weather(code: Int, text: String, hourly: [HourlyForecast]) -> DayCastWeather {
    DayCastWeather(
      location: SavedLocation(name: "Tulsa", latitude: 36.15, longitude: -95.99),
      currentTemp: 31, feelsLike: 25, conditionCode: code, conditionText: text, humidity: 90,
      windSpeed: 5, uvIndex: 0, precipitationChance: 80, high: 35, low: 28,
      symbolName: "cloud.fill", fetchedAt: now, timezoneIdentifier: "America/Chicago",
      airQualityIndex: nil, pm25: nil, pollenLevel: nil,
      hourly: hourly, daily: [], minutely15: [])
  }
}
