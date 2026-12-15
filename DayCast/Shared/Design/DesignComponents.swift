import SwiftUI

// MARK: - Figma screen chrome (DayCast Screens page)

struct FigmaScreenTitle: View {
  enum Style {
    case screen
    case studio
  }

  let title: String
  var style: Style = .screen

  var body: some View {
    Text(title)
      .scaledSystemFont(
        style == .screen ? 28 : 24, weight: .semibold,
        relativeTo: style == .screen ? .title : .title2, maxScale: 1.6)
      .foregroundStyle(DesignTokens.Palette.textPrimary)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct FigmaSectionLabel: View {
  let title: String

  var body: some View {
    Text(title)
      .font(DesignTokens.Typography.caption())
      .foregroundStyle(DesignTokens.Palette.textSecondary)
      // Calm weather UI: sentence case, no shouting caps / tracking.
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - Section chrome (Settings, More hub, long forms)

struct SettingsGroupCard<Content: View>: View {
  @ViewBuilder var content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      content()
    }
    .cardStyle(
      background: DesignTokens.Palette.cardBackground,
      stroke: DesignTokens.Palette.cardStroke,
      cornerRadius: DesignTokens.Layout.cardRadius
    )
  }
}

struct SettingsToggleRow: View {
  let title: String
  @Binding var isOn: Bool

  var body: some View {
    Toggle(isOn: $isOn) {
      Text(title)
        .font(DesignTokens.Typography.body())
        .foregroundStyle(DesignTokens.Palette.textPrimary)
    }
    .tint(DesignTokens.Palette.accent)
    .padding(.horizontal, DesignTokens.Spacing.space16)
    .padding(.vertical, DesignTokens.Spacing.space12)
  }
}

struct SettingsLinkRow: View {
  let title: String
  let icon: String
  let url: URL

  var body: some View {
    Link(destination: url) {
      HStack(spacing: DesignTokens.Spacing.space12) {
        Image(systemName: icon)
          .font(DesignTokens.Typography.body())
          .foregroundStyle(DesignTokens.Palette.accent)
          .frame(width: 24)
        Text(title)
          .font(DesignTokens.Typography.subsection())
          .foregroundStyle(DesignTokens.Palette.textPrimary)
        Spacer()
        Image(systemName: "arrow.up.right")
          .font(DesignTokens.Typography.caption())
          .foregroundStyle(DesignTokens.Palette.textTertiary)
      }
      .padding(.horizontal, DesignTokens.Spacing.space16)
      .padding(.vertical, DesignTokens.Spacing.space8)
      .frame(minHeight: DesignTokens.Layout.minHitTarget)
      .contentShape(Rectangle())
    }
  }
}

struct SettingsNavigationRow: View {
  let title: String
  let subtitle: String?
  let icon: String
  var tint: Color = DesignTokens.Palette.accent
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      SettingsNavigationRowLabel(title: title, subtitle: subtitle, icon: icon, tint: tint)
    }
    .buttonStyle(.plain)
  }
}

/// Row content shared by `SettingsNavigationRow` (button) and `NavigationLink` rows.
struct SettingsNavigationRowLabel: View {
  let title: String
  let subtitle: String?
  let icon: String
  var tint: Color = DesignTokens.Palette.accent

  var body: some View {
    HStack(spacing: DesignTokens.Spacing.space12) {
      Image(systemName: icon)
        .font(DesignTokens.Typography.symbol(16))
        .foregroundStyle(tint)
        .frame(width: 24)
      VStack(alignment: .leading, spacing: DesignTokens.Spacing.space2) {
        Text(title)
          .font(DesignTokens.Typography.body())
          .foregroundStyle(DesignTokens.Palette.textPrimary)
        if let subtitle {
          Text(subtitle)
            .font(DesignTokens.Typography.caption())
            .foregroundStyle(DesignTokens.Palette.textSecondary)
        }
      }
      Spacer()
      Image(systemName: "chevron.right")
        .font(DesignTokens.Typography.caption())
        .foregroundStyle(DesignTokens.Palette.textTertiary)
    }
    .padding(.horizontal, DesignTokens.Spacing.space16)
    .padding(.vertical, DesignTokens.Spacing.space8)
    .frame(minHeight: DesignTokens.Layout.minHitTarget)
    // Without this the Spacer between the title and the chevron is dead to
    // taps, so only the text and icons themselves are hittable.
    .contentShape(Rectangle())
  }
}

struct SettingsDivider: View {
  var body: some View {
    Divider()
      .overlay(DesignTokens.Palette.cardStroke)
      .padding(.leading, 52)
  }
}

