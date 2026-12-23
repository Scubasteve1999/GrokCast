import SwiftUI

/// Rain / ice / snow changeover in one sentence. Informational, so the tint is cool;
/// NWS alerts keep the danger and warning colors.
struct WinterPrecipStrip: View {
  let outlook: WinterPrecipOutlook
  /// False inside a section that already draws its own plate.
  var plated: Bool = true

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.space8) {
      Image(systemName: "thermometer.snowflake")
        .font(DesignTokens.Typography.symbol(15))
        .foregroundStyle(DesignTokens.Palette.accentCool)
      VStack(alignment: .leading, spacing: DesignTokens.Spacing.space4) {
        Text(outlook.headline)
          .font(DesignTokens.Typography.callout())
          .foregroundStyle(DesignTokens.Palette.textPrimary)
          .fixedSize(horizontal: false, vertical: true)
        if let caveat = outlook.caveat {
          Text(caveat)
            .font(DesignTokens.Typography.caption())
            .foregroundStyle(DesignTokens.Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(plated ? DesignTokens.Spacing.space12 : 0)
    .weatherModuleChrome(plated)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(outlook.sentence)
    .accessibilityIdentifier(DayCastAccessibility.Today.winterPrecip)
  }
}
