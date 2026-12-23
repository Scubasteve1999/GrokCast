import Foundation

/// Ordered home-feed slots. Visibility is decided by `FeedAssembler` from a `FeedSnapshot`.
enum FeedItem: String, CaseIterable, Identifiable, Sendable {
  case now
  case alerts
  case hourly
  case health
  case airQuality
  case yourNews
  case radar
  case daily
  case nearby

  var id: String { rawValue }

  /// Type-on-photo Now, then alert chip (when live), tonight + curve, Site
  /// Doppler, Your News, elevated Conditions, week, fire Nearby. Take /
  /// Imagine live under More (Sky Check), not this feed.
  static let defaultOrder: [FeedItem] = [
    .now,
    .alerts,
    .hourly,
    .radar,
    .yourNews,
    .airQuality,
    .health,
    .daily,
    .nearby,
  ]

  var analyticsName: String { rawValue }
}

/// Today scrolling rows. Error banner, honesty strip, and the seasonal
/// forecast-era notice are chrome, not `FeedItem`s.
enum TodayFeedRow: Equatable, Identifiable {
  case errorBanner
  case honestyStrip
  case forecastEraNotice
  /// REFS timing window. Not the WFO strip and not the forecast-era notice.
  case refsAgreement
  /// Rain / ice / snow changeover. Hidden unless winter precip is in play.
  case winterPrecip
  case item(FeedItem)

  var id: String {
    switch self {
    case .errorBanner: "errorBanner"
    case .honestyStrip: "honestyStrip"
    case .forecastEraNotice: "forecastEraNotice"
    case .refsAgreement: "refsAgreement"
    case .winterPrecip: "winterPrecip"
    case .item(let item): item.id
    }
  }
}
