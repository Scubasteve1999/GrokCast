import Foundation

enum FeedAssembler {
  /// Story-day teaser paint (not feed order): Next 2 Hours, radar-relevant
  /// warning/watch, or Now is wet. Heat / air-quality advisories still earn
  /// the Alerts card via `showAlertsSlot` but do not hoist Site Doppler.
  static func isRadarStory(_ snapshot: FeedSnapshot) -> Bool {
    snapshot.hasPrecipContent || snapshot.hasRadarRelevantAlert || snapshot.isNowWet
  }

  /// Returns visible feed items in product order. Cards with no meaningful data
  /// are omitted.
  static func items(from snapshot: FeedSnapshot) -> [FeedItem] {
    FeedItem.defaultOrder.filter { shouldShow($0, in: snapshot) }
  }

  /// Error/retry chrome plus cards. Banner sits above Now so a storm user sees it without scrolling.
  /// Standalone honesty strip is calm-only (WFO). Watch/warning copy lives on the Alerts chip.
  /// Forecast-era notice is a separate seasonal caption — not the WFO second line.
  static func rows(
    items: [FeedItem],
    weatherError: String?,
    showsStandaloneHonestyStrip: Bool = false,
    showsForecastEraNotice: Bool = false,
    showsRefsAgreement: Bool = false
  ) -> [TodayFeedRow] {
    var rows: [TodayFeedRow] = []
    if let weatherError, !weatherError.isEmpty {
      rows.append(.errorBanner)
    }
    for item in items {
      rows.append(.item(item))
      if item == .now, showsStandaloneHonestyStrip {
        rows.append(.honestyStrip)
      }
    }
    if showsForecastEraNotice {
      insertForecastEraNotice(into: &rows)
    }
    if showsRefsAgreement {
      insertRefsAgreement(into: &rows)
    }
    return rows
  }

  /// Directly under the hourly curve, above the Outlook plate. Absent when hourly is hidden.
  static func insertRefsAgreement(into rows: inout [TodayFeedRow]) {
    guard let idx = rows.firstIndex(of: .item(.hourly)) else { return }
    rows.insert(.refsAgreement, at: idx + 1)
  }

  /// Calm: directly under the WFO strip (hero, 20pt). Story day: after Your News
  /// so the iPhone 16 first viewport still peeks a news card.
  static func insertForecastEraNotice(into rows: inout [TodayFeedRow]) {
    if let idx = rows.firstIndex(of: .honestyStrip) {
      rows.insert(.forecastEraNotice, at: idx + 1)
      return
    }
    if let idx = rows.firstIndex(of: .item(.yourNews)) {
      rows.insert(.forecastEraNotice, at: idx + 1)
      return
    }
    if let idx = rows.firstIndex(of: .item(.alerts)) {
      rows.insert(.forecastEraNotice, at: idx + 1)
      return
    }
    if let idx = rows.firstIndex(of: .item(.now)) {
      rows.insert(.forecastEraNotice, at: idx + 1)
      return
    }
    rows.append(.forecastEraNotice)
  }

  static func shouldShow(_ item: FeedItem, in snapshot: FeedSnapshot) -> Bool {
    switch item {
    case .now:
      return snapshot.hasWeather
    case .alerts:
      return snapshot.showAlertsSlot
    case .hourly:
      return snapshot.hasWeather && snapshot.hasHourly
    case .health:
      return snapshot.hasWeather && snapshot.showHealth
    case .airQuality:
      return snapshot.hasWeather && snapshot.hasAirQuality
    case .yourNews:
      return snapshot.hasLocalBriefing || snapshot.isLocalBriefingPending
    case .radar:
      return snapshot.hasWeather
    case .daily:
      return snapshot.hasWeather && snapshot.hasDaily
    case .nearby:
      return snapshot.showFireCard
    }
  }
}

/// One calm sentence at the top of Today, built only from data DayCast already has.
/// Priority: active NWS warning > REFS timing window > REFS dry consensus > hourly
/// precip chance. Never a minute clock; windows stay windows.
enum TodaySummaryLine {
  static let likelyChance = 50
  static let dryMaxChance = 20
  static let lookaheadHours = 12

  static func sentence(
    warningEvent: String?,
    refs: RefsAgreementPayload?,
    ensembleDisagrees: Bool = false,
    hourly: [HourlyForecast],
    now: Date = Date(),
    timeZone: TimeZone
  ) -> String? {
    if let warningEvent, !warningEvent.isEmpty {
      return "\(warningEvent) in effect · follow NWS"
    }
    if let refs {
      if let window = refs.timingWindow, window.endLocal > now {
        let range = RefsAgreementCopy.windowPhrase(window, timeZone: timeZone)
        // Never say "agree" while the honesty strip below says the models disagree.
        let phrase = ensembleDisagrees ? "timing not locked" : agreementPhrase(refs)
        return "Rain likely \(range) · \(phrase)"
      }
      if refs.agreementTier == .dryConsensus, !ensembleDisagrees {
        return "Staying dry · models agree"
      }
    }
    let upcoming = hourly
      .filter { $0.time >= RefsAgreement.floorHour(now) }
      .prefix(lookaheadHours)
    guard !upcoming.isEmpty else { return nil }
    if let wet = upcoming.first(where: { $0.precipChance >= likelyChance }) {
      let noun = (wet.snowfall ?? 0) > 0 ? "Snow" : "Rain"
      let suffix = ensembleDisagrees ? " · timing not locked" : ""
      if wet.time <= now { return "\(noun) likely now\(suffix)" }
      return "\(noun) likely around \(RefsAgreement.hourLabel(wet.time, timeZone: timeZone))\(suffix)"
    }
    if upcoming.allSatisfy({ $0.precipChance < dryMaxChance }) {
      return "Dry next \(upcoming.count) hours"
    }
    return "Low rain chance next \(upcoming.count) hours"
  }

  /// True when the line states a rain/snow time. Today then hides the honesty
  /// strip's ensemble range so the screen carries exactly one rain time.
  static func statesTiming(_ sentence: String?) -> Bool {
    guard let sentence else { return false }
    return sentence.hasPrefix("Rain likely") || sentence.hasPrefix("Snow likely")
  }

  static func agreementPhrase(_ refs: RefsAgreementPayload) -> String {
    if refs.divergence?.present == true { return "timing not locked" }
    switch refs.agreementTier {
    case .locked: return "models agree"
    case .likelyWindow: return "models mostly agree"
    case .wideWindow: return "timing is loose"
    case .split: return "timing not locked"
    case .dryConsensus: return "models agree"
    }
  }
}
