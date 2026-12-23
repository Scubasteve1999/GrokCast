import XCTest

@testable import DayCast

final class FeedAssemblerTests: XCTestCase {
  func testDefaultOrderPreservedForFullSnapshot() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 2,
      hasHourly: true,
      hasDaily: true,
      hasPrecipContent: true,
      showFireCard: true,
      showHealth: true
    )
    XCTAssertTrue(FeedAssembler.isRadarStory(snapshot))
    XCTAssertEqual(
      FeedAssembler.items(from: snapshot),
      [
        .now, .alerts, .hourly, .radar, .health, .daily, .nearby,
      ]
    )
  }

  func testDryCityStillShowsRadarBeforeNews() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 0,
      hasHourly: true,
      hasDaily: true,
      hasPrecipContent: false,
      showFireCard: true,
      isNowWet: false
    )
    XCTAssertFalse(FeedAssembler.isRadarStory(snapshot))
    let items = FeedAssembler.items(from: snapshot)
    XCTAssertEqual(
      items,
      [.now, .hourly, .radar, .daily, .nearby]
    )
    XCTAssertLessThan(items.firstIndex(of: .hourly)!, items.firstIndex(of: .radar)!)
  }

  func testHidesCardsWithoutMeaningfulData() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 0,
      hasHourly: true,
      hasDaily: false,
      hasPrecipContent: false,
      showFireCard: false
    )
    XCTAssertEqual(
      FeedAssembler.items(from: snapshot),
      [.now, .hourly, .radar]
    )
  }

  func testStormSnapshotFirstFiveAreGlanceCards() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 2,
      hasHourly: true,
      hasDaily: true,
      hasPrecipContent: true,
      showFireCard: true,
      hasLocalBriefing: true
    )
    let items = FeedAssembler.items(from: snapshot)
    XCTAssertEqual(
      Array(items.prefix(5)),
      [.now, .alerts, .hourly, .radar, .yourNews]
    )
    XCTAssertLessThan(items.firstIndex(of: .hourly)!, items.firstIndex(of: .radar)!)
    XCTAssertLessThan(items.firstIndex(of: .radar)!, items.firstIndex(of: .yourNews)!)
    XCTAssertLessThan(items.firstIndex(of: .yourNews)!, items.firstIndex(of: .daily)!)
  }

  func testWetNowKeepsRadarAfterHourly() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 0,
      hasHourly: true,
      hasDaily: true,
      hasPrecipContent: false,
      showFireCard: false,
      isNowWet: true
    )
    XCTAssertTrue(FeedAssembler.isRadarStory(snapshot))
    XCTAssertEqual(
      FeedAssembler.items(from: snapshot),
      [.now, .hourly, .radar, .daily]
    )
  }

  func testWarnedDryPointKeepsRadarAfterAlerts() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 1,
      hasHourly: true,
      hasDaily: true,
      hasPrecipContent: false,
      showFireCard: false,
      isNowWet: false,
      hasRadarRelevantAlert: true
    )
    XCTAssertTrue(FeedAssembler.isRadarStory(snapshot))
    XCTAssertEqual(
      FeedAssembler.items(from: snapshot),
      [.now, .alerts, .hourly, .radar, .daily]
    )
  }

  func testPrecipStoryKeepsRadarAfterHourly() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 0,
      hasHourly: true,
      hasDaily: true,
      hasPrecipContent: true,
      showFireCard: false,
      isNowWet: false
    )
    XCTAssertTrue(FeedAssembler.isRadarStory(snapshot))
    XCTAssertEqual(
      FeedAssembler.items(from: snapshot),
      [.now, .hourly, .radar, .daily]
    )
  }

  func testEmptyWeatherHidesEverything() {
    XCTAssertTrue(FeedAssembler.items(from: .empty).isEmpty)
  }

  func testAlertsAppearOnlyWhenPresent() {
    var snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 0,
      hasHourly: false,
      hasDaily: false,
      hasPrecipContent: false,
      showFireCard: false
    )
    XCTAssertFalse(FeedAssembler.items(from: snapshot).contains(.alerts))
    snapshot.alertCount = 1
    XCTAssertTrue(snapshot.showAlertsSlot)
    XCTAssertEqual(
      FeedAssembler.items(from: snapshot),
      [.now, .alerts, .radar]
    )
    XCTAssertTrue(FeedAssembler.items(from: snapshot).contains(.alerts))
  }

  func testBuilderZeroNWSDoesNotEarnAlertsSlot() {
    let weather = DayCastWeather(
      location: SavedLocation(name: "Tampa", latitude: 27.95, longitude: -82.46),
      currentTemp: 75,
      feelsLike: 76,
      conditionCode: 61,
      conditionText: "Rain",
      humidity: 80,
      windSpeed: 8,
      uvIndex: 2,
      precipitationChance: 70,
      high: 82,
      low: 70,
      symbolName: "cloud.rain.fill",
      fetchedAt: Date(),
      timezoneIdentifier: "America/New_York",
      airQualityIndex: nil,
      pm25: nil,
      pollenLevel: nil,
      hourly: [],
      daily: [],
      minutely15: []
    )
    let snapshot = FeedSnapshotBuilder.make(weather: weather, alerts: [])
    XCTAssertEqual(snapshot.alertCount, 0)
    XCTAssertFalse(snapshot.showHealth)
    XCTAssertFalse(snapshot.showAlertsSlot)
    let items = FeedAssembler.items(from: snapshot)
    XCTAssertEqual(items.first, .now)
    XCTAssertFalse(items.contains(.alerts))
    XCTAssertFalse(items.contains(.health))
    XCTAssertTrue(snapshot.isNowWet)
  }

  func testBuilderMarksDryNow() {
    let weather = DayCastWeather(
      location: SavedLocation(name: "Olive Branch", latitude: 34.96, longitude: -89.83),
      currentTemp: 82,
      feelsLike: 83,
      conditionCode: 0,
      conditionText: "Clear",
      humidity: 40,
      windSpeed: 5,
      uvIndex: 7,
      precipitationChance: 0,
      high: 88,
      low: 68,
      symbolName: "sun.max.fill",
      fetchedAt: Date(),
      timezoneIdentifier: "America/Chicago",
      airQualityIndex: nil,
      pm25: nil,
      pollenLevel: nil,
      hourly: [],
      daily: [],
      minutely15: []
    )
    let snapshot = FeedSnapshotBuilder.make(weather: weather, alerts: [])
    XCTAssertFalse(snapshot.isNowWet)
    XCTAssertFalse(snapshot.showHealth)
    XCTAssertFalse(FeedAssembler.isRadarStory(snapshot))
  }

  func testBuilderTreatsHRRRRainNowAsWetWhenWMOIsClear() {
    let now = Date()
    let wetSlots: [MinutelyForecast] = (0..<8).map { index in
      MinutelyForecast(
        time: now.addingTimeInterval(Double(index) * 15 * 60),
        precipitation: 0.05,
        precipChance: 80)
    }
    let weather = DayCastWeather(
      location: SavedLocation(name: "Olive Branch", latitude: 34.96, longitude: -89.83),
      currentTemp: 82,
      feelsLike: 83,
      conditionCode: 0,
      conditionText: "Clear",
      humidity: 40,
      windSpeed: 5,
      uvIndex: 7,
      precipitationChance: 10,
      high: 88,
      low: 68,
      symbolName: "sun.max.fill",
      fetchedAt: now,
      timezoneIdentifier: "America/Chicago",
      airQualityIndex: nil,
      pm25: nil,
      pollenLevel: nil,
      hourly: [],
      daily: [],
      minutely15: wetSlots
    )
    let snapshot = FeedSnapshotBuilder.make(weather: weather, alerts: [])
    XCTAssertTrue(snapshot.isNowWet)
    XCTAssertTrue(FeedAssembler.isRadarStory(snapshot))
  }

  func testFireCardIndependentOfWeatherExtras() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 0,
      hasHourly: false,
      hasDaily: false,
      hasPrecipContent: false,
      showFireCard: true
    )
    XCTAssertEqual(
      FeedAssembler.items(from: snapshot),
      [.now, .radar, .nearby]
    )
  }

  func testSunDoesNotEarnNearby() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 0,
      hasHourly: false,
      hasDaily: false,
      hasPrecipContent: false,
      showFireCard: false
    )
    XCTAssertEqual(
      FeedAssembler.items(from: snapshot),
      [.now, .radar]
    )
    XCTAssertFalse(FeedAssembler.items(from: snapshot).contains(.nearby))
  }

  func testElevatedHealthAppearsWhenFlagged() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 0,
      hasHourly: false,
      hasDaily: false,
      hasPrecipContent: false,
      showFireCard: false,
      showHealth: true
    )
    XCTAssertEqual(
      FeedAssembler.items(from: snapshot),
      [.now, .radar, .health]
    )
  }

  func testCalmDayHidesConditionsAndNearby() {
    XCTAssertFalse(
      ConditionsVisibility.shouldShow(
        aqi: 42, visibilityMeters: 16_000, hasNWSAirQualityAlert: false)
    )
    XCTAssertTrue(
      ConditionsVisibility.shouldShow(
        aqi: 75, visibilityMeters: 16_000, hasNWSAirQualityAlert: false)
    )
    XCTAssertTrue(
      ConditionsVisibility.shouldShow(
        aqi: 40, visibilityMeters: 4_000, hasNWSAirQualityAlert: false)
    )
    XCTAssertTrue(
      ConditionsVisibility.shouldShow(
        aqi: 40, visibilityMeters: 16_000, hasNWSAirQualityAlert: true)
    )
    XCTAssertFalse(ConditionsVisibility.showsPrecipTile(isNowWet: true))
    XCTAssertTrue(ConditionsVisibility.showsPrecipTile(isNowWet: false))
  }

  func testYourNewsSitsAfterRadarWhenBriefingExists() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 0,
      hasHourly: true,
      hasDaily: true,
      hasPrecipContent: false,
      showFireCard: false,
      hasLocalBriefing: true
    )
    let items = FeedAssembler.items(from: snapshot)
    XCTAssertEqual(items, [.now, .hourly, .radar, .yourNews, .daily])
    XCTAssertLessThan(items.firstIndex(of: .radar)!, items.firstIndex(of: .yourNews)!)
    XCTAssertLessThan(items.firstIndex(of: .hourly)!, items.firstIndex(of: .radar)!)
  }

  func testYourNewsHiddenWhenBriefingEmpty() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 0,
      hasHourly: true,
      hasDaily: true,
      hasPrecipContent: false,
      showFireCard: false
    )
    XCTAssertFalse(snapshot.isLocalBriefingPending)
    XCTAssertFalse(FeedAssembler.items(from: snapshot).contains(.yourNews))
  }

  func testYourNewsHeldWhenBriefingPending() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 0,
      hasHourly: true,
      hasDaily: true,
      hasPrecipContent: false,
      showFireCard: false,
      isLocalBriefingPending: true
    )
    let items = FeedAssembler.items(from: snapshot)
    XCTAssertEqual(items, [.now, .hourly, .radar, .yourNews, .daily])
    XCTAssertLessThan(items.firstIndex(of: .yourNews)!, items.firstIndex(of: .daily)!)
  }

  func testStoryDayKeepsYourNewsAfterHourly() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 2,
      hasHourly: true,
      hasDaily: true,
      hasPrecipContent: true,
      showFireCard: false,
      hasLocalBriefing: true
    )
    XCTAssertEqual(
      FeedAssembler.items(from: snapshot),
      [.now, .alerts, .hourly, .radar, .yourNews, .daily]
    )
  }

  func testDryNextEventShowsRadarAfterHourly() {
    let snapshot = FeedSnapshot(
      hasWeather: true,
      alertCount: 0,
      hasHourly: true,
      hasDaily: true,
      hasPrecipContent: false,
      showFireCard: false
    )
    XCTAssertFalse(FeedAssembler.isRadarStory(snapshot))
    let items = FeedAssembler.items(from: snapshot)
    XCTAssertEqual(items, [.now, .hourly, .radar, .daily])
    XCTAssertLessThan(items.firstIndex(of: .hourly)!, items.firstIndex(of: .radar)!)
  }

  func testHeatAdvisoryOnDryAfternoonIsNotRadarStory() {
    let weather = dryOliveBranchWeather()
    let snapshot = FeedSnapshotBuilder.make(
      weather: weather,
      alerts: [makeAlert(event: "Heat Advisory", severity: "Moderate")]
    )
    XCTAssertFalse(snapshot.isNowWet)
    XCTAssertFalse(snapshot.hasPrecipContent)
    XCTAssertFalse(snapshot.hasRadarRelevantAlert)
    XCTAssertFalse(snapshot.showHealth)
    XCTAssertTrue(snapshot.showAlertsSlot)
    XCTAssertFalse(FeedAssembler.isRadarStory(snapshot))
    XCTAssertEqual(
      FeedAssembler.items(from: snapshot),
      [.now, .alerts, .radar]
    )
  }

  func testExtremeHeatWarningOnDryAfternoonIsNotRadarStory() {
    let snapshot = FeedSnapshotBuilder.make(
      weather: dryOliveBranchWeather(),
      alerts: [makeAlert(event: "Extreme Heat Warning", severity: "Extreme")]
    )
    XCTAssertTrue(snapshot.showAlertsSlot)
    XCTAssertFalse(snapshot.hasRadarRelevantAlert)
    XCTAssertFalse(FeedAssembler.isRadarStory(snapshot))
  }

  func testAirQualityAlertOnDryAfternoonIsNotRadarStory() {
    let snapshot = FeedSnapshotBuilder.make(
      weather: dryOliveBranchWeather(),
      alerts: [makeAlert(event: "Air Quality Alert", severity: "Moderate")]
    )
    XCTAssertTrue(snapshot.showAlertsSlot)
    XCTAssertFalse(snapshot.hasRadarRelevantAlert)
    XCTAssertFalse(FeedAssembler.isRadarStory(snapshot))
    XCTAssertTrue(snapshot.showHealth)
    XCTAssertTrue(FeedAssembler.items(from: snapshot).contains(.health))
  }

  func testTornadoWarningOnDryPointIsRadarStory() {
    let snapshot = FeedSnapshotBuilder.make(
      weather: dryOliveBranchWeather(),
      alerts: [makeAlert(event: "Tornado Warning", severity: "Extreme")]
    )
    XCTAssertFalse(snapshot.isNowWet)
    XCTAssertTrue(snapshot.hasRadarRelevantAlert)
    XCTAssertTrue(snapshot.showAlertsSlot)
    XCTAssertTrue(FeedAssembler.isRadarStory(snapshot))
  }

  func testSevereThunderstormWatchOnDryPointIsRadarStory() {
    let snapshot = FeedSnapshotBuilder.make(
      weather: dryOliveBranchWeather(),
      alerts: [makeAlert(event: "Severe Thunderstorm Watch", severity: "Severe")]
    )
    XCTAssertTrue(snapshot.hasRadarRelevantAlert)
    XCTAssertTrue(FeedAssembler.isRadarStory(snapshot))
  }

  private func dryOliveBranchWeather() -> DayCastWeather {
    DayCastWeather(
      location: SavedLocation(name: "Olive Branch", latitude: 34.96, longitude: -89.83),
      currentTemp: 99,
      feelsLike: 104,
      conditionCode: 0,
      conditionText: "Clear",
      humidity: 40,
      windSpeed: 5,
      uvIndex: 9,
      precipitationChance: 4,
      high: 101,
      low: 78,
      symbolName: "sun.max.fill",
      fetchedAt: Date(),
      timezoneIdentifier: "America/Chicago",
      airQualityIndex: nil,
      pm25: nil,
      pollenLevel: nil,
      hourly: [],
      daily: [],
      minutely15: []
    )
  }

  private func makeAlert(event: String, severity: String? = nil) -> NWSAlert {
    NWSAlert(
      id: event,
      event: event,
      severity: severity,
      headline: nil,
      description: nil,
      instruction: nil,
      expires: Date().addingTimeInterval(3600),
      areaDesc: "DeSoto, MS",
      latitude: 34.96,
      longitude: -89.83
    )
  }
}

