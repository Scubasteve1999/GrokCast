import SwiftUI

/// Year-to-date recap for one saved city: records, totals, monthly highs, and a
/// shareable summary (Grok-written when AI is available, template otherwise).
struct YearInWeatherView: View {
  static let accessibilityRoot = "daycast.yearInWeather.root"

  @Environment(WeatherStore.self) private var store
  @State private var selectedLocationID: UUID?
  // Keyed by `cacheKey`: id plus coordinates, because the device-location entry
  // keeps its id when it moves.
  @State private var recaps: [String: YearInWeather] = [:]
  @State private var grokSummaries: [String: String] = [:]
  @State private var errors: [String: String] = [:]
  @State private var loadingKey: String?
  @State private var loadingID: UUID?
  @State private var writingKeys: Set<String> = []
  @State private var failedSummaries: [String: YearInWeatherGrokFailure] = [:]
  /// Rendered share pictures, keyed by cache key plus the summary they show.
  @State private var sharePayloads: [String: YearInWeatherSharePayload] = [:]
  @State private var shareSheetPayload: YearInWeatherSharePayload?

  private let year: Int

  /// Gregorian on purpose: the archive is addressed by Gregorian dates whatever
  /// calendar the device uses.
  /// Defaults to the recap season's year (the year that just ended in January).
  /// Outside the season the entries are hidden; if the screen is somehow shown
  /// anyway it falls back to the current year.
  init(
    year: Int = YearInWeather.recapYear()
      ?? Calendar(identifier: .gregorian).component(.year, from: Date())
  ) {
    self.year = year
  }

  private var locations: [SavedLocation] {
    var list = store.savedLocations
    if let current = store.currentLocation, !list.contains(current) {
      list.insert(current, at: 0)
    }
    return list
  }

  private var selectedLocation: SavedLocation? {
    locations.first { $0.id == selectedLocationID } ?? store.currentLocation ?? locations.first
  }

  static func cacheKey(_ location: SavedLocation) -> String {
    "\(location.id.uuidString)|\(location.latitude)|\(location.longitude)"
  }