// MARK: - More hub

struct MoreHubSheet: View {
  @Environment(WeatherStore.self) private var store
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 0) {
          hubHeader
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DesignTokens.Spacing.space20)
            .padding(.top, DesignTokens.Spacing.space16)
            .padding(.bottom, DesignTokens.Spacing.space16)

          VStack(spacing: DesignTokens.Layout.sectionSpacing) {
            SettingsGroupCard {
              ForEach(Array(WeatherStore.Tab.moreHub.enumerated()), id: \.element.id) { index, tab in
                if index > 0 { SettingsDivider() }
                SettingsNavigationRow(
                  title: moreTitle(for: tab),
                  subtitle: moreSubtitle(for: tab),
                  icon: tab.icon,
                  tint: moreTint(for: tab)
                ) {
                  Haptic.selection()
                  store.selectedTab = tab
                  dismiss()
                }
                .accessibilityAddTraits(store.selectedTab == tab ? .isSelected : [])
                .accessibilityIdentifier(DayCastAccessibility.MoreHub.row(tab))
              }
            }
            SettingsGroupCard {
              NavigationLink {
                YearInWeatherView()
              } label: {
                SettingsNavigationRowLabel(
                  title: Self.yearInWeatherTitle(),
                  subtitle: "Records, totals and a shareable recap",
                  icon: "calendar.badge.clock",
                  tint: DesignTokens.Palette.accentWarm
                )
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier(DayCastAccessibility.MoreHub.yearInWeather)
            }
          }
          .weatherStageSheet()
        }
      }
      .background {
        WeatherBackgroundLayer(
          conditionCode: store.displayedWeather?.conditionCode,
          isDay: store.displayedWeather.map {
            WeatherBackgroundView.isDay(from: $0.symbolName)
          }
            ?? WeatherBackgroundView.inferredIsDay(
              timeZone: store.displayedWeather?.locationTimeZone ?? .current
            )
        )
      }
      .navigationTitle("More")
      .navigationBarTitleDisplayMode(.inline)
      .weatherShowsThroughNavigationBar()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    .preferredColorScheme(.dark)
    .presentationDragIndicator(.visible)
    .presentationContentInteraction(.scrolls)
    .accessibilityIdentifier(DayCastAccessibility.MoreHub.root)
  }

  private var hubHeader: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Layout.cardInnerSpacing) {
      if let name = store.currentLocation?.name {
        Text(name)
          .font(DesignTokens.Typography.caption())
          .foregroundStyle(DesignTokens.Palette.textSecondary)
      }
      if let w = store.displayedWeather {
        HStack(alignment: .bottom, spacing: DesignTokens.Spacing.space8) {
          Text(store.formatTemperatureShort(w.currentTemp))
            .scaledSystemFont(44, weight: .semibold, relativeTo: .largeTitle, maxScale: 1.3)
            .foregroundStyle(DesignTokens.Palette.textPrimary)
            .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
          Text(w.conditionText)
            .font(DesignTokens.Typography.callout())
            .foregroundStyle(DesignTokens.Palette.textSecondary)
            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(DesignTokens.Layout.cardPadding)
  }

  static func yearInWeatherTitle(now: Date = Date(), calendar: Calendar = .current) -> String {
    "Your \(String(calendar.component(.year, from: now))) in weather"
  }

  private func moreTitle(for tab: WeatherStore.Tab) -> String {
    switch tab {
    case .grok: "Sky Check"
    default: tab.rawValue
    }
  }

  /// Named cities only. The GPS Near Me pin is not a saved place.
  static func savedPlacesSubtitle(for locations: [SavedLocation]) -> String {
    let count = EntitlementChecker.namedSavedCount(in: locations)
    return "\(count) saved place\(count == 1 ? "" : "s")"
  }

  private func moreSubtitle(for tab: WeatherStore.Tab) -> String {
    switch tab {
    case .grok:
      GrokAccessRules.moreHubGrokSubtitle(
        canUseAI: EntitlementChecker.canUseGrokAI(
          subscription: SubscriptionManager.shared,
          hasDeveloperKey: store.grokConfig.hasValidDeveloperKey
        )
      )
    case .locations:
      Self.savedPlacesSubtitle(for: store.savedLocations)
    case .settings: "Units, alerts, privacy"
    default: ""
    }
  }

  private func moreTint(for tab: WeatherStore.Tab) -> Color {
    switch tab {
    case .grok: DesignTokens.Palette.accent
    case .locations: DesignTokens.Palette.accentCool
    case .settings: DesignTokens.Palette.textSecondary
    default: DesignTokens.Palette.accent
    }
  }
}