final class TodaySummaryLineTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_767_290_400)  // 2026-01-01 18:00 UTC = noon CT
  private let ct = TimeZone(identifier: "America/Chicago")!

  private func hours(_ chances: [Int], snow: Double? = nil) -> [HourlyForecast] {
    chances.enumerated().map { index, chance in
      HourlyForecast(
        time: now.addingTimeInterval(Double(index) * 3_600), temp: 60, precipChance: chance,
        weatherCode: 2, symbolName: "cloud", rain: nil, showers: nil, snowfall: snow, isDay: true)
    }
  }

  private func refs(
    _ tier: RefsAgreementTier, window: Bool = true, divergent: Bool = false
  ) -> RefsAgreementPayload {
    RefsAgreementPayload(
      agreementTier: tier,
      timingWindow: window
        ? RefsTimingWindow(
          startLocal: now.addingTimeInterval(3 * 3_600),
          endLocal: now.addingTimeInterval(5 * 3_600), widthHours: 2, softPeakLocal: nil)
        : nil,
      sources: RefsAgreementSources(refsCycle: "12z", domain: "conus", hrrrCycle: nil, labels: ["REFS"]),
      divergence: divergent ? RefsDivergence(present: true, hrrrPeakLocal: nil, sentence: "x") : nil,
      asOf: now, parallel: false)
  }

  private func line(warning: String? = nil, refs: RefsAgreementPayload? = nil, hourly: [HourlyForecast] = [])
    -> String?
  {
    TodaySummaryLine.sentence(warningEvent: warning, refs: refs, hourly: hourly, now: now, timeZone: ct)
  }

  func testWarningWinsOverEverything() {
    XCTAssertEqual(
      line(warning: "Tornado Warning", refs: refs(.locked), hourly: hours([90])),
      "Tornado Warning in effect · follow NWS")
  }

  func testRefsWindowWithAgreement() {
    XCTAssertEqual(line(refs: refs(.locked)), "Rain likely 3 to 5pm · models agree")
    XCTAssertEqual(line(refs: refs(.likelyWindow)), "Rain likely 3 to 5pm · models mostly agree")
    XCTAssertEqual(line(refs: refs(.locked, divergent: true)), "Rain likely 3 to 5pm · timing not locked")
  }

  func testHonestyStripDisagreementOverridesAgreeWording() {
    XCTAssertEqual(
      TodaySummaryLine.sentence(
        warningEvent: nil, refs: refs(.likelyWindow), ensembleDisagrees: true, hourly: [], now: now,
        timeZone: ct),
      "Rain likely 3 to 5pm · timing not locked")
  }

  // MARK: - Agreement with the Next 2 Hours line below it

  private func nowcast(_ kind: MinutecastSummary.Kind) -> MinutecastSummary {
    MinutecastSummary(kind: kind, message: "", icon: "", strip: [])
  }

  private func nearLine(
    _ kind: MinutecastSummary.Kind, refs: RefsAgreementPayload? = nil,
    ensembleDisagrees: Bool = false, winter: WinterPrecipOutlook? = nil,
    hourly: [HourlyForecast] = []
  ) -> String? {
    TodaySummaryLine.sentence(
      warningEvent: nil, refs: refs, ensembleDisagrees: ensembleDisagrees, winter: winter,
      nowcast: nowcast(kind), hourly: hourly, now: now, timeZone: ct)
  }

  func testRainSoonIsSaidBeforeLaterSnow() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = ct
    let snow = HourlyForecast(
      time: now.addingTimeInterval(18 * 3_600), temp: 32, precipChance: 88, weatherCode: 73,
      symbolName: "snow", rain: nil, showers: nil, snowfall: 0.2, isDay: true)
    let winter = WinterPrecipOutlook.make(
      hourly: [snow], unit: .fahrenheit, alerts: [], now: now, calendar: calendar)
    XCTAssertEqual(
      nearLine(.startsSoon, ensembleDisagrees: true, winter: winter),
      "Rain soon, then snow likely around 6am tomorrow · timing not locked")
    XCTAssertEqual(
      nearLine(.clear, winter: winter), "Snow likely around 6am tomorrow")
  }

  func testRainNowIsSaidBeforeLaterRain() {
    let later = hours([10, 10, 10, 10, 80])
    XCTAssertEqual(nearLine(.stoppingSoon, hourly: later), "Rain now, more likely around 4pm")
    XCTAssertEqual(
      nearLine(.startsSoon, refs: refs(.locked)), "Rain soon, more likely 3 to 5pm · models agree")
  }

  func testHourInsideTheNextTwoHoursLeavesTheClockToTheNowcast() {
    XCTAssertEqual(nearLine(.startsSoon, hourly: hours([60, 80])), "Rain likely soon")
    XCTAssertEqual(nearLine(.startsSoon, hourly: hours([10, 60])), "Rain likely soon")
    XCTAssertEqual(nearLine(.ongoing, hourly: hours([10, 60])), "Rain likely now")
    XCTAssertEqual(nearLine(.ongoing, hourly: hours([60, 80])), "Rain likely now")
  }

  func testDryHoursDoNotHideRainInTheNowcast() {
    let dry = hours(Array(repeating: 5, count: 12))
    XCTAssertEqual(nearLine(.startsSoon, hourly: dry), "Rain soon, then low rain chance")
    XCTAssertEqual(
      nearLine(.ongoing, refs: refs(.dryConsensus, window: false)),
      "Rain now, then low rain chance")
    XCTAssertEqual(nearLine(.clear, hourly: dry), "Dry next 12 hours")
  }

  func testNowcastWordingCountsAsATime() {
    for sentence in ["Rain soon, then snow likely around 6am tomorrow", "Rain now, more likely 3 to 5pm"] {
      XCTAssertTrue(TodaySummaryLine.statesTiming(sentence), sentence)
    }
    XCTAssertFalse(TodaySummaryLine.statesTiming("Low rain chance next 12 hours"))
  }

  func testHourlyTimeSaysNotLockedWhenEnsembleDisagrees() {
    XCTAssertEqual(
      TodaySummaryLine.sentence(
        warningEvent: nil, refs: nil, ensembleDisagrees: true, hourly: hours([10, 60]), now: now,
        timeZone: ct),
      "Rain likely around 1pm · timing not locked")
  }

  func testOnlyTimedLinesClaimTheRainTime() {
    XCTAssertTrue(TodaySummaryLine.statesTiming("Rain likely 3 to 5pm · models agree"))
    XCTAssertTrue(TodaySummaryLine.statesTiming("Snow likely now"))
    XCTAssertFalse(TodaySummaryLine.statesTiming("Dry next 12 hours"))
    XCTAssertFalse(TodaySummaryLine.statesTiming("Tornado Warning in effect · follow NWS"))
    XCTAssertFalse(TodaySummaryLine.statesTiming(nil))
  }

  func testStripDropsEnsembleRangeButKeepsOffice() {
    let content = HonestyStripCopy.Content(
      wfoLabel: "NWS Memphis", headline: nil, snippet: "AFD snippet",
      ensembleSentence: "models disagree — rain may start 3–8pm")
    let trimmed = content.withoutEnsembleTiming()
    XCTAssertEqual(trimmed.primaryLine, "NWS Memphis")
    XCTAssertFalse(trimmed.showsEnsembleLine)
    XCTAssertEqual(trimmed.secondLine, "AFD snippet")
  }

  func testRefsDryConsensus() {
    XCTAssertEqual(line(refs: refs(.dryConsensus, window: false)), "Staying dry · models agree")
  }

  func testHourlyFallbacks() {
    XCTAssertEqual(line(hourly: hours([10, 20, 60, 70])), "Rain likely around 2pm")
    XCTAssertEqual(line(hourly: hours([80])), "Rain likely now")
    XCTAssertEqual(line(hourly: hours([0, 60], snow: 1)), "Snow likely around 1pm")
    XCTAssertEqual(line(hourly: hours([5, 10, 15])), "Dry next 3 hours")
    XCTAssertEqual(line(hourly: hours([5, 30, 15])), "Low rain chance next 3 hours")
    XCTAssertNil(line())
  }
}

