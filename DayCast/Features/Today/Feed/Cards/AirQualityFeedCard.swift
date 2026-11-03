import SwiftUI

struct AirQualityDetailView: View {
  let aqi: Int
  private var category: AirQualityCategory { AirQualityCategory(usAQI: aqi) }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: DesignTokens.Spacing.space16) {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.space8) {
          Text("US AQI")
            .font(DesignTokens.Typography.caption())
            .foregroundStyle(DesignTokens.Palette.textTertiary)
          Text("\(aqi)")
            .font(DesignTokens.Typography.widgetTemp(64))
            .foregroundStyle(category.color)
            .monospacedDigit()
          Text(category.title)
            .font(DesignTokens.Typography.metric())
            .foregroundStyle(DesignTokens.Palette.textPrimary)
          Text(category.guidance)
            .font(DesignTokens.Typography.body())
            .foregroundStyle(DesignTokens.Palette.textSecondary)
        }
        .padding(DesignTokens.Spacing.space16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()

        Text("Values use the US AQI scale from Open-Meteo for your selected location.")
          .font(DesignTokens.Typography.caption())
          .foregroundStyle(DesignTokens.Palette.textTertiary)
      }
      .padding(DesignTokens.Spacing.space20)
      .padding(.bottom, DesignTokens.Layout.tabBarScrollClearance)
    }
    .background(DesignTokens.Palette.bgPrimary.ignoresSafeArea())
    .navigationTitle("Air Quality")
    .navigationBarTitleDisplayMode(.inline)
    .preferredColorScheme(.dark)
  }
}

/// Always-on Today card: US AQI, category, main pollutant, one advice line.
/// Pollen row only with real Open-Meteo data (Europe); elsewhere it says so plainly.
struct AirQualityTodayCard: View {
  let aqi: Int
  var mainPollutant: String?
  var pollen: PollenConditions?
  var plated: Bool = false
  var onTap: (() -> Void)?

  private var category: AirQualityCategory { AirQualityCategory(usAQI: aqi) }

  var body: some View {
    Button { onTap?() } label: {
      VStack(alignment: .leading, spacing: DesignTokens.Spacing.space8) {
        Text("Air Quality")
          .font(DesignTokens.Typography.caption())
          .foregroundStyle(DesignTokens.Palette.textSecondary)
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.space8) {
          Text("\(aqi)")
            .font(DesignTokens.Typography.metric())
            .foregroundStyle(DesignTokens.Palette.textPrimary)
            .monospacedDigit()
          Circle().fill(category.color).frame(width: 8, height: 8)
          Text(category.title)
            .font(DesignTokens.Typography.headline())
            .foregroundStyle(DesignTokens.Palette.textPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
          Spacer(minLength: 0)
          if let mainPollutant {
            Text(mainPollutant)
              .font(DesignTokens.Typography.caption())
              .foregroundStyle(DesignTokens.Palette.textTertiary)
          }
        }
        Text(category.shortAdvice)
          .font(DesignTokens.Typography.callout())
          .foregroundStyle(DesignTokens.Palette.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
        if let pollenLine = AirQualityCardCopy.pollenLine(pollen) {
          Text(pollenLine)
            .font(DesignTokens.Typography.caption())
            .foregroundStyle(DesignTokens.Palette.textTertiary)
        }
      }
      .padding(DesignTokens.Spacing.space16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .weatherModuleStyle()
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(AirQualityCardCopy.accessibility(aqi: aqi, mainPollutant: mainPollutant, pollen: pollen))
    .accessibilityIdentifier("daycast.today.airQuality")
  }
}

enum AirQualityCardCopy {
  /// Nil (row hidden) when there's no real pollen data, e.g. the US on Open-Meteo.
  static func pollenLine(_ pollen: PollenConditions?) -> String? {
    guard let pollen, pollen.hasData, let category = pollen.category else { return nil }
    return "Pollen: \(category)"
  }

  static func accessibility(aqi: Int, mainPollutant: String?, pollen: PollenConditions?) -> String {
    let category = AirQualityCategory(usAQI: aqi)
    var parts = ["Air quality \(aqi), \(category.title)"]
    if let mainPollutant { parts.append("Main pollutant \(mainPollutant)") }
    parts.append(category.shortAdvice)
    if let line = pollenLine(pollen) { parts.append(line) }
    return parts.joined(separator: ". ")
  }
}
