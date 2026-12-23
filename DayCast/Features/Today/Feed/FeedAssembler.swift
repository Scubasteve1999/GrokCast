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
    showsRefsAgreement: Bool = false,
    showsWinterPrecip: Bool = false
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
    // After REFS so it lands between the curve and the chip.
    if showsWinterPrecip, let idx = rows.firstIndex(of: .item(.hourly)) {
      rows.insert(.winterPrecip, at: idx + 1)
    }
    return rows
  }

  /// Directly under the hourly curve, above the Outlook plate. Absent when hourly is hidden.
  static func insertRefsAgreement(into rows: inout [TodayFeedRow]) {
    guard let idx = rows.firstIndex(of: .item(.hourly)) else { return }
    rows.insert(.refsAgreement, at: idx + 1)
  }

  /// The strip right above the chip states a precip hour, so a chip that says "dry" or a
  /// different window is hidden. The summary line says "timing not locked" instead.
  static func showsRefsChip(_ refs: RefsAgreementPayload?, winter: WinterPrecipOutlook?) -> Bool {
    guard let refs else { return false }
    guard let first = winter?.firstWetHour else { return true }
    return refs.agrees(withPrecipAt: first.time)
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
/// Priority: active NWS warning > winter precip strip > REFS timing window > REFS dry consensus > hourly
/// precip chance. Never a minute clock; windows stay windows.
enum TodaySummaryLine {
  static let likelyChance = 50
  static let dryMaxChance = 20
  static let lookaheadHours = 12
  /// What the Next 2 Hours line covers. Inside it, that line owns the clock.
  static let nowcastReach: TimeInterval = 2 * 3_600

  /// The forecast precip the line names, before the nowcast has its say.
  struct Precip: Equatable {
    let noun: String
    let odds: String
    let when: String
    let start: Date

    /// Rain in the nowcast comes first, so this line and Next 2 Hours tell one story.
    func line(nowcast: MinutecastSummary?, now: Date) -> String {
      let plain = "\(noun) \(odds) \(when)"
      guard let rain = TodaySummaryLine.rainTiming(nowcast) else { return plain }
      if start <= now.addingTimeInterval(TodaySummaryLine.nowcastReach) {
        return "\(noun) likely \(rain)"
      }
      let later = noun == "Rain" ? "more" : "then \(noun.lowercased())"
      return "Rain \(rain), \(later) \(odds) \(when)"
    }
  }

  /// "now" or "soon" when the Next 2 Hours line has rain, else nil.
  private static func rainTiming(_ nowcast: MinutecastSummary?) -> String? {
    switch nowcast?.kind {
    case .ongoing, .stoppingSoon: return "now"
    case .startsSoon: return "soon"
    case .clear, nil: return nil
    }
  }

  static func sentence(
    warningEvent: String?,
    refs: RefsAgreementPayload?,
    ensembleDisagrees: Bool = false,
    winter: WinterPrecipOutlook? = nil,
    nowcast: MinutecastSummary? = nil,
    hourly: [HourlyForecast],
    now: Date = Date(),
    timeZone: TimeZone
  ) -> String? {
    if let warningEvent, !warningEvent.isEmpty {
      return "\(warningEvent) in effect · follow NWS"
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    if let winter, let first = winter.firstWetHour,
      let line = winter.summary(now: now, calendar: calendar)?.line(nowcast: nowcast, now: now)
    {
      // Same hour as the strip. REFS only adds whether the models back it up.
      if ensembleDisagrees { return "\(line) · timing not locked" }
      guard let refs, refs.isCurrent(at: now) else { return line }
      let phrase =
        refs.agrees(withPrecipAt: first.time) ? agreementPhrase(refs) : "timing not locked"
      return "\(line) · \(phrase)"
    }
    if let refs {
      if let window = refs.timingWindow, window.endLocal > now {
        let range = RefsAgreementCopy.windowPhrase(window, timeZone: timeZone)
        // Never say "agree" while the honesty strip below says the models disagree.
        let phrase = ensembleDisagrees ? "timing not locked" : agreementPhrase(refs)
        let precip = Precip(noun: "Rain", odds: "likely", when: range, start: window.startLocal)
        // An open window already covers the nowcast, so its range stays.
        let line = precip.line(nowcast: window.startLocal <= now ? nil : nowcast, now: now)
        return "\(line) · \(phrase)"
      }
      if refs.agreementTier == .dryConsensus, !ensembleDisagrees {
        if let rain = rainTiming(nowcast) { return "Rain \(rain), then low rain chance" }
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
      let when =
        wet.time <= now ? "now" : "around \(RefsAgreement.hourLabel(wet.time, timeZone: timeZone))"
      let precip = Precip(noun: noun, odds: "likely", when: when, start: wet.time)
      return precip.line(nowcast: nowcast, now: now) + suffix
    }
    if let rain = rainTiming(nowcast) { return "Rain \(rain), then low rain chance" }
    if upcoming.allSatisfy({ $0.precipChance < dryMaxChance }) {
      return "Dry next \(upcoming.count) hours"
    }
    return "Low rain chance next \(upcoming.count) hours"
  }

  /// True when the line states a precip time. Today then hides the honesty
  /// strip's ensemble range so the screen carries exactly one rain time.
  static func statesTiming(_ sentence: String?) -> Bool {
    guard let sentence else { return false }
    if sentence.hasPrefix("Rain now,") || sentence.hasPrefix("Rain soon,") { return true }
    return WinterPrecipOutlook.Precip.allCases.contains {
      sentence.hasPrefix("\($0.capitalizedNoun) likely")
        || sentence.hasPrefix("\($0.capitalizedNoun) possible")
    }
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

extension RefsAgreementPayload {
  /// A window that already ended says nothing about the hours ahead.
  func isCurrent(at now: Date) -> Bool {
    timingWindow.map { $0.endLocal > now } ?? true
  }

  /// The window holds this hour and no second model hour is named beside it.
  func agrees(withPrecipAt time: Date) -> Bool {
    guard let window = timingWindow, divergence?.present != true else { return false }
    return time >= window.startLocal && time < window.endLocal
  }
}
