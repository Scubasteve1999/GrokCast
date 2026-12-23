import SwiftUI

/// Compact, non-blocking details for the tapped storm cell.
struct StormCellETACard: View {
  let cell: StormCell
  let eta: StormCellETA
  let cityName: String
  let now: Date
  let units: TemperatureUnit
  let timeZone: TimeZone
  let onClose: () -> Void

  private var summary: String {
    StormCellETACopy.summary(
      cell: cell, eta: eta, cityName: cityName, now: now, units: units, timeZone: timeZone)
  }

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      VStack(alignment: .leading, spacing: 4) {
        Text(summary)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(DesignTokens.Palette.radarTextPrimary)
        if let attributes = StormCellETACopy.attributes(for: cell, units: units) {
          Text(attributes)
            .font(.caption)
            .foregroundStyle(DesignTokens.Palette.radarTextPrimary)
        }
        Text(StormCellETACopy.ageLine(minutes: eta.ageMinutes))
          .font(.caption)
          .foregroundStyle(
            eta.ageMinutes > StormCellETA.agingMinutes
              ? DesignTokens.Palette.warning : DesignTokens.Palette.radarTextSecondary)
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 10)
      .accessibilityElement(children: .combine)

      Button(action: onClose) {
        Image(systemName: "xmark")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(DesignTokens.Palette.radarTextPrimary)
          .frame(
            width: DesignTokens.Layout.minHitTarget, height: DesignTokens.Layout.minHitTarget
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(StormCellETACopy.closeLabel)
    }
    .padding(.leading, 12)
    .background {
      RoundedRectangle(cornerRadius: DesignTokens.Radius.small, style: .continuous)
        .fill(Color.black.opacity(0.46))
        .overlay(
          RoundedRectangle(cornerRadius: DesignTokens.Radius.small, style: .continuous)
            .stroke(DesignTokens.Palette.cardHairline, lineWidth: DesignTokens.Card.strokeWidth)
        )
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(DayCastAccessibility.Radar.stormCard)
  }
}
