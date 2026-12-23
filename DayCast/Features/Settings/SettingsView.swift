import SwiftUI
import UIKit
import UserNotifications

/// Settings IA — fewer section headers, paywall card first, developer last (DEBUG only).
enum SettingsChrome {
  static let pro = "DayCast Pro"
  static let weather = "Weather"
  static let notifications = "Notifications"
  static let features = "Features"
  static let privacySupport = "Privacy & support"
  static let app = "App"
  static let developer = "Developer"

  #if DEBUG
    static let sectionTitles = [
      pro, weather, notifications, features, privacySupport, app, developer,
    ]
  #else
    static let sectionTitles = [
      pro, weather, notifications, features, privacySupport, app,
    ]
  #endif
}

struct SettingsView: View {
  @Environment(WeatherStore.self) private var store
  @Environment(SubscriptionManager.self) private var subscription
  @Environment(GrokBriefSafety.self) private var briefSafety
  @Environment(SevereWeatherStore.self) private var severeStore
  @Environment(\.scenePhase) private var scenePhase

  @State private var apiKeyInput = ""
  @State private var isEditingKey = false
  @State private var showSaveConfirmation = false
  @State private var isTestingConnection = false
  @State private var connectionTestResult: String?
  @State private var connectionTestSuccess = false
  @State private var showTemperatureUnits = false
  @State private var showBriefTimePicker = false
  @State private var showForecastEraNotice = false
  @AppStorage(ForecastEraNotice.dismissedIdKey) private var forecastEraDismissedId = ""
  @AppStorage(ForecastEraNotice.forceShowKey) private var forceForecastEraNotice = false
  @AppStorage(ForecastEraNotice.cachedJSONKey) private var forecastEraCachedJSON = ""
  @AppStorage(RefsAgreementConfiguration.forceKey) private var forceRefsAgreement = false

  private var hasKey: Bool {
    store.grokConfig.hasValidDeveloperKey
  }

