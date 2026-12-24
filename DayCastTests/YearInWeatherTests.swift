import XCTest

@testable import DayCast

final class YearInWeatherTests: XCTestCase {
  private let chicago = TimeZone(identifier: "America/Chicago")!

  private func day(_ string: String) -> Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = chicago
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.date(from: string)!
  }

  private func sampleRecap(unit: TemperatureUnit = .fahrenheit) -> YearInWeather {
    YearInWeather.build(
      year: 2026,
      locationName: "Memphis, TN",
      unit: unit,
      timeZone: chicago,
      dates: [day("2026-01-21"), day("2026-01-22"), day("2026-07-28"), day("2026-07-29")],
      highs: [30, 41, 101, 95],
      lows: [14, 25, 78, 76],
      precipitation: [0, 1.3, 0.005, 0.4],
      snowfall: [0.5, 0, 0, 0],
      gusts: [22, 48, 30, 35]
    )!
  }

  // MARK: - Builder

  func testRecordsAndTotalsComeFromTheDailyArrays() {
    let recap = sampleRecap()

    XCTAssertEqual(recap.hottest, .init(date: day("2026-07-28"), value: 101))
    XCTAssertEqual(recap.coldest, .init(date: day("2026-01-21"), value: 14))
    XCTAssertEqual(recap.averageHigh, (30 + 41 + 101 + 95) / 4, accuracy: 0.001)
    XCTAssertEqual(recap.hotDays, 2)
    XCTAssertEqual(recap.freezingNights, 2)
    XCTAssertEqual(recap.totalPrecipitation, 1.705, accuracy: 0.0001)
    XCTAssertEqual(recap.wettest, .init(date: day("2026-01-22"), value: 1.3))
    XCTAssertEqual(recap.windiest, .init(date: day("2026-01-22"), value: 48))
    XCTAssertEqual(recap.totalSnowfall, 0.5, accuracy: 0.0001)
    XCTAssertEqual(recap.dayCount, 4)
  }

  func testTraceAmountsDoNotCountAsWetDays() {
    // 0.005 in is drizzle, below the 0.04 in wet-day threshold.
    XCTAssertEqual(sampleRecap().wetDays, 2)
  }

  func testWetDayStartsAtFourHundredthsOfAnInch() {
    let recap = YearInWeather.build(
      year: 2026,
      locationName: "Memphis, TN",
      unit: .fahrenheit,
      timeZone: chicago,
      dates: [day("2026-03-01"), day("2026-03-02")],
      highs: [60, 61],
      lows: [40, 41],
      precipitation: [0.03, 0.04],
      snowfall: [0, 0],
      gusts: [10, 10]
    )
    XCTAssertEqual(recap?.wetDays, 1)
  }

  func testMonthlyHighsAverageOnlyMonthsWithData() {
    let recap = sampleRecap()

    XCTAssertEqual(recap.monthlyHighs.map(\.month), [1, 7])
    XCTAssertEqual(recap.monthlyHighs[0].averageHigh, 35.5, accuracy: 0.001)
    XCTAssertEqual(recap.hottestMonth?.month, 7)
    XCTAssertEqual(recap.coldestMonth?.month, 1)
  }

  func testNullTrailingDaysAreSkippedAndEndTheRange() {
    // The archive lags real time, so the newest days arrive as null.
    let recap = YearInWeather.build(
      year: 2026,
      locationName: "Memphis, TN",
      unit: .fahrenheit,
      timeZone: chicago,
      dates: [day("2026-12-10"), day("2026-12-11"), day("2026-12-12")],
      highs: [50, nil, nil],
      lows: [33, nil, nil],
      precipitation: [0.1, nil, nil],
      snowfall: [0, nil, nil],
      gusts: [20, nil, nil]
    )

    XCTAssertEqual(recap?.dayCount, 1)
    XCTAssertEqual(recap?.lastDay, day("2026-12-10"))
  }

  func testNoTemperatureDataMeansNoRecap() {
    let recap = YearInWeather.build(
      year: 2026,
      locationName: "Nowhere",
      unit: .fahrenheit,
      timeZone: chicago,
      dates: [day("2026-01-01")],
      highs: [nil],
      lows: [nil],
      precipitation: [0.2],
      snowfall: [0],
      gusts: [10]
    )
    XCTAssertNil(recap)
  }

  func testCelsiusUsesMetricThresholds() {
    let recap = YearInWeather.build(
      year: 2026,
      locationName: "Lyon",
      unit: .celsius,
      timeZone: chicago,
      dates: [day("2026-01-05"), day("2026-08-05")],
      highs: [2, 33],
      lows: [-3, 20],
      precipitation: [0.1, 4],
      snowfall: [1.2, 0],
      gusts: [40, 25]
    )!

    XCTAssertEqual(recap.hotDays, 1)
    XCTAssertEqual(recap.freezingNights, 1)
    XCTAssertEqual(recap.wetDays, 1, "0.1 mm is below the 1 mm wet-day threshold")
    XCTAssertEqual(recap.formatPrecipitation(recap.totalPrecipitation), "4.1 mm")
    XCTAssertEqual(recap.formatPrecipitation(0.3), "0.3 mm", "small metric amounts keep a decimal")
    XCTAssertEqual(recap.formatPrecipitation(812.4), "812 mm")
    XCTAssertEqual(recap.formatSnowfall(recap.totalSnowfall), "1.2 cm")
  }

  // MARK: - Copy

  func testMonthLabelsAreNamesNotNumbers() {
    XCTAssertEqual(YearInWeather.monthInitial(7), "J")
    XCTAssertEqual(YearInWeather.monthName(7), "July")
    XCTAssertEqual(YearInWeather.monthName(13), "")
  }

  func testLocalSummaryStatesTheRecordsAndTotals() {
    let summary = sampleRecap().localSummary

    XCTAssertTrue(summary.contains("101°F on Jul 28"), summary)
    XCTAssertTrue(summary.contains("14°F on Jan 21"), summary)
    XCTAssertTrue(summary.contains("1.7 in"), summary)
    XCTAssertTrue(summary.contains("2 wet days"), summary)
    XCTAssertTrue(summary.contains("Snowfall added up to 0.5 in."), summary)
    XCTAssertFalse(summary.contains("including"), "snow depth is not part of the precipitation total")
  }

  func testPromptFactsCarryEveryNumberGrokMayQuote() {
    let facts = sampleRecap().promptFacts

    XCTAssertTrue(facts.contains("Hottest high: 101°F on Jul 28"))
    XCTAssertTrue(facts.contains("Wettest day: 1.3 in on Jan 22"))
    XCTAssertTrue(facts.contains("Warmest month: July"))
  }

  func testShareTextCarriesAGrokSummaryWhenOneWasWritten() {
    let text = sampleRecap().shareText(summary: "Grok says it was a scorcher.")

    XCTAssertTrue(text.contains("Grok says it was a scorcher."))
    XCTAssertFalse(text.contains(sampleRecap().localSummary))
    XCTAssertTrue(text.hasSuffix(ShareAttribution.footer(for: .yearInWeather)))
  }

  func testGrokPromptHandsOverOnlyTheComputedFacts() {
    let recap = sampleRecap()
    let prompt = GrokPrompts.yearInWeatherSystemPrompt(facts: recap.promptFacts)

    XCTAssertTrue(prompt.contains(recap.promptFacts))
    XCTAssertTrue(prompt.contains("Use only the facts below."))
    XCTAssertFalse(prompt.lowercased().contains("api key"))
    XCTAssertFalse(GrokPrompts.yearInWeatherUserMessage.isEmpty)
  }

  func testShareTextEndsWithTheCampaignLink() {
    let text = sampleRecap().shareText(summary: "A hot one.")

    XCTAssertTrue(text.hasPrefix("Memphis, TN: Your 2026 in weather"))
    XCTAssertTrue(text.contains("A hot one."))
    XCTAssertTrue(text.hasSuffix(ShareAttribution.footer(for: .yearInWeather)))
  }

  // MARK: - Service

  func testRangeRunsFromJanuaryFirstThroughTheDevicesToday() {
    let range = YearInWeatherService.dateRange(
      year: 2026, now: day("2026-12-15").addingTimeInterval(12 * 3600), timeZone: chicago)

    XCTAssertEqual(range?.start, "2026-01-01")
    // One day long for cities behind the device; `recap` drops the unfinished day.
    XCTAssertEqual(range?.end, "2026-12-15")
  }

  func testEndNeverPassesTodaysUTCDate() {
    // 19:34 UTC Dec 15 is already Dec 16 in Tokyo; the archive refuses Dec 16.
    let now = ISO8601DateFormatter().date(from: "2026-12-15T19:34:00Z")!
    let range = YearInWeatherService.dateRange(
      year: 2026, now: now, timeZone: TimeZone(identifier: "Asia/Tokyo")!)

    XCTAssertEqual(range?.end, "2026-12-15")
  }

  func testPastYearCoversTheWholeYear() {
    let range = YearInWeatherService.dateRange(
      year: 2025, now: day("2026-03-01"), timeZone: chicago)

    XCTAssertEqual(range?.end, "2025-12-31")
  }

  func testNewYearsDayAsksForJustThatDay() {
    let range = YearInWeatherService.dateRange(
      year: 2026, now: day("2026-01-01"), timeZone: chicago)
    XCTAssertEqual(range?.start, "2026-01-01")
    XCTAssertEqual(range?.end, "2026-01-01")
  }

  func testTheCitysUnfinishedDayIsDropped() throws {
    let json = """
      {"timezone": "America/Chicago",
       "daily": {"time": ["2026-07-28", "2026-07-29"], "temperature_2m_max": [90, 99],
                 "temperature_2m_min": [70, 75]}}
      """
    let response = try JSONDecoder().decode(
      YearInWeatherService.ArchiveResponse.self, from: Data(json.utf8))
    let recap = try XCTUnwrap(
      YearInWeatherService.recap(
        from: response, year: 2026, locationName: "Memphis, TN", unit: .fahrenheit,
        now: day("2026-07-29").addingTimeInterval(12 * 3600)))

    XCTAssertEqual(recap.dayCount, 1)
    XCTAssertEqual(recap.hottest.value, 90)
  }

  func testOnlyTheUnfinishedDayMeansNoRecap() throws {
    let json = """
      {"timezone": "America/Chicago",
       "daily": {"time": ["2026-01-01"], "temperature_2m_max": [40],
                 "temperature_2m_min": [30]}}
      """
    let response = try JSONDecoder().decode(
      YearInWeatherService.ArchiveResponse.self, from: Data(json.utf8))
    XCTAssertNil(
      YearInWeatherService.recap(
        from: response, year: 2026, locationName: "Memphis, TN", unit: .fahrenheit,
        now: day("2026-01-01").addingTimeInterval(12 * 3600)))
  }

  func testArchiveURLRequestsTheDailyFieldsInTheUsersUnits() throws {
    let url = try XCTUnwrap(
      YearInWeatherService.makeURL(
        for: .oliveBranch, year: 2026, unit: .celsius, now: day("2026-12-15"), timeZone: chicago))
    let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
    let items = Dictionary(
      uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })

    XCTAssertEqual(components.host, "archive-api.open-meteo.com")
    XCTAssertEqual(items["start_date"], "2026-01-01")
    XCTAssertEqual(items["temperature_unit"], "celsius")
    XCTAssertEqual(items["precipitation_unit"], "mm")
    XCTAssertTrue(items["daily"]?.contains("wind_gusts_10m_max") == true)
  }

  func testDecodesAnArchiveResponseWithNulls() throws {
    let json = """
      {
        "timezone": "America/Chicago",
        "daily": {
          "time": ["2026-07-28", "2026-07-29"],
          "temperature_2m_max": [101.2, null],
          "temperature_2m_min": [78.0, null],
          "precipitation_sum": [0.0, null],
          "snowfall_sum": [0.0, null],
          "wind_gusts_10m_max": [30.1, null]
        }
      }
      """
    let response = try JSONDecoder().decode(
      YearInWeatherService.ArchiveResponse.self, from: Data(json.utf8))
    let recap = try XCTUnwrap(
      YearInWeatherService.recap(
        from: response, year: 2026, locationName: "Memphis, TN", unit: .fahrenheit))

    XCTAssertEqual(recap.hottest.value, 101.2, accuracy: 0.001)
    XCTAssertEqual(recap.dayCount, 1)
    XCTAssertEqual(recap.timeZone.identifier, "America/Chicago")
  }

  func testUnparseableDatesRejectTheWholeResponse() throws {
    let json = """
      {"timezone": "America/Chicago",
       "daily": {"time": ["2026-07-28", "bad"], "temperature_2m_max": [90, 91],
                 "temperature_2m_min": [70, 71]}}
      """
    let response = try JSONDecoder().decode(
      YearInWeatherService.ArchiveResponse.self, from: Data(json.utf8))
    XCTAssertNil(
      YearInWeatherService.recap(
        from: response, year: 2026, locationName: "Memphis, TN", unit: .fahrenheit))
  }

  // MARK: - Entry point

  // MARK: - Season window

  private var chicagoGregorian: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = chicago
    return calendar
  }

  private func recapYear(_ date: String) -> Int? {
    YearInWeather.recapYear(
      for: day(date).addingTimeInterval(12 * 3600), calendar: chicagoGregorian)
  }

  func testRecapIsHiddenOnNovemberThirtieth() {
    XCTAssertNil(recapYear("2026-11-30"))
  }

  func testRecapStartsOnDecemberFirstForThatYear() {
    XCTAssertEqual(recapYear("2026-12-01"), 2026)
  }

  func testRecapOnDecemberThirtyFirstIsThatYear() {
    XCTAssertEqual(recapYear("2026-12-31"), 2026)
  }

  func testRecapOnNewYearsDayIsTheYearThatJustEnded() {
    XCTAssertEqual(recapYear("2027-01-01"), 2026)
  }

  func testRecapOnJanuaryFifteenthIsTheYearThatJustEnded() {
    XCTAssertEqual(recapYear("2027-01-15"), 2026)
  }

  func testRecapIsHiddenFromJanuarySixteenth() {
    XCTAssertNil(recapYear("2027-01-16"))
    XCTAssertNil(recapYear("2027-06-15"))
  }

  func testSeasonUsesTheLocalDate() {
    // 23:30 on Nov 30 in Chicago is already Dec 1 in UTC; the local date decides.
    let lateNovember = day("2026-11-30").addingTimeInterval(23.5 * 3600)
    XCTAssertNil(YearInWeather.recapYear(for: lateNovember, calendar: chicagoGregorian))
    // 00:30 on Jan 16 in Chicago is still Jan 15 in zones further west.
    let earlyJan16 = day("2027-01-16").addingTimeInterval(0.5 * 3600)
    XCTAssertNil(YearInWeather.recapYear(for: earlyJan16, calendar: chicagoGregorian))
  }

  func testJanuaryDateRangeCoversTheWholePriorYear() {
    let year = recapYear("2027-01-10")
    XCTAssertEqual(year, 2026)
    let range = YearInWeatherService.dateRange(
      year: year ?? 0, now: day("2027-01-10").addingTimeInterval(12 * 3600), timeZone: chicago)
    XCTAssertEqual(range?.start, "2026-01-01")
    XCTAssertEqual(range?.end, "2026-12-31")
  }

  func testEntryTitleNamesTheRecapYear() {
    XCTAssertEqual(MoreHubSheet.yearInWeatherTitle(year: 2026), "Your 2026 in weather")
  }

  // MARK: - Grok write failures

  func testDeviceLimiterDailyLimitMapsToTheLimitMessage() {
    let failure = YearInWeatherGrokFailure.classify(
      GrokAPIError.dailyLimitReached(resetsAt: Date()))

    XCTAssertEqual(failure, .dailyLimit)
    XCTAssertEqual(
      failure.message,
      "You've used today's Grok writes. Your recap above is still yours to share — try again tomorrow."
    )
  }

  func testDeviceLimiterDailyLimitWithoutResetDateStillMapsToTheLimitMessage() {
    XCTAssertEqual(
      YearInWeatherGrokFailure.classify(GrokAPIError.dailyLimitReached(resetsAt: nil)), .dailyLimit)
  }

  func testProxyLimitResponsesMapToTheLimitMessage() {
    XCTAssertEqual(
      YearInWeatherGrokFailure.classify(
        GrokAPIServiceError.apiError(statusCode: 429, message: "Too Many Requests")),
      .dailyLimit)
    XCTAssertEqual(
      YearInWeatherGrokFailure.classify(
        GrokAPIServiceError.apiError(statusCode: 403, message: "Daily limit reached")),
      .dailyLimit)
    XCTAssertEqual(
      YearInWeatherGrokFailure.classify(GrokAPIServiceError.invalidResponse(statusCode: 429)),
      .dailyLimit)
  }

  func testOtherGrokFailuresKeepTheGenericMessage() {
    let others: [Error] = [
      GrokAPIServiceError.apiError(statusCode: 500, message: "upstream error"),
      GrokAPIServiceError.apiError(statusCode: 503, message: "temporarily unavailable"),
      GrokAPIServiceError.apiError(statusCode: 401, message: "incorrect api key"),
      GrokAPIServiceError.invalidResponse(statusCode: nil),
      GrokAPIServiceError.missingAPIKey,
      GrokAPIError.proRequired,
      URLError(.notConnectedToInternet),
    ]
    for error in others {
      let failure = YearInWeatherGrokFailure.classify(error)
      XCTAssertEqual(failure, .other, "\(error)")
      XCTAssertEqual(failure.message, "Grok couldn't write this one, so here are the numbers.")
    }
  }

  // MARK: - Share picture

  @MainActor
  func testShareRendererProducesANonEmptyPicture() throws {
    let recap = sampleRecap()
    let image = try XCTUnwrap(
      YearInWeatherShareRenderer.render(recap: recap, summary: recap.localSummary))

    XCTAssertEqual(image.size.width, YearInWeatherShareCard.width)
    XCTAssertGreaterThan(image.size.height, 300)
    XCTAssertEqual(image.scale, YearInWeatherShareRenderer.scale)
    let data = try XCTUnwrap(image.pngData())
    XCTAssertGreaterThan(data.count, 10_000)
  }

  @MainActor
  func testSharePayloadCarriesTheTextAndCampaignLink() {
    let recap = sampleRecap()
    let payload = YearInWeatherShareRenderer.payload(recap: recap, summary: "A hot one.")

    XCTAssertEqual(payload.text, recap.shareText(summary: "A hot one."))
    XCTAssertEqual(payload.url, ShareAttribution.appStoreURL(for: .yearInWeather))
    XCTAssertTrue(payload.url.absoluteString.contains("share_year_in_weather"))
    XCTAssertNotNil(payload.image)
  }

  // MARK: - Storm card layout

  func testStormCardClearanceUsesTheMeasuredRailWidth() {
    // Rail: 44 pt button + 8 pt padding each side = 60, plus 12 pt trailing inset, plus 8 pt gap.
    XCTAssertEqual(RadarMapChromeLayout.stormCardTrailingClearance(railWidth: 60), 80)
    // Before the rail is measured, fall back to the same token size.
    XCTAssertEqual(RadarMapChromeLayout.stormCardTrailingClearance(railWidth: 0), 80)
    // A wider rail (for example larger controls) pushes the card further left.
    XCTAssertEqual(RadarMapChromeLayout.stormCardTrailingClearance(railWidth: 72), 92)
    // The old inset (44 + 24 = 68) was narrower than the rail's footprint (60 + 12 = 72).
    XCTAssertGreaterThan(
      RadarMapChromeLayout.stormCardTrailingClearance(railWidth: 60),
      DesignTokens.Layout.minHitTarget + DesignTokens.Spacing.space24)
  }
}