final class AirQualityTodayCardTests: XCTestCase {
  func testEPACategoryBoundaries() {
    let cases: [(Int, AirQualityCategory)] = [
      (0, .good), (50, .good), (51, .moderate), (100, .moderate), (101, .unhealthySensitive),
      (150, .unhealthySensitive), (151, .unhealthy), (200, .unhealthy), (201, .veryUnhealthy),
      (300, .veryUnhealthy), (301, .hazardous), (500, .hazardous),
    ]
    for (aqi, expected) in cases {
      XCTAssertEqual(AirQualityCategory(usAQI: aqi), expected, "AQI \(aqi)")
    }
    XCTAssertEqual(AirQualityCategory(usAQI: 34).shortAdvice, "Good day to be outside.")
  }

  func testMainPollutantIsLargestSubIndex() {
    XCTAssertEqual(AirQualityPollutant.main(pm25: 34, pm10: 12, ozone: 30), "PM2.5")
    XCTAssertEqual(AirQualityPollutant.main(pm25: 20, pm10: nil, ozone: 61), "Ozone")
    XCTAssertNil(AirQualityPollutant.main(pm25: nil, pm10: nil, ozone: nil))
  }

  /// Shape of a real Open-Meteo reply for Olive Branch, MS (US pollen is null).
  func testParsesUSReplyWithNullPollen() throws {
    let json = """
      {"timezone":"America/Chicago","hourly":{"time":["2026-11-03T11:00"],
      "pm10":[6.1],"pm2_5":[4.4],"us_aqi":[34],"us_aqi_pm2_5":[34],"us_aqi_pm10":[6],
      "us_aqi_ozone":[30],"uv_index":[3.1],"alder_pollen":[null],"birch_pollen":[null],
      "grass_pollen":[null],"ragweed_pollen":[null]}}
      """
    let reply = try JSONDecoder().decode(AirQualityResponse.self, from: Data(json.utf8))
    let hourly = try XCTUnwrap(reply.hourly)
    XCTAssertEqual(hourly.us_aqi?.first ?? nil, 34)
    XCTAssertEqual(
      AirQualityPollutant.main(
        pm25: hourly.us_aqi_pm2_5?.first ?? nil, pm10: hourly.us_aqi_pm10?.first ?? nil,
        ozone: hourly.us_aqi_ozone?.first ?? nil),
      "PM2.5")
    let pollen = PollenConditions.from(
      grass: hourly.grass_pollen?.first ?? nil, birch: hourly.birch_pollen?.first ?? nil,
      alder: hourly.alder_pollen?.first ?? nil, ragweed: hourly.ragweed_pollen?.first ?? nil)
    XCTAssertNil(AirQualityCardCopy.pollenLine(pollen))
    XCTAssertEqual(
      AirQualityCardCopy.pollenLine(PollenConditions(grass: 60, birch: nil, alder: nil, ragweed: nil))?
        .hasPrefix("Pollen: "), true)
  }

  func testOlderReplyWithoutSubIndicesStillDecodes() throws {
    let json = #"{"hourly":{"time":["2026-11-03T11:00"],"us_aqi":[72]}}"#
    let reply = try JSONDecoder().decode(AirQualityResponse.self, from: Data(json.utf8))
    XCTAssertNil(reply.hourly?.us_aqi_ozone)
  }

  func testCardHiddenWithoutAQIAndShownWithIt() {
    var snapshot = FeedSnapshot(
      hasWeather: true, alertCount: 0, hasHourly: true, hasDaily: true,
      hasPrecipContent: false, showFireCard: false)
    XCTAssertFalse(FeedAssembler.items(from: snapshot).contains(.airQuality))
    snapshot.hasAirQuality = true
    XCTAssertTrue(FeedAssembler.items(from: snapshot).contains(.airQuality))
  }
}