  var body: some View {
    NavigationStack {
      settingsScroll
        .readableContentWidth(ReadableContentWidth.wide)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Key Saved", isPresented: $showSaveConfirmation) {
          Button("OK") {}
        } message: {
          Text("xAI API key securely stored in the iOS Keychain.")
        }
        .task {
          await store.refreshAlertNotificationAuthorizationStatus()
        }
        .onChange(of: scenePhase) { _, newPhase in
          if newPhase == .active {
            Task { await store.refreshAlertNotificationAuthorizationStatus() }
          }
        }
        .sheet(isPresented: $showForecastEraNotice) {
          ForecastEraNoticeCard()
        }
    }
    .preferredColorScheme(.dark)
  }

  private var settingsScroll: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: DesignTokens.Spacing.space24) {
        FigmaScreenTitle(title: "Settings")
        settingsSection(SettingsChrome.pro, card: proCard)
        settingsSection(SettingsChrome.weather, card: weatherCard)
        settingsSection(SettingsChrome.notifications, card: notificationsCard)
        settingsSection(SettingsChrome.features, card: featuresCard)
        settingsSection(SettingsChrome.privacySupport, card: privacySupportCard)
        settingsSection(SettingsChrome.app, card: appCard)
        #if DEBUG
          // Personal xAI key entry is a developer tool — never ships in Release.
          settingsSection(SettingsChrome.developer, card: developerCard)
        #endif
      }
      .padding(.horizontal, DesignTokens.Spacing.space20)
      .padding(.top, DesignTokens.Spacing.space16)
      .padding(.bottom, DesignTokens.Layout.tabBarScrollClearance)
    }
    .scrollContentBackground(.hidden)
    .background(DesignTokens.Palette.bgPrimary)
    .preferredColorScheme(.dark)
  }

  private func settingsSection<Card: View>(_ title: String, card: Card) -> some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space8) {
      FigmaSectionLabel(title: title)
      card
    }
  }

  private var proCard: some View {
    SettingsGroupCard {
      VStack(alignment: .leading, spacing: DesignTokens.Spacing.space12) {
        if subscription.isPro {
          Label("DayCast Pro is active", systemImage: "checkmark.seal.fill")
            .foregroundStyle(DesignTokens.Palette.success)
            .padding(.horizontal, DesignTokens.Spacing.space16)
            .padding(.top, DesignTokens.Spacing.space16)

          Text(PaywallPeriodCopy.activePlanTitle(isYearly: subscription.isYearly))
            .font(DesignTokens.Typography.subsection())
            .foregroundStyle(DesignTokens.Palette.textPrimary)
            .padding(.horizontal, DesignTokens.Spacing.space16)
            .accessibilityIdentifier(DayCastAccessibility.Settings.activePlan)

          Text(PaywallPeriodCopy.activePlanUnlocks(isYearly: subscription.isYearly))
            .font(DesignTokens.Typography.callout())
            .foregroundStyle(DesignTokens.Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, DesignTokens.Spacing.space16)
            .accessibilityIdentifier(DayCastAccessibility.Settings.activeUnlocks)

          Button("Manage Subscription") {
            if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
              UIApplication.shared.open(url)
            }
          }
          .padding(.horizontal, DesignTokens.Spacing.space16)
        } else {
          Text(PaywallPeriodCopy.generalProPitch)
            .font(DesignTokens.Typography.callout())
            .foregroundStyle(DesignTokens.Palette.textSecondary)
            .padding(.horizontal, DesignTokens.Spacing.space16)
            .padding(.top, DesignTokens.Spacing.space16)

          Button("View DayCast Pro") {
            PaywallCoordinator.shared.present(PaywallFeature.settingsEntry)
          }
          .font(DesignTokens.Typography.subsection())
          .foregroundStyle(DesignTokens.Palette.textPrimary)
          .frame(maxWidth: .infinity, minHeight: DesignTokens.Layout.minHitTarget)
          .background(
            DesignTokens.Palette.accent, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.small)
          )
          .padding(.horizontal, DesignTokens.Spacing.space16)
          .accessibilityIdentifier(DayCastAccessibility.Settings.proEntry)
        }

        Button("Restore Purchases") {
          Task { await subscription.restorePurchases() }
        }
        .font(DesignTokens.Typography.caption())
        .padding(.horizontal, DesignTokens.Spacing.space16)
        .padding(.bottom, DesignTokens.Spacing.space16)
        .disabled(subscription.purchaseInFlight)

        if let error = subscription.lastErrorMessage {
          Text(error)
            .font(DesignTokens.Typography.caption())
            .foregroundStyle(DesignTokens.Palette.danger)
            .padding(.horizontal, DesignTokens.Spacing.space16)
            .padding(.bottom, DesignTokens.Spacing.space8)
        }
      }
    }
  }

  private var weatherCard: some View {
    SettingsGroupCard {
      temperatureRow
      SettingsDivider()
      toggleRow(
        title: "Storm reports",
        subtitle: "Local storm reports from NWS/SPC. For spotters.",
        icon: "mappin.and.ellipse",
        isOn: Binding(
          get: { severeStore.showsStormReports },
          set: { severeStore.showsStormReports = $0 }
        )
      )
      SettingsDivider()
      toggleRow(
        title: "Travel weather",
        subtitle: store.significantLocationUpdatesEnabled
          ? "Significant location changes" : "Off",
        icon: "location.circle.fill",
        isOn: Binding(
          get: { store.significantLocationUpdatesEnabled },
          set: { store.significantLocationUpdatesEnabled = $0 }
        )
      )
    }
  }

  private var notificationsCard: some View {
    SettingsGroupCard {
      toggleRow(
        title: "Morning brief",
        subtitle: store.morningBriefEnabled
          ? "Daily at \(store.morningBriefHour):00 AM" : "Off",
        icon: "bell.fill",
        isOn: Binding(
          get: { store.morningBriefEnabled },
          set: { newValue in
            if newValue,
              !EntitlementChecker.canUseMorningBrief(
                subscription: subscription, hasDeveloperKey: hasKey)
            {
              PaywallCoordinator.shared.present(.grokAI)
              return
            }
            store.morningBriefEnabled = newValue
          }
        )
      )
      if store.morningBriefEnabled {
        SettingsDivider()
        hourPickerRow
      }
      SettingsDivider()
      toggleRow(
        title: "Severe weather",
        subtitle: store.alertNotificationsEnabled ? "Push when active" : "Off",
        icon: "exclamationmark.triangle.fill",
        isOn: Binding(
          get: { store.alertNotificationsEnabled },
          set: { enabled in
            store.alertNotificationsEnabled = enabled
            if enabled {
              Task { await store.requestAlertNotificationPermissionIfNeeded() }
            }
          }
        )
      )
      if store.alertNotificationsEnabled {
        SettingsDivider()
        alertNotificationStatusRow
          .padding(.horizontal, DesignTokens.Spacing.space16)
          .padding(.vertical, DesignTokens.Spacing.space8)
      }
      SettingsDivider()
      toggleRow(
        title: "Rain alerts",
        subtitle: store.rainAlertsEnabled ? "Next 2 Hours start/stop" : "Off",
        icon: "cloud.rain.fill",
        isOn: Binding(
          get: { store.rainAlertsEnabled },
          set: { enabled in
            store.rainAlertsEnabled = enabled
            if enabled {
              Task { await store.requestAlertNotificationPermissionIfNeeded() }
            }
          }
        )
      )
      SettingsDivider()
      toggleRow(
        title: "Fire alerts",
        subtitle: store.fireProximityNotificationsEnabled
          ? "Within \(Int(store.fireProximityRadiusMiles)) mi" : "Off",
        icon: "flame.fill",
        isOn: Binding(
          get: { store.fireProximityNotificationsEnabled },
          set: { enabled in
            store.fireProximityNotificationsEnabled = enabled
            if enabled {
              Task { await store.requestAlertNotificationPermissionIfNeeded() }
            }
          }
        )
      )
      if store.fireProximityNotificationsEnabled {
        SettingsDivider()
        fireRadiusRow
      }
      SettingsDivider()
      toggleRow(
        title: "Notification sounds",
        subtitle: store.notificationSoundsEnabled ? "On" : "Off",
        icon: "speaker.wave.2.fill",
        isOn: Binding(
          get: { store.notificationSoundsEnabled },
          set: { store.notificationSoundsEnabled = $0 }
        )
      )
    }
  }

  private var featuresCard: some View {
    SettingsGroupCard {
      toggleRow(
        title: "Live Activity",
        subtitle: EntitlementChecker.canUseLiveActivity(subscription: subscription)
          ? PaywallPeriodCopy.liveActivityActiveSubtitle
          : PaywallPeriodCopy.liveActivityRequiresPro,
        icon: "lock.rectangle.stack.fill",
        isOn: Binding(
          get: { store.liveActivityEnabled },
          set: { newValue in
            if newValue, !EntitlementChecker.canUseLiveActivity(subscription: subscription) {
              PaywallCoordinator.shared.present(.liveActivity)
              return
            }
            store.liveActivityEnabled = newValue
          }
        )
      )
      SettingsDivider()
      toggleRow(
        title: "Today's Take",
        subtitle: briefSafety.isFeatureHidden
          ? "Hidden — tap to restore" : "Morning brief and widget",
        icon: "sparkles",
        isOn: Binding(
          get: { !briefSafety.isFeatureHidden },
          set: { isOn in
            briefSafety.isFeatureHidden = !isOn
            store.refreshGrokBriefSurfaces()
          }
        )
      )
      SettingsDivider()
      NavigationLink {
        TripPlannerView()
      } label: {
        settingsChevronRow(title: "Trip planner", icon: "airplane.departure")
      }
      .buttonStyle(.plain)
      // iPad has no More sheet (regular width hides the compact tab bar), so the
      // recap needs an entry here too. Shown only in the year-end window
      // (Dec 1 – Jan 15), like the More hub row.
      if let recapYear = YearInWeather.recapYear() {
        SettingsDivider()
        NavigationLink {
          YearInWeatherView()
        } label: {
          settingsChevronRow(
            title: MoreHubSheet.yearInWeatherTitle(year: recapYear), icon: "calendar.badge.clock")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(DayCastAccessibility.Settings.yearInWeather)
      }
    }
  }

  private var privacySupportCard: some View {
    SettingsGroupCard {
      toggleRow(
        title: "Share analytics",
        subtitle: PostHogAnalytics.isConfigured
          ? "Anonymous usage · no session replay"
          : "Off until POSTHOG_API_KEY is set",
        icon: "chart.bar.fill",
        isOn: Binding(
          get: { !PostHogAnalytics.isOptedOut },
          set: { PostHogAnalytics.setOptedOut(!$0) }
        )
      )
      .disabled(!PostHogAnalytics.isConfigured)
      SettingsDivider()
      SettingsLinkRow(title: "Privacy policy", icon: "hand.raised", url: AppLinks.privacyPolicy)
      SettingsDivider()
      SettingsLinkRow(title: "Terms of use", icon: "doc.text", url: AppLinks.termsOfUse)
      SettingsDivider()
      SettingsLinkRow(title: "Support", icon: "questionmark.circle", url: AppLinks.support)
      SettingsDivider()
      SettingsLinkRow(title: "Contact", icon: "envelope", url: AppLinks.supportEmail)
      SettingsDivider()
      SettingsLinkRow(
        title: "Weather data · Open-Meteo", icon: "link", url: AppLinks.openMeteo)
    }
  }

  #if DEBUG
    private var developerCard: some View {
      SettingsGroupCard {
        developerKeySection
        SettingsDivider()
        SettingsLinkRow(title: "Get xAI API key", icon: "link", url: AppLinks.xAIConsole)
        SettingsDivider()
        toggleRow(
          title: "Force RRFS notice",
          subtitle: "DEBUG. Ignore the October 2026 date window.",
          icon: "hammer",
          isOn: $forceForecastEraNotice
        )
        SettingsDivider()
        toggleRow(
          title: "Force REFS agreement",
          subtitle: "DEBUG. Sample timing window. Not a live extract.",
          icon: "clock",
          isOn: $forceRefsAgreement
        )
      }
    }
  #endif

  private var appCard: some View {
    SettingsGroupCard {
      infoRow(
        title: "Version",
        value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
      SettingsDivider()
      infoRow(
        title: "Build",
        value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1")
      if offersForecastEraExplainer {
        SettingsDivider()
        Button {
          Haptic.impact(.light)
          showForecastEraNotice = true
        } label: {
          settingsChevronRow(
            title: ForecastEraNotice.Copy.settingsRowTitle, icon: "building.columns")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(DayCastAccessibility.Settings.forecastEraNotice)
      }
      SettingsDivider()
      Button {
        Haptic.impact(.light)
        AppReviewPrompt.openWriteReview()
      } label: {
        settingsChevronRow(title: "Rate DayCast", icon: "star.fill", trailing: "arrow.up.right")
      }
      .buttonStyle(.plain)
      SettingsDivider()
      Button {
        Haptic.impact(.light)
        store.clearLocalWeatherCache()
      } label: {
        HStack {
          Label("Clear weather cache", systemImage: "trash")
            .foregroundStyle(DesignTokens.Palette.danger)
          Spacer()
        }
        .padding(.horizontal, DesignTokens.Spacing.space16)
        .padding(.vertical, DesignTokens.Spacing.space8)
        .frame(minHeight: DesignTokens.Layout.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
  }

  private var offersForecastEraExplainer: Bool {
    _ = forecastEraDismissedId
    _ = forceForecastEraNotice
    _ = forecastEraCachedJSON
    return ForecastEraNotice.shouldOfferExplainer()
  }

  #if DEBUG
    @ViewBuilder
    private var developerKeySection: some View {
      VStack(alignment: .leading, spacing: DesignTokens.Spacing.space12) {
        Button {
          if !isEditingKey {
            apiKeyInput = ""
            isEditingKey = true
            connectionTestResult = nil
          }
        } label: {
          HStack(spacing: DesignTokens.Spacing.space12) {
            Image(systemName: "key.fill")
              .font(DesignTokens.Typography.symbol(16))
              .foregroundStyle(DesignTokens.Palette.accent)
              .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
              Text("xAI API key")
                .font(DesignTokens.Typography.subsection())
                .foregroundStyle(DesignTokens.Palette.textPrimary)
              Text(developerKeySubtitle)
                .font(DesignTokens.Typography.caption())
                .foregroundStyle(DesignTokens.Palette.textSecondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
              .font(DesignTokens.Typography.caption())
              .foregroundStyle(DesignTokens.Palette.textTertiary)
          }
          .padding(.horizontal, DesignTokens.Spacing.space16)
          .padding(.vertical, DesignTokens.Spacing.space8)
          .frame(minHeight: DesignTokens.Layout.minHitTarget)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        if isEditingKey {
          SettingsDivider()
          VStack(alignment: .leading, spacing: 8) {
            SecureField("xai-XXXXXXXXXXXXXXXXXXXXXXXX", text: $apiKeyInput)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .font(DesignTokens.Typography.monoBody())
              .padding(10)
              .background(
                DesignTokens.Palette.cardElevated,
                in: RoundedRectangle(cornerRadius: DesignTokens.Radius.small)
              )
            HStack {
              Button("Cancel") {
                isEditingKey = false
                apiKeyInput = ""
              }
              .buttonStyle(.bordered)
              Spacer()
              Button("Save Securely") {
                saveDeveloperKey()
              }
              .buttonStyle(.borderedProminent)
              .disabled(!isValidDeveloperKeyFormat(apiKeyInput))
            }
          }
          .padding(.horizontal, DesignTokens.Spacing.space16)
          .padding(.bottom, DesignTokens.Spacing.space12)
        } else if hasKey {
          SettingsDivider()
          Button {
            testGrokConnection()
          } label: {
            HStack {
              if isTestingConnection {
                ProgressView().scaleEffect(0.8)
                Text("Testing API connection…")
              } else {
                Label("Test API connection", systemImage: "network")
              }
              Spacer()
            }
            .padding(.horizontal, DesignTokens.Spacing.space16)
            .padding(.vertical, DesignTokens.Spacing.space12)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(isTestingConnection)

          if let result = connectionTestResult {
            Text(result)
              .font(DesignTokens.Typography.caption())
              .foregroundStyle(
                connectionTestSuccess ? DesignTokens.Palette.success : DesignTokens.Palette.danger)
              .padding(.horizontal, DesignTokens.Spacing.space16)
              .padding(.bottom, DesignTokens.Spacing.space8)
          }

          if !store.grokConfig.isUsingEmbeddedDeveloperKey {
            Button("Clear Key") {
              store.clearXAIApiKey()
              connectionTestResult = nil
              Haptic.notification(.success)
            }
            .font(DesignTokens.Typography.caption())
            .foregroundStyle(DesignTokens.Palette.danger)
            .padding(.horizontal, DesignTokens.Spacing.space16)
            .padding(.bottom, DesignTokens.Spacing.space12)
          }
        }
      }
    }

    private var developerKeySubtitle: String {
      if store.grokConfig.isUsingEmbeddedDeveloperKey {
        return "Embedded · Debug"
      }
      if hasKey {
        return "Configured · Secure"
      }
      return "Not configured"
    }
  #endif

  private var hourPickerRow: some View {
    Button {
      showBriefTimePicker = true
    } label: {
      settingsChevronRow(
        title: "Brief time",
        icon: "clock",
        value: "\(store.morningBriefHour):00 AM"
      )
      .accessibilityHidden(true)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Self.briefTimeAccessibilityLabel(hour: store.morningBriefHour))
    .confirmationDialog(
      "Brief time",
      isPresented: $showBriefTimePicker,
      titleVisibility: .visible
    ) {
      ForEach(7...11, id: \.self) { hour in
        Button("\(hour):00 AM") { store.morningBriefHour = hour }
      }
    }
  }

  /// One VoiceOver name for the Brief time row. The Menu chevron sibling stays visual-only.
  static func briefTimeAccessibilityLabel(hour: Int) -> String {
    "Brief time, \(hour):00 AM"
  }

  private var fireRadiusRow: some View {
    Menu {
      ForEach([10, 25, 50], id: \.self) { miles in
        Button("\(miles) miles") { store.fireProximityRadiusMiles = Double(miles) }
      }
    } label: {
      settingsChevronRow(
        title: "Notify within",
        icon: "circle.dashed",
        value: "\(Int(store.fireProximityRadiusMiles)) mi"
      )
    }
  }

  private var temperatureRow: some View {
    Button {
      showTemperatureUnits = true
    } label: {
      settingsChevronRow(
        title: "Temperature",
        icon: "thermometer.medium",
        value: store.temperatureUnit.displayName
      )
      .accessibilityHidden(true)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(store.temperatureUnit.settingsRowAccessibilityLabel)
    .confirmationDialog(
      "Temperature",
      isPresented: $showTemperatureUnits,
      titleVisibility: .visible
    ) {
      ForEach(TemperatureUnit.allCases) { unit in
        Button(unit.displayName) { store.temperatureUnit = unit }
      }
    }
  }

  private func toggleRow(
    title: String,
    subtitle: String,
    icon: String,
    isOn: Binding<Bool>
  ) -> some View {
    HStack(spacing: DesignTokens.Spacing.space12) {
      Image(systemName: icon)
        .font(DesignTokens.Typography.symbol(16))
        .foregroundStyle(DesignTokens.Palette.accent)
        .frame(width: 24)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(DesignTokens.Typography.subsection())
          .foregroundStyle(DesignTokens.Palette.textPrimary)
        Text(subtitle)
          .font(DesignTokens.Typography.caption())
          .foregroundStyle(DesignTokens.Palette.textSecondary)
      }
      .accessibilityHidden(true)
      Spacer()
      NamedSettingsSwitch(isOn: isOn, label: title)
    }
    .padding(.horizontal, DesignTokens.Spacing.space16)
    .padding(.vertical, DesignTokens.Spacing.space8)
    .frame(minHeight: DesignTokens.Layout.minHitTarget)
    .accessibilityElement(children: .contain)
  }

  private func infoRow(title: String, value: String) -> some View {
    HStack {
      Text(title)
        .font(DesignTokens.Typography.subsection())
        .foregroundStyle(DesignTokens.Palette.textPrimary)
      Spacer()
      Text(value)
        .font(DesignTokens.Typography.caption())
        .foregroundStyle(DesignTokens.Palette.textSecondary)
    }
    .padding(.horizontal, DesignTokens.Spacing.space16)
    .padding(.vertical, DesignTokens.Spacing.space8)
    .frame(minHeight: DesignTokens.Layout.minHitTarget)
  }

  private func settingsChevronRow(
    title: String,
    icon: String,
    value: String? = nil,
    trailing: String = "chevron.right"
  ) -> some View {
    HStack(spacing: DesignTokens.Spacing.space12) {
      Image(systemName: icon)
        .font(DesignTokens.Typography.symbol(16))
        .foregroundStyle(DesignTokens.Palette.accent)
        .frame(width: 24)
        .accessibilityHidden(true)
      Text(title)
        .font(DesignTokens.Typography.subsection())
        .foregroundStyle(DesignTokens.Palette.textPrimary)
      Spacer()
      if let value {
        Text(value)
          .font(DesignTokens.Typography.caption())
          .foregroundStyle(DesignTokens.Palette.textSecondary)
      }
      Image(systemName: trailing)
        .font(DesignTokens.Typography.caption())
        .foregroundStyle(DesignTokens.Palette.textTertiary)
        .accessibilityHidden(true)
    }
    .padding(.horizontal, DesignTokens.Spacing.space16)
    .padding(.vertical, DesignTokens.Spacing.space8)
    .frame(minHeight: DesignTokens.Layout.minHitTarget)
    .contentShape(Rectangle())
  }

  @ViewBuilder
  private var alertNotificationStatusRow: some View {
    let status = store.alertNotificationAuthorizationStatus
    HStack(spacing: 8) {
      Image(systemName: notificationStatusIcon(for: status))
        .foregroundStyle(notificationStatusColor(for: status))
      VStack(alignment: .leading, spacing: 2) {
        Text(notificationStatusTitle(for: status))
          .font(DesignTokens.Typography.caption())
        Text(notificationStatusDetail(for: status))
          .font(DesignTokens.Typography.micro())
          .foregroundStyle(DesignTokens.Palette.textSecondary)
      }
      Spacer()
      if status == .denied {
        Button("Open Settings") {
          if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
          }
        }
        .font(DesignTokens.Typography.caption())
        .buttonStyle(.bordered)
      }
    }
    .padding(.vertical, 4)
    if status == .notDetermined {
      Button {
        Haptic.impact(.light)
        Task { await store.requestAlertNotificationPermissionIfNeeded() }
      } label: {
        Text("Allow notifications")
          .font(DesignTokens.Typography.subsection())
          .foregroundStyle(DesignTokens.Palette.accent)
          .frame(maxWidth: .infinity, minHeight: DesignTokens.Layout.minHitTarget)
          .background(
            DesignTokens.Palette.cardElevated,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.small, style: .continuous)
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("settings.allowNotifications")
    }
  }

  private func notificationStatusIcon(for status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized, .provisional, .ephemeral: "checkmark.circle.fill"
    case .denied: "bell.slash.fill"
    case .notDetermined: "bell.badge"
    @unknown default: "bell"
    }
  }

  private func notificationStatusColor(for status: UNAuthorizationStatus) -> Color {
    switch status {
    case .authorized, .provisional, .ephemeral: DesignTokens.Palette.success
    case .denied: DesignTokens.Palette.danger
    case .notDetermined: DesignTokens.Palette.warning
    @unknown default: DesignTokens.Palette.textSecondary
    }
  }

  private func notificationStatusTitle(for status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized, .provisional, .ephemeral: "Notifications enabled"
    case .denied: "Notifications disabled in Settings"
    case .notDetermined: "Notifications aren't allowed yet"
    @unknown default: "Notification status unknown"
    }
  }

  private func notificationStatusDetail(for status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized, .provisional, .ephemeral:
      "You will receive alerts for new Warnings and Watches."
    case .denied:
      "Enable notifications in iOS Settings to receive severe weather alerts."
    case .notDetermined:
      "Allow them to receive severe weather alerts."
    @unknown default:
      ""
    }
  }

  #if DEBUG
    private func saveDeveloperKey() {
      let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
      guard isValidDeveloperKeyFormat(trimmed) else { return }
      store.saveXAIApiKey(trimmed)
      isEditingKey = false
      apiKeyInput = ""
      connectionTestResult = nil
      Haptic.notification(.success)
      showSaveConfirmation = true
    }

    private func testGrokConnection() {
      guard hasKey else { return }
      isTestingConnection = true
      connectionTestResult = nil

      Task {
        do {
          let response = try await GrokAPIService.complete(
            messages: [
              GrokAPIMessage(
                role: "user", content: "Reply with exactly: 'DayCast connection OK'")
            ],
            feature: .connectionTest,
            maxTokens: 32)
          isTestingConnection = false
          connectionTestSuccess = response.lowercased().contains("ok")
          connectionTestResult =
            connectionTestSuccess
            ? "Connection successful • API responded correctly"
            : "Unexpected response: \(response)"
        } catch {
          isTestingConnection = false
          connectionTestSuccess = false
          connectionTestResult = "Connection failed: \(error.localizedDescription)"
        }
      }
    }

    private func isValidDeveloperKeyFormat(_ key: String) -> Bool {
      let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.hasPrefix("xai-") && trimmed.count > 25
    }
  #endif
}

/// System switch with an explicit VoiceOver name and On/Off value.
/// SwiftUI `Toggle("")` exposes an unnamed 0/1 control.
struct NamedSettingsSwitch: UIViewRepresentable {
  @Binding var isOn: Bool
  var label: String

  func makeCoordinator() -> Coordinator { Coordinator(isOn: $isOn) }

  func makeUIView(context: Context) -> LabeledUISwitch {
    let control = LabeledUISwitch()
    control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
    return control
  }

  func updateUIView(_ uiView: LabeledUISwitch, context: Context) {
    context.coordinator.isOn = $isOn
    uiView.onTintColor = UIColor(DesignTokens.Palette.accent)
    uiView.accessibilityLabel = label
    uiView.spokenValue = isOn ? "On" : "Off"
    if uiView.isOn != isOn {
      uiView.setOn(isOn, animated: false)
    }
  }

  final class Coordinator: NSObject {
    var isOn: Binding<Bool>
    init(isOn: Binding<Bool>) { self.isOn = isOn }
    @objc func changed(_ sender: UISwitch) {
      isOn.wrappedValue = sender.isOn
    }
  }
}

final class LabeledUISwitch: UISwitch {
  var spokenValue: String = "Off"
  override var accessibilityValue: String? {
    get { spokenValue }
    set { }
  }
}

#Preview {
  SettingsView()
    .environment(WeatherStore())
    .environment(SubscriptionManager.shared)
    .environment(GrokBriefSafety())
    .environment(SevereWeatherStore.shared)
    .preferredColorScheme(.dark)
}
