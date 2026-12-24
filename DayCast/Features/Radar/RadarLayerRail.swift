import SwiftUI

/// Shared field-chrome geometry for the Live map overlays.
enum RadarMapChromeLayout {
  /// Map fills the Radar tab GeometryReader. Do not impose a 400pt floor.
  static let imposesMinimumMapSize = false

  static let overlayGap: CGFloat = 8

  /// Trailing inset from the map's right edge to the rail's leading edge, plus a gap,
  /// so the storm card and its close button never slide under the rail.
  ///
  /// The card's trailing padding is measured from the trailing edge of the overlay,
  /// which is also where the rail's trailing padding is measured from. `railWidth` is
  /// the rail's measured width; before the first layout pass it falls back to the
  /// rail's token size (a 44 pt button plus 8 pt padding on each side).
  static func stormCardTrailingClearance(
    railWidth: CGFloat,
    railTrailingPadding: CGFloat = DesignTokens.Spacing.space12,
    gap: CGFloat = DesignTokens.Spacing.space8
  ) -> CGFloat {
    let rail =
      railWidth > 0
      ? railWidth
      : DesignTokens.Layout.minHitTarget + DesignTokens.Spacing.space8 * 2
    return rail + railTrailingPadding + gap
  }

  /// Colorbar and layer rail sit on the same baseline above the Live dock.
  static func fieldOverlayBottomInset(
    tabBarClearance: CGFloat = WeatherStageSheet.tabBarClearance,
    controlPanelHeight: CGFloat
  ) -> CGFloat {
    tabBarClearance + controlPanelHeight + overlayGap
  }
}

/// Vertical map-edge layer toggles. Product / map options stay in Layers.
struct RadarLayerRail: View {
  @Environment(LightningStore.self) private var lightningStore
  @Bindable var radarState: RadarState
  var onOpenLayers: () -> Void

  var body: some View {
    VStack(spacing: DesignTokens.Spacing.space8) {
      // No working Xweather key: a lightning button would toggle an empty layer.
      if !lightningStore.isLayerUnavailable {
        railButton(
          systemImage: "bolt.fill",
          selected: radarState.showLightningLayer && !radarState.showsFuture,
          disabled: radarState.showsFuture,
          label: RadarChromeCopy.lightningLayerSwitch
        ) {
          radarState.showLightningLayer.toggle()
          Analytics.track(
            .lightningLayerToggle,
            parameters: ["on": radarState.showLightningLayer ? "1" : "0"]
          )
        }
      }

      railButton(
        systemImage: "flame.fill",
        selected: radarState.showFireLayer,
        disabled: false,
        label: RadarChromeCopy.fireLayerSwitch
      ) {
        radarState.showFireLayer.toggle()
        Analytics.track(
          .fireLayerToggle, parameters: ["on": radarState.showFireLayer ? "1" : "0"])
      }

      railButton(
        systemImage: "slider.horizontal.3",
        selected: false,
        disabled: false,
        label: RadarChromeCopy.layers
      ) {
        onOpenLayers()
      }
    }
    .padding(DesignTokens.Spacing.space8)
    .background(
      RoundedRectangle(cornerRadius: DesignTokens.Radius.small, style: .continuous)
        .fill(DesignTokens.Palette.bgSecondary.opacity(0.94))
    )
    .overlay(
      RoundedRectangle(cornerRadius: DesignTokens.Radius.small, style: .continuous)
        .stroke(DesignTokens.Palette.cardHairline, lineWidth: DesignTokens.Card.strokeWidth)
    )
  }

  private func railButton(
    systemImage: String,
    selected: Bool,
    disabled: Bool,
    label: String,
    action: @escaping () -> Void
  ) -> some View {
    Button {
      Haptic.impact(.light)
      action()
    } label: {
      Image(systemName: systemImage)
        .font(DesignTokens.Typography.headline())
        .foregroundStyle(
          selected ? DesignTokens.Palette.bgPrimary : DesignTokens.Palette.textSecondary
        )
        .frame(
          width: DesignTokens.Layout.minHitTarget,
          height: DesignTokens.Layout.minHitTarget
        )
        .background(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(selected ? DesignTokens.Palette.textPrimary : Color.clear)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .opacity(disabled ? 0.4 : 1)
    .accessibilityLabel(label)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