  private var canUseGrok: Bool {
    EntitlementChecker.canUseGrokAI(
      subscription: SubscriptionManager.shared,
      hasDeveloperKey: store.grokConfig.hasValidDeveloperKey
    )
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: DesignTokens.Layout.sectionSpacing) {
        header
        if let location = selectedLocation, let recap = recaps[Self.cacheKey(location)] {
          recordsPlate(recap)
          totalsPlate(recap)
          monthlyPlate(recap)
          summaryPlate(recap, location: location)
          Text("Daily history from Open-Meteo (ERA5 reanalysis), \(recap.rangeLabel).")
            .font(DesignTokens.Typography.caption())
            .foregroundStyle(DesignTokens.Palette.textTertiary)
        } else if let location = selectedLocation, loadingKey == Self.cacheKey(location) {
          ProgressView()
            .tint(DesignTokens.Palette.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.top, DesignTokens.Spacing.space48)
        } else if let location = selectedLocation, let message = errors[Self.cacheKey(location)] {
          errorPlate(message)
        }
      }
      .padding(.horizontal, DesignTokens.Layout.horizontalPadding)
      .padding(.top, DesignTokens.Layout.topPadding)
      .padding(.bottom, DesignTokens.Spacing.space48)
    }
    .background(DesignTokens.Palette.bgPrimary.ignoresSafeArea())
    .navigationTitle("Year in weather")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if locations.count > 1 {
        ToolbarItem(placement: .topBarTrailing) { cityMenu }
      }
    }
    .task(id: selectedLocation.map(Self.cacheKey)) { await loadSelected() }
    .preferredColorScheme(.dark)
    .accessibilityIdentifier(Self.accessibilityRoot)
  }

  // MARK: - Sections

  private var header: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space4) {
      if let name = selectedLocation?.name {
        Text(name)
          .font(DesignTokens.Typography.caption())
          .foregroundStyle(DesignTokens.Palette.textSecondary)
      }
      FigmaScreenTitle(title: "Your \(String(year)) in weather")
    }
  }

  private var cityMenu: some View {
    Menu {
      ForEach(locations) { location in
        Button {
          Haptic.selection()
          selectedLocationID = location.id
        } label: {
          if location.id == selectedLocation?.id {
            Label(location.name, systemImage: "checkmark")
          } else {
            Text(location.name)
          }
        }
      }
    } label: {
      Image(systemName: "mappin.and.ellipse")
        .font(DesignTokens.Typography.symbol(16))
        .frame(
          minWidth: DesignTokens.Layout.minHitTarget, minHeight: DesignTokens.Layout.minHitTarget)
    }
    .accessibilityLabel("Choose city")
  }

  private func recordsPlate(_ recap: YearInWeather) -> some View {
    HStack(alignment: .top, spacing: DesignTokens.Spacing.space16) {
      recordColumn(
        label: "Hottest", record: recap.hottest, recap: recap,
        tint: DesignTokens.Palette.accentWarm)
      recordColumn(
        label: "Coldest", record: recap.coldest, recap: recap,
        tint: DesignTokens.Palette.accentCool)
    }
    .padding(DesignTokens.Layout.cardPadding)
    .dayCastCard(elevated: true)
  }

  private func recordColumn(
    label: String, record: YearInWeather.DayRecord, recap: YearInWeather, tint: Color
  ) -> some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space4) {
      Text(label)
        .font(DesignTokens.Typography.caption())
        .foregroundStyle(DesignTokens.Palette.textTertiary)
      Text(recap.unit.formatShort(record.value))
        .scaledSystemFont(44, weight: .semibold, relativeTo: .largeTitle, maxScale: 1.3)
        .foregroundStyle(tint)
        .monospacedDigit()
      Text(recap.dayLabel(record.date))
        .font(DesignTokens.Typography.callout())
        .foregroundStyle(DesignTokens.Palette.textSecondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  private func totalsPlate(_ recap: YearInWeather) -> some View {
    let unit = recap.unit
    return VStack(spacing: DesignTokens.Spacing.space16) {
      HStack(alignment: .top, spacing: DesignTokens.Spacing.space16) {
        stat(
          label: "Precipitation", value: recap.formatPrecipitation(recap.totalPrecipitation),
          support: "\(recap.wetDays) days with \(recap.wetDayThresholdLabel)+")
        stat(
          label: "Snow", value: recap.formatSnowfall(recap.totalSnowfall),
          support: "Total")
      }
      HStack(alignment: .top, spacing: DesignTokens.Spacing.space16) {
        stat(
          label: "Hot days", value: "\(recap.hotDays)",
          support: "\(unit.formatShort(YearInWeather.hotThreshold(for: unit))) or above")
        stat(
          label: "Freezing nights", value: "\(recap.freezingNights)",
          support: "\(unit.formatShort(YearInWeather.freezeThreshold(for: unit))) or below")
      }
      HStack(alignment: .top, spacing: DesignTokens.Spacing.space16) {
        if let wettest = recap.wettest {
          stat(
            label: "Wettest day", value: recap.formatPrecipitation(wettest.value),
            support: recap.dayLabel(wettest.date))
        }
        if let windiest = recap.windiest {
          stat(
            label: "Strongest gust", value: unit.formatWind(windiest.value),
            support: recap.dayLabel(windiest.date))
        }
      }
    }
    .padding(DesignTokens.Layout.cardPadding)
    .dayCastCard()
  }

  private func stat(label: String, value: String, support: String) -> some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space4) {
      Text(label)
        .font(DesignTokens.Typography.caption())
        .foregroundStyle(DesignTokens.Palette.textTertiary)
      Text(value)
        .font(DesignTokens.Typography.metric())
        .foregroundStyle(DesignTokens.Palette.textPrimary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .monospacedDigit()
      Text(support)
        .font(DesignTokens.Typography.caption())
        .foregroundStyle(DesignTokens.Palette.textTertiary)
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  private func monthlyPlate(_ recap: YearInWeather) -> some View {
    let highs = recap.monthlyHighs
    let minHigh = highs.map(\.averageHigh).min() ?? 0
    let maxHigh = highs.map(\.averageHigh).max() ?? 1
    let span = max(maxHigh - minHigh, 1)
    let barMaxHeight: CGFloat = 96
    let barMinHeight: CGFloat = 12

    return VStack(alignment: .leading, spacing: DesignTokens.Spacing.space12) {
      Text("Average high by month")
        .font(DesignTokens.Typography.subsection())
        .foregroundStyle(DesignTokens.Palette.textPrimary)
      HStack(alignment: .bottom, spacing: DesignTokens.Spacing.space4) {
        ForEach(highs) { month in
          let fraction = (month.averageHigh - minHigh) / span
          let isPeak = month.month == recap.hottestMonth?.month
          VStack(spacing: DesignTokens.Spacing.space4) {
            Text(recap.unit.formatShort(month.averageHigh))
              .font(DesignTokens.Typography.micro())
              .foregroundStyle(
                isPeak ? DesignTokens.Palette.textPrimary : DesignTokens.Palette.textTertiary
              )
              .monospacedDigit()
              .lineLimit(1)
              .minimumScaleFactor(0.6)
            RoundedRectangle(cornerRadius: DesignTokens.Spacing.space4, style: .continuous)
              .fill(isPeak ? DesignTokens.Palette.accentWarm : DesignTokens.Palette.cardStroke)
              .frame(height: barMinHeight + (barMaxHeight - barMinHeight) * fraction)
            Text(YearInWeather.monthInitial(month.month))
              .font(DesignTokens.Typography.micro())
              .foregroundStyle(DesignTokens.Palette.textTertiary)
          }
          .frame(maxWidth: .infinity)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(
            "\(YearInWeather.monthName(month.month)), average high \(recap.unit.format(month.averageHigh))"
          )
        }
      }
    }
    .padding(DesignTokens.Layout.cardPadding)
    .dayCastCard()
  }

  private func summaryPlate(_ recap: YearInWeather, location: SavedLocation) -> some View {
    let key = Self.cacheKey(location)
    let summary = grokSummaries[key] ?? recap.localSummary
    let isWriting = writingKeys.contains(key)
    return VStack(alignment: .leading, spacing: DesignTokens.Spacing.space12) {
      Text("Your year in a few lines")
        .font(DesignTokens.Typography.subsection())
        .foregroundStyle(DesignTokens.Palette.textPrimary)
      Text(summary)
        .font(DesignTokens.Typography.body())
        .foregroundStyle(DesignTokens.Palette.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
      if let failure = failedSummaries[key] {
        Text(failure.message)
          .font(DesignTokens.Typography.caption())
          .foregroundStyle(DesignTokens.Palette.textTertiary)
      }
      HStack(spacing: DesignTokens.Spacing.space12) {
        if canUseGrok && grokSummaries[key] == nil {
          Button {
            Task { await writeSummary(recap, location: location) }
          } label: {
            HStack(spacing: DesignTokens.Spacing.space8) {
              if isWriting {
                ProgressView().tint(DesignTokens.Palette.accent)
              } else {
                Image(systemName: "sparkles")
              }
              Text("Write it with Grok")
            }
            .font(DesignTokens.Typography.subsection())
            .frame(minHeight: DesignTokens.Layout.minHitTarget)
          }
          .buttonStyle(.plain)
          .foregroundStyle(DesignTokens.Palette.accent)
          .disabled(isWriting)
        }
        Spacer()
        shareButton(recap, summary: summary, key: key)
      }
    }
    .padding(DesignTokens.Layout.cardPadding)
    .dayCastCard()
    .task(id: shareKey(key, summary: summary)) {
      renderShareCardIfNeeded(recap, summary: summary, key: key)
    }
  }

  private func shareKey(_ key: String, summary: String) -> String {
    "\(key)|\(summary)"
  }

  @ViewBuilder
  private func shareButton(_ recap: YearInWeather, summary: String, key: String) -> some View {
    let label = Label("Share", systemImage: "square.and.arrow.up")
      .font(DesignTokens.Typography.subsection())
      .frame(minHeight: DesignTokens.Layout.minHitTarget)
    if let payload = sharePayloads[shareKey(key, summary: summary)], payload.image != nil {
      Button {
        shareSheetPayload = payload
      } label: {
        label
      }
      .buttonStyle(.plain)
      .foregroundStyle(DesignTokens.Palette.accent)
      .accessibilityIdentifier("daycast.yearInWeather.share")
      .sheet(
        isPresented: Binding(
          get: { shareSheetPayload != nil },
          set: { if !$0 { shareSheetPayload = nil } }
        )
      ) {
        if let shareSheetPayload {
          YearInWeatherActivitySheet(payload: shareSheetPayload)
            .presentationDetents([.medium, .large])
        }
      }
    } else {
      // Picture not ready or rendering failed: share the plain text, as before.
      ShareLink(item: recap.shareText(summary: summary)) {
        label
      }
      .foregroundStyle(DesignTokens.Palette.accent)
      .accessibilityIdentifier("daycast.yearInWeather.share")
    }
  }

  private func renderShareCardIfNeeded(_ recap: YearInWeather, summary: String, key: String) {
    let id = shareKey(key, summary: summary)
    guard sharePayloads[id] == nil else { return }
    sharePayloads[id] = YearInWeatherShareRenderer.payload(recap: recap, summary: summary)
  }

  private func errorPlate(_ message: String) -> some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space12) {
      Text(message)
        .font(DesignTokens.Typography.callout())
        .foregroundStyle(DesignTokens.Palette.textSecondary)
      Button("Try again") {
        Task { await loadSelected() }
      }
      .font(DesignTokens.Typography.subsection())
      .foregroundStyle(DesignTokens.Palette.accent)
      .frame(minHeight: DesignTokens.Layout.minHitTarget)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(DesignTokens.Layout.cardPadding)
    .dayCastCard()
  }

  // MARK: - Loading

  private func loadSelected() async {
    guard let location = selectedLocation else { return }
    let key = Self.cacheKey(location)
    guard recaps[key] == nil else { return }
    let requestID = UUID()
    loadingKey = key
    loadingID = requestID
    errors[key] = nil
    // A cancelled load for the previous city (or an earlier load of the same city)
    // must not clear the current spinner.
    defer {
      if loadingID == requestID {
        loadingKey = nil
        loadingID = nil
      }
    }
    do {
      recaps[key] = try await YearInWeatherService.fetch(
        for: location, year: year, unit: store.temperatureUnit)
      #if DEBUG
      // Simulator screenshot hook for the daily-limit line.
      if ProcessInfo.processInfo.arguments.contains("-PreviewGrokLimit") {
        failedSummaries[key] = .dailyLimit
      }
      #endif
    } catch {
      // Switching cities cancels the old fetch; that is not an error to show.
      if Task.isCancelled || OpenMeteoService.isNonUserFacing(error) { return }
      guard loadingID == requestID else { return }
      let friendly = OpenMeteoService.userFriendlyMessage(for: error)
      errors[key] =
        (error as? YearInWeatherService.FetchError)?.errorDescription
        ?? (friendly.isEmpty ? "Couldn't load this year's weather. Try again in a moment." : friendly)
    }
  }

  private func writeSummary(_ recap: YearInWeather, location: SavedLocation) async {
    let key = Self.cacheKey(location)
    writingKeys.insert(key)
    failedSummaries[key] = nil
    defer { writingKeys.remove(key) }
    do {
      let text = try await GrokAPIService.complete(
        messages: [
          GrokAPIMessage(
            role: "system",
            content: GrokPrompts.yearInWeatherSystemPrompt(facts: recap.promptFacts)),
          GrokAPIMessage(role: "user", content: GrokPrompts.yearInWeatherUserMessage),
        ],
        feature: .chat,
        maxTokens: 220
      )
      if let accepted = GrokContentFilter.acceptedText(text) {
        Haptic.notification(.success)
        grokSummaries[key] = accepted
      } else {
        failedSummaries[key] = .other
      }
    } catch {
      failedSummaries[key] = YearInWeatherGrokFailure.classify(error)
    }
  }
}

#Preview {
  NavigationStack {
    YearInWeatherView()
      .environment(WeatherStore.shared)
  }
}

import SwiftUI
import UIKit

/// Picture card for sharing the year-in-weather recap: city and year, the
/// hottest and coldest days, precipitation and snow, the monthly average-high
/// strip, the summary, and DayCast branding with the campaign link.
///
/// Always drawn in the dark palette, matching the recap screen, which forces
/// dark appearance.
struct YearInWeatherShareCard: View {
  static let width: CGFloat = 390

  let recap: YearInWeather
  let summary: String

  var body: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space20) {
      header
      records
      totals
      monthlyStrip
      Text(summary)
        .font(DesignTokens.Typography.body())
        .foregroundStyle(DesignTokens.Palette.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
      footer
    }
    .padding(DesignTokens.Spacing.space24)
    .frame(width: Self.width, alignment: .leading)
    .background(DesignTokens.Palette.bgPrimary)
    .environment(\.colorScheme, .dark)
    .environment(\.dynamicTypeSize, .large)
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space4) {
      HStack(spacing: DesignTokens.Spacing.space8) {
        Image(systemName: "cloud.sun.fill")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(DesignTokens.Palette.accent)
        Text("DAYCAST")
          .font(.system(size: 13, weight: .bold))
          .tracking(1.6)
          .foregroundStyle(DesignTokens.Palette.textSecondary)
      }
      Text(recap.locationName)
        .font(DesignTokens.Typography.callout())
        .foregroundStyle(DesignTokens.Palette.textSecondary)
        .padding(.top, DesignTokens.Spacing.space8)
      Text(recap.title)
        .font(.system(size: 32, weight: .bold))
        .foregroundStyle(DesignTokens.Palette.textPrimary)
      Text(recap.rangeLabel)
        .font(DesignTokens.Typography.caption())
        .foregroundStyle(DesignTokens.Palette.textTertiary)
    }
  }

  private var records: some View {
    HStack(alignment: .top, spacing: DesignTokens.Spacing.space16) {
      record(
        label: "Hottest", record: recap.hottest, tint: DesignTokens.Palette.accentWarm)
      record(
        label: "Coldest", record: recap.coldest, tint: DesignTokens.Palette.accentCool)
    }
    .padding(DesignTokens.Layout.cardPadding)
    .dayCastCard(elevated: true)
  }

  private func record(label: String, record: YearInWeather.DayRecord, tint: Color) -> some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space4) {
      Text(label)
        .font(DesignTokens.Typography.caption())
        .foregroundStyle(DesignTokens.Palette.textTertiary)
      Text(recap.unit.formatShort(record.value))
        .font(.system(size: 44, weight: .semibold))
        .foregroundStyle(tint)
        .monospacedDigit()
      Text(recap.dayLabel(record.date))
        .font(DesignTokens.Typography.callout())
        .foregroundStyle(DesignTokens.Palette.textSecondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var totals: some View {
    HStack(alignment: .top, spacing: DesignTokens.Spacing.space12) {
      stat(label: "Precipitation", value: recap.formatPrecipitation(recap.totalPrecipitation))
      stat(label: "Snow", value: recap.formatSnowfall(recap.totalSnowfall))
      if let gust = recap.windiest {
        stat(label: "Strongest gust", value: recap.unit.formatWind(gust.value))
      }
    }
    .padding(DesignTokens.Layout.cardPadding)
    .dayCastCard()
  }

  private func stat(label: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space4) {
      Text(label)
        .font(DesignTokens.Typography.caption())
        .foregroundStyle(DesignTokens.Palette.textTertiary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
      Text(value)
        .font(DesignTokens.Typography.metric())
        .foregroundStyle(DesignTokens.Palette.textPrimary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .monospacedDigit()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var monthlyStrip: some View {
    let highs = recap.monthlyHighs
    let minHigh = highs.map(\.averageHigh).min() ?? 0
    let maxHigh = highs.map(\.averageHigh).max() ?? 1
    let span = max(maxHigh - minHigh, 1)
    let barMaxHeight: CGFloat = 72
    let barMinHeight: CGFloat = 10

    return VStack(alignment: .leading, spacing: DesignTokens.Spacing.space12) {
      Text("Average high by month")
        .font(DesignTokens.Typography.subsection())
        .foregroundStyle(DesignTokens.Palette.textPrimary)
      HStack(alignment: .bottom, spacing: DesignTokens.Spacing.space4) {
        ForEach(highs) { month in
          let fraction = (month.averageHigh - minHigh) / span
          let isPeak = month.month == recap.hottestMonth?.month
          VStack(spacing: DesignTokens.Spacing.space4) {
            Text(recap.unit.formatShort(month.averageHigh))
              .font(DesignTokens.Typography.micro())
              .foregroundStyle(
                isPeak ? DesignTokens.Palette.textPrimary : DesignTokens.Palette.textTertiary
              )
              .monospacedDigit()
              .lineLimit(1)
              .minimumScaleFactor(0.6)
            RoundedRectangle(cornerRadius: DesignTokens.Spacing.space4, style: .continuous)
              .fill(isPeak ? DesignTokens.Palette.accentWarm : DesignTokens.Palette.cardStroke)
              .frame(height: barMinHeight + (barMaxHeight - barMinHeight) * fraction)
            Text(YearInWeather.monthInitial(month.month))
              .font(DesignTokens.Typography.micro())
              .foregroundStyle(DesignTokens.Palette.textTertiary)
          }
          .frame(maxWidth: .infinity)
        }
      }
    }
    .padding(DesignTokens.Layout.cardPadding)
    .dayCastCard()
  }

  private var footer: some View {
    HStack {
      Text("Shared from DayCast")
        .font(DesignTokens.Typography.caption())
        .foregroundStyle(DesignTokens.Palette.textSecondary)
      Spacer()
      Text("apps.apple.com")
        .font(DesignTokens.Typography.caption())
        .foregroundStyle(DesignTokens.Palette.accent)
    }
    .padding(.top, DesignTokens.Spacing.space4)
  }
}

/// What the recap's Share button hands to the share sheet.
struct YearInWeatherSharePayload {
  let text: String
  let url: URL
  /// Nil when rendering failed; the share then falls back to plain text.
  let image: UIImage?
  let previewTitle: String
}

@MainActor
enum YearInWeatherShareRenderer {
  static let scale: CGFloat = 3

  static func render(recap: YearInWeather, summary: String) -> UIImage? {
    let renderer = ImageRenderer(content: YearInWeatherShareCard(recap: recap, summary: summary))
    renderer.scale = scale
    renderer.isOpaque = true
    guard let image = renderer.uiImage, image.size.width > 0, image.size.height > 0 else {
      return nil
    }
    return image
  }

  static func payload(recap: YearInWeather, summary: String) -> YearInWeatherSharePayload {
    YearInWeatherSharePayload(
      text: recap.shareText(summary: summary),
      url: ShareAttribution.appStoreURL(for: .yearInWeather),
      image: render(recap: recap, summary: summary),
      previewTitle: "\(recap.locationName): \(recap.title)"
    )
  }
}

/// Presents the system share sheet with the picture and the text (which ends in
/// the campaign link) as separate items, so Messages and X get both.
struct YearInWeatherActivitySheet: UIViewControllerRepresentable {
  let payload: YearInWeatherSharePayload

  func makeUIViewController(context: Context) -> UIActivityViewController {
    var items: [Any] = []
    if let image = payload.image {
      items.append(image)
    }
    items.append(payload.text)
    return UIActivityViewController(activityItems: items, applicationActivities: nil)
  }

  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
