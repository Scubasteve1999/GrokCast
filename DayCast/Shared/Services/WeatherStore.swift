import CoreLocation
import Foundation
import Network
import SwiftUI
import UserNotifications
import WidgetKit

/// Lightweight connectivity monitor (NWPathMonitor) for proactive offline detection.
/// Exposed via WeatherStore.isOffline so views can show wifi.slash + specific messaging
/// without duplicating monitor code. Started on store init (app lifetime).
@Observable
final class NetworkMonitor {
  private let monitor = NWPathMonitor()
  private let queue = DispatchQueue(label: "com.daycast.networkmonitor")
  var isConnected = true

  init() {
    monitor.pathUpdateHandler = { [weak self] path in
      // Adopt Swift Concurrency for the UI-visible isConnected update (removes manual Dispatch).
      Task { @MainActor [weak self] in
        self?.isConnected = (path.status == .satisfied)
      }
    }
    monitor.start(queue: queue)
  }

  deinit {
    monitor.cancel()
  }
}

@MainActor
@Observable
final class WeatherStore {
  public static let shared = WeatherStore()

  /// Injectable network boundaries for deterministic refresh/race tests.
  struct Fetchers {
    var forecast: ((SavedLocation, TemperatureUnit) async throws -> DayCastWeather)?
    var observation: ((SavedLocation) async throws -> NWSObservation?)?
    var openWeatherMap: ((SavedLocation) async throws -> (OpenWeatherMapCurrentWeather, OpenWeatherMapForecast))?
  }

  private let fetchers: Fetchers
  private let loadPersistedState: Bool
  private var selectionRevision = UUID()
  private var forecastRequestID = UUID()
  private var observationRequestID = UUID()
  private var openWeatherMapRequestID = UUID()
  private var alertsRequestID = UUID()

  private struct RequestSelection: Equatable {
    let location: SavedLocation?
    let units: TemperatureUnit
    let revision: UUID
  }

  private var requestSelection: RequestSelection {
    RequestSelection(location: currentLocation, units: temperatureUnit, revision: selectionRevision)
  }

  /// Run synchronously at every selection assignment, including GPS updates with a stable ID.
  private func invalidateSelectedWeather() {
    selectionRevision = UUID()
    currentWeather = nil
    currentNWSObservation = nil
    currentOpenWeatherMapWeather = nil
    openWeatherMapForecast = nil
    lastObservationFetch = nil
    observationForLocation = nil
    lastOpenWeatherMapFetch = nil
    openWeatherMapForLocation = nil
    activeAlerts = []
    lastAlertsFetch = nil
    alertsForLocation = nil
    alertsAttemptedForLocation = nil
    lastAlertsFetchSucceeded = false
    weatherError = nil
    isLoadingWeather = false
  }

  /// `didSet` rather than a call at each assignment site: the location is set from
  /// ten places (startup, GPS, picker, defaults), and the push agent needs to know
  /// about all of them. `scheduleSync()` is debounced and skips unchanged payloads,
  /// so the churn during a refresh costs nothing.
  var currentLocation: SavedLocation? {
    didSet {
      guard !Self.sameWeatherLocation(currentLocation, oldValue) else { return }
      invalidateSelectedWeather()
      guard loadPersistedState else { return }
      PushRegistrationService.shared.scheduleSync()
      alertHistory = AlertHistoryStore.loadHistory(for: currentLocation?.id)
      _grokAIViewModel?.syncThread(to: currentLocation?.id)
    }
  }
  var currentWeather: DayCastWeather?
  var savedLocations: [SavedLocation] = []
  var isLoadingWeather = false
  var weatherError: String?

  /// Weather that belongs to the selected city. Nil while a switch is in flight
  /// so Today/Forecast never pair a new name with the previous city's numbers.
  var displayedWeather: DayCastWeather? {
    Self.weatherMatchingSelection(currentWeather, location: currentLocation, units: temperatureUnit)
  }

  var selectedTab: Tab = .today
  /// Today Outlook plate: open Radar already on Future when frames exist.
  var pendingRadarShowsFuture = false

  func consumePendingRadarFuture() -> Bool {
    let value = pendingRadarShowsFuture
    pendingRadarShowsFuture = false
    return value
  }

  // Connectivity for offline-aware error UI (banner uses wifi.slash icon + specific copy).
  private let networkMonitor = NetworkMonitor()
  var isOffline: Bool { !networkMonitor.isConnected }

  /// Persisted flag tracking whether the first-launch permission explanation flow has been seen.
  /// Set (and persisted) when the user taps Get Started (or any explicit "use my position" / ENABLE path).
  /// Auto-set in init for prior users (status != .notDetermined) so they never re-see the explanation.
  /// When false on a true first launch (with .notDetermined), Today shows the welcome + explanation sheet.
  var hasRequestedLocationPermission: Bool = false

  nonisolated static let significantLocationUpdatesEnabledKey =
    "daycast_significant_location_updates_enabled"
  private var significantLocationUpdatesEnabledKey: String {
    Self.significantLocationUpdatesEnabledKey
  }
  private var _significantLocationUpdatesEnabled = false

  /// Travel weather. Off until the user turns it on, so a fresh install never sees the
  /// Always-location prompt. Turning it on is what asks for Always (see
  /// `LocationService.startSignificantLocationChanges`).
  /// Existing installs keep whatever was stored, including the old seeded `true`.
  var significantLocationUpdatesEnabled: Bool {
    get { _significantLocationUpdatesEnabled }
    set {
      guard newValue != _significantLocationUpdatesEnabled else { return }
      _significantLocationUpdatesEnabled = newValue
      UserDefaults.standard.set(newValue, forKey: significantLocationUpdatesEnabledKey)
      applySignificantLocationPreference()
    }
  }

  private let temperatureUnitKey = "daycast_temperature_unit"
  private var _temperatureUnit: TemperatureUnit = .fahrenheit

  /// Display and Open-Meteo fetch units (°F/mph vs °C/km/h).
  var temperatureUnit: TemperatureUnit {
    get { _temperatureUnit }
    set {
      guard newValue != _temperatureUnit else { return }
      _temperatureUnit = newValue
      invalidateSelectedWeather()
      // Same-turn as selectLocation: nil weather + not-loading is Today's empty-city gate.
      isLoadingWeather = currentLocation != nil
      guard loadPersistedState else { return }
      UserDefaults.standard.set(newValue.rawValue, forKey: temperatureUnitKey)
      PushRegistrationService.shared.scheduleSync()
      Task { await refreshWeather() }
    }
  }

  private let liveActivityEnabledKey = "daycast_live_activity_enabled"
  private var _liveActivityEnabled = false

  /// Readable from BG task scheduling without hopping through the store instance.
  nonisolated static var persistedLiveActivityEnabled: Bool {
    UserDefaults.standard.bool(forKey: "daycast_live_activity_enabled")
  }

  /// Live Activity on Lock Screen / Dynamic Island (score + minutecast).
  var liveActivityEnabled: Bool {
    get { _liveActivityEnabled }
    set {
      guard newValue != _liveActivityEnabled else { return }
      _liveActivityEnabled = newValue
      UserDefaults.standard.set(newValue, forKey: liveActivityEnabledKey)
      if newValue {
        syncScoreSurfacesFromCurrentWeather()
        BackgroundAlertRefreshService.scheduleAlertRefreshTask()
      } else {
        WeatherLiveActivityManager.end()
        BackgroundAlertRefreshService.scheduleAlertRefreshTask()
      }
    }
  }

  private var _morningBriefEnabled = MorningBriefNotificationService.persistedEnabled
  private var _morningBriefHour = MorningBriefNotificationService.persistedHour

  var morningBriefEnabled: Bool {
    get { _morningBriefEnabled }
    set {
      guard newValue != _morningBriefEnabled else { return }
      _morningBriefEnabled = newValue
      UserDefaults.standard.set(newValue, forKey: MorningBriefNotificationService.enabledKey)
      PushRegistrationService.shared.scheduleSync()
      if newValue {
        Task {
          await MorningBriefGenerator.generateIfStale(weatherStore: self)
        }
      } else {
        MorningBriefNotificationService.cancel()
      }
    }
  }

  /// Local notification hour (7–11) for the cached Grok morning brief.
  var morningBriefHour: Int {
    get { _morningBriefHour }
    set {
      let clamped = min(11, max(7, newValue))
      guard clamped != _morningBriefHour else { return }
      _morningBriefHour = clamped
      UserDefaults.standard.set(clamped, forKey: MorningBriefNotificationService.hourKey)
      PushRegistrationService.shared.scheduleSync()
      Task { await syncMorningBriefNotification(briefBody: cachedGrokBriefOneLiner()) }
    }
  }

  nonisolated static let rainAlertsEnabledKey = "daycast_rain_alerts_enabled"
  nonisolated static let fireProximityNotificationsEnabledKey =
    "daycast_fire_proximity_notifications_enabled"
  nonisolated static let fireProximityRadiusMilesKey = "daycast_fire_proximity_radius_miles"

  /// Readable from BG task scheduling without hopping through the store instance.
  nonisolated static var persistedRainAlertsEnabled: Bool {
    UserDefaults.standard.bool(forKey: rainAlertsEnabledKey)
  }

  private var _rainAlertsEnabled: Bool = UserDefaults.standard.bool(
    forKey: WeatherStore.rainAlertsEnabledKey)

  /// Opt-in local notifications for new nearby wildfire activity (default off).
  nonisolated static var persistedFireProximityNotificationsEnabled: Bool {
    UserDefaults.standard.bool(forKey: fireProximityNotificationsEnabledKey)
  }

  nonisolated static var persistedFireProximityRadiusMiles: Double {
    let value = UserDefaults.standard.double(forKey: fireProximityRadiusMilesKey)
    if value >= 5 { return value }
    return FireNotifyConfig.default.radiusMiles
  }

  private var _fireProximityNotificationsEnabled = UserDefaults.standard.bool(
    forKey: WeatherStore.fireProximityNotificationsEnabledKey)
  private var _fireProximityRadiusMiles: Double = {
    let value = UserDefaults.standard.double(forKey: WeatherStore.fireProximityRadiusMilesKey)
    return value >= 5 ? value : FireNotifyConfig.default.radiusMiles
  }()

  var fireProximityNotificationsEnabled: Bool {
    get { _fireProximityNotificationsEnabled }
    set {
      guard newValue != _fireProximityNotificationsEnabled else { return }
      _fireProximityNotificationsEnabled = newValue
      UserDefaults.standard.set(newValue, forKey: Self.fireProximityNotificationsEnabledKey)
      if newValue {
        Task { await scheduleBackgroundAlertRefreshIfEnabled() }
      } else {
        BackgroundAlertRefreshService.scheduleAlertRefreshTask()
      }
    }
  }

  /// Miles from selected / background location for fire proximity notifies (10 / 25 / 50).
  var fireProximityRadiusMiles: Double {
    get { _fireProximityRadiusMiles }
    set {
      let clamped: Double
      switch newValue {
      case ...15: clamped = 10
      case ...35: clamped = 25
      default: clamped = 50
      }
      guard clamped != _fireProximityRadiusMiles else { return }
      _fireProximityRadiusMiles = clamped
      UserDefaults.standard.set(clamped, forKey: Self.fireProximityRadiusMilesKey)
    }
  }

  var rainAlertsEnabled: Bool {
    get { _rainAlertsEnabled }
    set {
      guard newValue != _rainAlertsEnabled else { return }
      _rainAlertsEnabled = newValue
      UserDefaults.standard.set(newValue, forKey: Self.rainAlertsEnabledKey)
      if newValue {
        Task { await scheduleBackgroundAlertRefreshIfEnabled() }
        if let weather = currentWeather {
          Task { await RainAlertService.checkAndNotify(weather: weather, units: temperatureUnit) }
        }
      } else {
        BackgroundAlertRefreshService.scheduleAlertRefreshTask()
      }
    }
  }

  private var _notificationSoundsEnabled = DayCastNotificationSounds.isEnabled

  var notificationSoundsEnabled: Bool {
    get { _notificationSoundsEnabled }
    set {
      guard newValue != _notificationSoundsEnabled else { return }
      _notificationSoundsEnabled = newValue
      UserDefaults.standard.set(newValue, forKey: DayCastNotificationSounds.enabledKey)
      // Sound is a device-local default the worker cannot read, so it has to be
      // re-reported or server pushes drift from the in-app setting.
      PushRegistrationService.shared.scheduleSync()
      Task { await syncMorningBriefNotification(briefBody: cachedGrokBriefOneLiner()) }
    }
  }

  func formatTemperature(_ value: Double) -> String {
    temperatureUnit.format(value)
  }

  func formatTemperatureShort(_ value: Double) -> String {
    temperatureUnit.formatShort(value)
  }

  func formatWindSpeed(_ value: Double) -> String {
    temperatureUnit.formatWind(value)
  }

  enum Tab: String, CaseIterable, Identifiable {
    case today = "Today"
    case forecast = "Forecast"
    case radar = "Radar"
    case alerts = "Alerts"
    case grok = "AI"
    case locations = "Locations"
    case settings = "Settings"

    var id: String { rawValue }
    var icon: String {
      switch self {
      case .today: "sun.max"
      case .forecast: "calendar"
      case .radar: "map.fill"
      case .alerts: "bell.fill"
      case .grok: "cloud.bolt.fill"
      case .locations: "mappin.and.ellipse"
      case .settings: "gearshape"
      }
    }
  }

  let locationService = LocationService()
  private let openMeteo = OpenMeteoService()
  private let nwsService = NWSService()

  /// Secure Grok/xAI API configuration (developer key mode)
  let grokConfig = GrokAPIConfiguration(mode: .developerKey)

  /// Pro + proxy, or a pasted/DEBUG key. All Grok HTTP goes through `GrokAPIService`.
  var canUseGrok: Bool {
    GrokAuthResolver.canAccessGrok(
      configuration: grokConfig, subscription: SubscriptionManager.shared)
  }
  let openWeatherMapService = OpenWeatherMapService()

  private let savedLocationsKey = "daycast_saved_locations"
  private let hasRequestedLocationPermissionKey = "daycast_has_requested_location_permission"
  private let hasAttemptedDeviceLocationKey = "daycast_has_attempted_device_location"

  /// True after the first real GPS attempt (`useCurrentDeviceLocation`). Denied
  /// without a locate does not count — enabling in Settings can still auto-acquire.
  var hasAttemptedDeviceLocation = false

  /// First-run / GPS wait: Today shows the feed-shaped skeleton instead of Olive Branch.
  var isAcquiringDeviceLocation = false

  /// GPS failed and Today is showing the default city (never a Near Me pin).
  var isShowingDefaultLocationFallback = false

  /// Banner copy when GPS fails and Olive Branch weather is on screen as recovery.
  nonisolated static let gpsFallbackHonestyMessage =
    "Could not get your GPS. Showing default Olive Branch, MS — not your position."

  var isLocationAuthorized: Bool {
    let status = locationService.authorizationStatus
    return status == .authorizedWhenInUse || status == .authorizedAlways
  }

  // NWS alerts/obs: additive hybrid, US-only, non-fatal. Open-Meteo remains primary.
  var activeAlerts: [NWSAlert] = []
  var alertHistory: [NWSAlert] = []
  private var lastAlertsFetch: Date?
  /// Last successful NWS alerts fetch. Nil until one has succeeded for this process.
  var lastAlertsFetchAt: Date? { lastAlertsFetch }
  private var alertsForLocation: UUID?
  /// True when the most recent alerts fetch for the current location succeeded authoritatively.
  private var lastAlertsFetchSucceeded = false
  /// Location of the last alerts attempt, success or failure. Distinct from
  /// `alertsForLocation`, which only advances on a successful fetch.
  private var alertsAttemptedForLocation: UUID?

  var alertsLoadState: AlertsLoadState {
    AlertsLoadState.resolve(
      currentLocationID: currentLocation?.id,
      attemptedLocationID: alertsAttemptedForLocation,
      lastSucceeded: lastAlertsFetchSucceeded
    )
  }

  nonisolated static let alertNotificationsEnabledKey = "daycast_alert_notifications_enabled"

  /// Synchronous read of persisted alert notification preference (scheduling from any thread).
  nonisolated static var persistedAlertNotificationsEnabled: Bool {
    if UserDefaults.standard.object(forKey: alertNotificationsEnabledKey) == nil {
      return true
    }
    return UserDefaults.standard.bool(forKey: alertNotificationsEnabledKey)
  }

  private var _alertNotificationsEnabled = true

  /// User-controlled preference for local severe weather alert notifications.
  var alertNotificationsEnabled: Bool {
    get { _alertNotificationsEnabled }
    set {
      guard newValue != _alertNotificationsEnabled else { return }
      _alertNotificationsEnabled = newValue
      UserDefaults.standard.set(newValue, forKey: Self.alertNotificationsEnabledKey)
      PushRegistrationService.shared.scheduleSync()
      if newValue {
        Task { await scheduleBackgroundAlertRefreshIfEnabled() }
      } else {
        // Re-evaluate: rain / fire / Live Activity may still need BG refresh.
        BackgroundAlertRefreshService.scheduleAlertRefreshTask()
      }
    }
  }

  /// Mirrors UNUserNotificationCenter authorization (refreshed on appear / toggle).
  var alertNotificationAuthorizationStatus: UNAuthorizationStatus = .notDetermined

  var currentNWSObservation: NWSObservation?
  private var lastObservationFetch: Date?
  private var observationForLocation: UUID?

  /// Additive hybrid layer from OpenWeatherMap (current + 3-hour forecast). Open-Meteo remains primary.
  var currentOpenWeatherMapWeather: OpenWeatherMapCurrentWeather?
  var openWeatherMapForecast: OpenWeatherMapForecast?
  private var lastOpenWeatherMapFetch: Date?
  private var openWeatherMapForLocation: UUID?

  /// Used to debounce full refreshes triggered by significant location updates
  /// (the system often delivers an initial update shortly after starting monitoring,
  /// which can race with the MainTabView .task initial load).
  private var lastSignificantRefreshDate: Date?

  /// True once the cold-launch initial weather/NWS load has finished (MainTabView .task).
  /// Significant location updates still update the saved location entry before this,
  /// but skip the weather/NWS refresh trio until initial load completes.
  private(set) var hasCompletedInitialLoad = false

  /// Coalesces concurrent cold-launch initial load callers (e.g. racing .task vs sig delivery).
  private var initialLoadTask: Task<Void, Never>?

  /// Coalesces first-run auto GPS so Allow + .task cannot request location twice.
  private var deviceLocationAcquireTask: Task<Void, Never>?

  /// Coalesces the launch / foreground Near Me one-shot fix.
  private var nearMeRefreshTask: Task<Bool, Never>?

  /// Near Me reloads weather only past this distance — same ~1 km as the 0.01° pin match.
  nonisolated static let nearMeRefreshDistance: CLLocationDistance = 1_000

  /// Shared Grok AI view model — survives tab switches so in-flight streams and history persist.
  private var _grokAIViewModel: GrokAIViewModel?
  var grokAIViewModel: GrokAIViewModel {
    if let _grokAIViewModel { return _grokAIViewModel }
    let vm = GrokAIViewModel(weatherStore: self)
    _grokAIViewModel = vm
    return vm
  }

  /// Performs the one-time cold-launch initial load (weather + NWS observation if missing).
  /// Safe to call from multiple concurrent contexts — only the first caller runs fetches.
  func performInitialLoadIfNeeded() async {
    if hasCompletedInitialLoad { return }

    // Coalescing: assign initialLoadTask before awaiting so a second concurrent caller
    // sees the in-flight task and awaits .value instead of starting duplicate fetches.
    if let existing = initialLoadTask {
      await existing.value
      return
    }

    let task = Task<Void, Never> { @MainActor in
      defer { self.initialLoadTask = nil }

      if Self.shouldAutoAcquireDeviceLocation(
        hasAttempted: self.hasAttemptedDeviceLocation,
        isAuthorized: self.isLocationAuthorized,
        savedLocations: self.savedLocations)
      {
        await self.acquireDeviceLocationIfNeeded()
        self.hasCompletedInitialLoad = true
        self.lastSignificantRefreshDate = Date()
        return
      }

      if self.isLocationAuthorized {
        if await self.refreshNearMeLocationIfNeeded() {
          // Near Me moved: weather already reloaded for the fresh fix, so
          // "Updated" belongs to the location actually used.
        } else if self.currentWeather == nil {
          await self.refreshWeather()
        } else {
          // Stale-while-revalidate: cached snapshot already on screen; refresh quietly.
          Task { await self.refreshWeather() }
        }
        // Intentional: mark complete even on fetch failure so sig-handler refreshes are not
        // blocked forever on launch; user can tap RETRY for manual recovery.
        self.hasCompletedInitialLoad = true
        self.lastSignificantRefreshDate = Date()
      }
      // Not authorized yet: leave incomplete so Allow can load GPS/weather.
    }

    initialLoadTask = task
    await task.value
  }

  /// An isolated store skips persistence, automatic refreshes, and notification/widget effects.
  init(loadPersistedState: Bool = true, fetchers: Fetchers = Fetchers()) {
    self.loadPersistedState = loadPersistedState
    self.fetchers = fetchers
    guard loadPersistedState else { return }
    if let rawUnit = UserDefaults.standard.string(forKey: temperatureUnitKey),
      let unit = TemperatureUnit(rawValue: rawUnit)
    {
      _temperatureUnit = unit
    }
    WidgetDataStore.migrateLegacySavedLocationsIfNeeded()
    WidgetDataStore.migrateLegacySnapshotIfNeeded()
    loadSavedLocations()
    // Default to Olive Branch, MS (tactical Mississippi location)
    if savedLocations.isEmpty {
      savedLocations = [SavedLocation.oliveBranch]
    }
    currentLocation = savedLocations.first
    hasAttemptedDeviceLocation = UserDefaults.standard.bool(
      forKey: hasAttemptedDeviceLocationKey)
    // Returning users who already have a GPS pin or a chosen city should not
    // get a surprise locate on upgrade. First-run default Olive Branch stays
    // unmarked so Allow can auto-acquire once.
    if isLocationAuthorized {
      let firstRunDefault = Self.isFirstRunDefaultLocations(savedLocations)
      if !firstRunDefault && !hasAttemptedDeviceLocation {
        hasAttemptedDeviceLocation = true
        UserDefaults.standard.set(true, forKey: hasAttemptedDeviceLocationKey)
      }
    }
    // Do not hydrate Olive Branch as "you" before the first GPS attempt.
    if !Self.shouldSkipPlaceholderWeather(
      hasAttemptedDeviceLocation: hasAttemptedDeviceLocation,
      savedLocations: savedLocations)
    {
      hydrateCachedWeatherIfNeeded()
    }

    // Load + auto-complete first-launch flag for prior users (any non-.notDetermined status means
    // they have seen a permission prompt before). Only pure new installs (never prompted) see the
    // polished welcome + pre-explanation sheet on first launch.
    hasRequestedLocationPermission = UserDefaults.standard.bool(
      forKey: hasRequestedLocationPermissionKey)
    if locationService.authorizationStatus != .notDetermined {
      if !hasRequestedLocationPermission {
        hasRequestedLocationPermission = true
        UserDefaults.standard.set(true, forKey: hasRequestedLocationPermissionKey)
      }
    }

    // Travel weather defaults off. Nothing is written until the user flips the toggle.
    _significantLocationUpdatesEnabled = Self.persistedSignificantLocationUpdatesEnabled()

    // Wire handler so significant updates (background) can keep the Current Location entry
    // and weather reasonably fresh.
    locationService.significantLocationHandler = { [weak self] clLoc in
      Task { @MainActor [weak self] in
        await self?.handleSignificantLocationUpdate(clLoc)
      }
    }

    applySignificantLocationPreference()

    if UserDefaults.standard.object(forKey: Self.alertNotificationsEnabledKey) == nil {
      _alertNotificationsEnabled = true
      UserDefaults.standard.set(true, forKey: Self.alertNotificationsEnabledKey)
    } else {
      _alertNotificationsEnabled = UserDefaults.standard.bool(
        forKey: Self.alertNotificationsEnabledKey)
    }

    Task { @MainActor in
      await refreshAlertNotificationAuthorizationStatus()
    }

    if UserDefaults.standard.object(forKey: liveActivityEnabledKey) != nil {
      _liveActivityEnabled = UserDefaults.standard.bool(forKey: liveActivityEnabledKey)
    }

    _morningBriefEnabled = MorningBriefNotificationService.persistedEnabled
    _morningBriefHour = MorningBriefNotificationService.persistedHour
    _notificationSoundsEnabled = DayCastNotificationSounds.isEnabled

    // Do NOT auto-request device location on every cold launch.
    // First Allow (whenInUse/always, never attempted, default Olive Branch
    // only) calls useCurrentDeviceLocation() once via
    // handleLocationAuthorizationChange / performInitialLoadIfNeeded.
    // Later launches load last-saved weather. Toolbar / Use my position
    // remain the explicit GPS paths.
  }

  func loadSavedLocations() {
    let decoded: [SavedLocation]?
    let groupLocations = WidgetDataStore.loadLocations()
    if !groupLocations.isEmpty {
      decoded = groupLocations
    } else if let legacyData = UserDefaults.standard.data(forKey: savedLocationsKey),
      let legacyLocations = try? JSONDecoder().decode([SavedLocation].self, from: legacyData)
    {
      decoded = legacyLocations
      WidgetDataStore.saveLocations(legacyLocations)
    } else {
      decoded = nil
    }

    if let decoded {
      savedLocations = decoded

      // One-time deduplication for historical duplicates (e.g. same coords appearing
      // as both isCurrent and non-isCurrent from previous "always on launch" behavior).
      // Keeps at most one entry per ~0.01° coordinate cluster, preferring the isCurrent one.
      var deduped: [SavedLocation] = []
      var keyToIndex: [String: Int] = [:]

      for loc in savedLocations {
        let key = "\(Int(loc.latitude * 100))_\(Int(loc.longitude * 100))"
        if let existingIdx = keyToIndex[key] {
          // Duplicate coords: keep the isCurrent version if this one is current
          if loc.isCurrent && !deduped[existingIdx].isCurrent {
            deduped[existingIdx] = loc
          }
        } else {
          keyToIndex[key] = deduped.count
          deduped.append(loc)
        }
      }

      // Ensure only one isCurrent flag is set (in case of older data)
      var foundCurrent = false
      for i in deduped.indices {
        if deduped[i].isCurrent {
          if foundCurrent {
            var copy = deduped[i]
            copy.isCurrent = false
            deduped[i] = copy
          } else {
            foundCurrent = true
          }
        }
      }

      savedLocations = deduped
      if !savedLocations.isEmpty {
        saveLocations()  // persist the cleaned list
      }
    }
  }

  func saveLocations() {
    if let data = try? JSONEncoder().encode(savedLocations) {
      UserDefaults.standard.set(data, forKey: savedLocationsKey)
      WidgetDataStore.saveLocations(savedLocations)
    }
  }

  /// Persists a weather snapshot for the in-app Locations list and cold launch.
  /// Home Screen widgets refuse this unless `daycast_is_pro` (Monthly or Yearly).
  private func persistWidgetSnapshot(
    from weather: DayCastWeather,
    score: DayCastScore? = nil,
    minutecast: MinutecastSummary? = nil,
    grokBriefOneLiner: String? = nil
  ) {
    let computedScore =
      score
      ?? DayCastScoreCalculator.score(
        for: weather, alerts: activeAlerts, units: temperatureUnit)
    let computedMinutecast =
      minutecast
      ?? MinutecastEngine.summary(from: weather.minutely15, units: temperatureUnit)
    let brief: String?
    if EntitlementChecker.canUseWidgetGrokBrief(
      subscription: SubscriptionManager.shared,
      hasDeveloperKey: grokConfig.hasValidDeveloperKey
    ) {
      brief =
        grokBriefOneLiner
        ?? WidgetDataStore.loadSnapshot(for: weather.location.id)?.grokBriefOneLiner
    } else {
      brief = nil
    }

    WidgetDataStore.saveSnapshot(
      WidgetWeatherSnapshot(
        weather: weather,
        grokCastScore: computedScore.value,
        grokCastScoreLabel: computedScore.label,
        minutecastMessage: computedMinutecast.message,
        grokBriefOneLiner: brief
      ))
    WidgetTimelineReloader.requestReload()
  }

  /// Keeps widget score/minutecast, Live Activity, and optional Grok one-liner in sync.
  func syncScoreSurfacesFromCurrentWeather(grokBriefOneLiner: String? = nil) {
    guard loadPersistedState, let weather = displayedWeather else { return }
    let score = DayCastScoreCalculator.score(
      for: weather, alerts: activeAlerts, units: temperatureUnit)
    let minutecast = MinutecastEngine.summary(
      from: weather.minutely15, units: temperatureUnit)
    persistWidgetSnapshot(
      from: weather,
      score: score,
      minutecast: minutecast,
      grokBriefOneLiner: grokBriefOneLiner
    )

    guard liveActivityEnabled,
      EntitlementChecker.canUseLiveActivity(subscription: SubscriptionManager.shared),
      let name = currentLocation?.name
    else {
      if !liveActivityEnabled
        || !EntitlementChecker.canUseLiveActivity(subscription: SubscriptionManager.shared)
      {
        WeatherLiveActivityManager.end()
      }
      return
    }

    WeatherLiveActivityManager.sync(
      weather: weather,
      score: score,
      minutecast: minutecast,
      locationName: name,
      temperatureText: formatTemperatureShort(weather.currentTemp),
      enabled: liveActivityEnabled,
      alerts: activeAlerts
    )
  }

  /// Updates the widget Grok one-liner after the Today brief is fetched.
  func refreshWidgetSnapshotGrokBrief() {
    syncScoreSurfacesFromCurrentWeather(grokBriefOneLiner: cachedGrokBriefOneLiner())
  }

  func refreshGrokBriefSurfaces() {
    refreshWidgetSnapshotGrokBrief()
    Task { await syncMorningBriefNotification(briefBody: cachedGrokBriefOneLiner()) }
  }

  func syncMorningBriefNotification(briefBody: String?) async {
    await MorningBriefNotificationService.scheduleIfEnabled(briefBody: briefBody)
  }

  private func cachedGrokBriefOneLiner() -> String? {
    guard !GrokBriefSafety.shared.isFeatureHidden else { return nil }
    guard let text = GrokBriefCache.loadValidOneLiner(for: self) else { return nil }
    guard !GrokBriefSafety.shared.isBriefHidden(text) else { return nil }
    return text
  }

  /// Hydrates `currentWeather` from the App Group widget snapshot so cold launch can show
  /// last-known data immediately (stale-while-revalidate) instead of skeleton shimmer.
  private func hydrateCachedWeatherIfNeeded() {
    guard currentWeather == nil, let loc = currentLocation else { return }
    guard let snapshot = WidgetDataStore.loadSnapshot(for: loc.id) else { return }
    let weather = DayCastWeather(snapshot: snapshot)
    currentWeather = Self.weatherMatchingSelection(weather, location: loc, units: temperatureUnit)
    // Untagged / wrong-unit snapshots are refused; show skeleton until refresh, not the GPS CTA.
    if currentWeather == nil {
      isLoadingWeather = true
    }
  }

  /// Persists a lightweight alert summary for widgets after a successful NWS fetch.
  private func persistWidgetAlertSummary(for location: SavedLocation, alerts: [NWSAlert]) {
    let active = alerts.filter { !$0.isExpired }
    let summary: WidgetAlertSummary?
    if active.isEmpty {
      summary = nil
    } else {
      let grouped = NWSAlertGrouping.representatives(from: active)
      let top = grouped.max(by: { $0.severityLevel < $1.severityLevel }) ?? grouped[0]
      let latestExpiry = grouped.compactMap(\.expires).max()
      summary = WidgetAlertSummary(
        locationID: location.id,
        topEvent: top.event,
        topSeverityLevel: top.severityLevel,
        topIsWarning: top.isWarning,
        topIsWatch: top.isWatch,
        activeCount: grouped.count,
        topExpires: top.expires,
        anyActiveUntil: latestExpiry
      )
    }
    WidgetDataStore.saveAlertSummary(summary, for: location.id)
    WidgetTimelineReloader.requestReload()
  }

  /// Marks that the first-launch permission explanation flow has been completed (persisted).
  /// Called from the welcome "Get Started", explanation "Continue", useCurrentDeviceLocation, and ENABLE button.
  /// Subsequent launches (or any explicit location request) will skip the explanation and go straight to weather (or the appropriate auth UI).
  func markLocationPermissionRequested() {
    hasRequestedLocationPermission = true
    UserDefaults.standard.set(true, forKey: hasRequestedLocationPermissionKey)
  }

  /// Back-compat forwarding helper (used by existing call sites during the rename transition).
  /// Prefer markLocationPermissionRequested going forward.
  func markFirstLaunchCompleted() {
    markLocationPermissionRequested()
  }

  private func applySignificantLocationPreference() {
    if significantLocationUpdatesEnabled {
      let status = locationService.authorizationStatus
      if status == .authorizedAlways || status == .authorizedWhenInUse {
        MainActor.assumeIsolated {
          locationService.startSignificantLocationChanges()
        }
      }
    } else {
      MainActor.assumeIsolated {
        locationService.stopSignificantLocationChanges()
      }
    }
  }

  @MainActor
  private func handleSignificantLocationUpdate(_ clLoc: CLLocation) async {
    guard significantLocationUpdatesEnabled else { return }

    // significant location update received (diag removed for release)

    let name = await locationService.reverseGeocode(clLoc) ?? "Current Location"
    updateCurrentDeviceLocationEntry(using: clLoc, name: name)

    // Keep the viewed weather on the user's selected location. Only update/refresh
    // if they are currently looking at their "Current Location" (do not hijack a
    // manually selected fixed saved city).
    if currentLocation?.isCurrent == true {
      currentLocation = savedLocations.first(where: { $0.isCurrent }) ?? currentLocation

      // Cold launch: iOS often delivers an initial sig update before MainTabView .task runs.
      // Location entry is updated above; defer weather/NWS until performInitialLoadIfNeeded finishes.
      guard hasCompletedInitialLoad else {
        return
      }

      // Debounce to avoid redundant full refreshes on rapid successive deliveries.
      // Do NOT bump `lastSignificantRefreshDate` on the early return — resetting it
      // here slides the window forever under burst CLC updates and can starve refresh.
      let now = Date()
      if let last = lastSignificantRefreshDate, now.timeIntervalSince(last) < 45 {
        return
      }
      lastSignificantRefreshDate = now
      await refreshWeather()
    }
  }

  // MARK: - Near Me one-shot refresh (When In Use)

  /// True when `fix` is far enough from the Near Me pin to reload weather.
  nonisolated static func nearMeMovedMeaningfully(
    from pin: SavedLocation, to fix: CLLocation
  ) -> Bool {
    let pinLocation = CLLocation(latitude: pin.latitude, longitude: pin.longitude)
    return fix.distance(from: pinLocation) >= nearMeRefreshDistance
  }

  /// Launch and foreground: one-shot fix for Near Me with When In Use or Always.
  /// Significant Location Changes need Always, so this is the When In Use path.
  /// Never requests Always and never surfaces errors. Returns true when the pin
  /// moved and weather was reloaded for the new fix.
  @MainActor
  @discardableResult
  func refreshNearMeLocationIfNeeded() async -> Bool {
    guard currentLocation?.isCurrent == true, isLocationAuthorized else { return false }
    if let inFlight = nearMeRefreshTask { return await inFlight.value }

    let task = Task<Bool, Never> { @MainActor in
      defer { self.nearMeRefreshTask = nil }
      // Simulator: `requestLocation()` returns the pinned Olive Branch, so this is a no-op.
      guard let fix = try? await self.locationService.requestLocation(),
        let pin = self.currentLocation, pin.isCurrent,
        Self.nearMeMovedMeaningfully(from: pin, to: fix)
      else { return false }
      let name = await self.locationService.reverseGeocode(fix)
      return await self.applyNearMeFix(fix, name: name)
    }
    nearMeRefreshTask = task
    return await task.value
  }

  /// Moves the Near Me pin to `fix` and reloads weather there. False when Near Me
  /// is not selected or `fix` is within `nearMeRefreshDistance` of the pin.
  @MainActor
  func applyNearMeFix(_ fix: CLLocation, name: String?) async -> Bool {
    guard let pin = currentLocation, pin.isCurrent,
      Self.nearMeMovedMeaningfully(from: pin, to: fix)
    else { return false }
    // Move this pin in place. Otherwise a promoted pin (e.g. first-run Olive Branch)
    // would be demoted to a named city and take a free user's saved slot.
    deviceLocationEntryID = pin.id
    updateCurrentDeviceLocationEntry(using: fix, name: name ?? "Current Location")
    currentLocation = savedLocations.first(where: { $0.isCurrent }) ?? currentLocation
    await refreshWeather()
    lastSignificantRefreshDate = Date()
    return true
  }

  /// scenePhase `.active` after launch. Near Me gets a fresh fix; if it did not
  /// move but weather is stale, refresh in place so "Updated" stays honest.
  @MainActor
  func handleSceneDidBecomeActive() async {
    guard hasCompletedInitialLoad, currentLocation?.isCurrent == true else { return }
    if await refreshNearMeLocationIfNeeded() { return }
    if let fetchedAt = displayedWeather?.fetchedAt, WidgetRelativeTime.isStale(fetchedAt) {
      await refreshWeather()
    }
  }

  /// UserDefaults key holding the UUID of the auto-managed "current device location" entry,
  /// so movement updates that entry in place instead of accumulating one entry per move.
  private static let deviceLocationEntryIDKey = "daycast_device_location_entry_id"

  private var deviceLocationEntryID: UUID? {
    get {
      UserDefaults.standard.string(forKey: Self.deviceLocationEntryIDKey).flatMap(UUID.init)
    }
    set {
      UserDefaults.standard.set(newValue?.uuidString, forKey: Self.deviceLocationEntryIDKey)
    }
  }

  @MainActor
  private func updateCurrentDeviceLocationEntry(using clLoc: CLLocation, name: String) {
    // Clear isCurrent flags (exact logic extracted from useCurrentDeviceLocation success path)
    for i in savedLocations.indices {
      if savedLocations[i].isCurrent {
        var copy = savedLocations[i]
        copy.isCurrent = false
        savedLocations[i] = copy
      }
    }

    let targetLat = clLoc.coordinate.latitude
    let targetLon = clLoc.coordinate.longitude

    if let idx = savedLocations.firstIndex(where: {
      abs($0.latitude - targetLat) < 0.01 && abs($0.longitude - targetLon) < 0.01
    }) {
      var existing = savedLocations[idx]
      existing.name = name
      existing.latitude = targetLat
      existing.longitude = targetLon
      existing.isCurrent = true
      savedLocations[idx] = existing
    } else if let autoID = deviceLocationEntryID,
      let idx = savedLocations.firstIndex(where: { $0.id == autoID })
    {
      // Device moved: relocate the auto-managed entry instead of inserting a new one,
      // so significant-location updates can't grow savedLocations unbounded.
      var existing = savedLocations[idx]
      existing.name = name
      existing.latitude = targetLat
      existing.longitude = targetLon
      existing.isCurrent = true
      savedLocations[idx] = existing
      // Its old-coordinate snapshot is stale; the id is unchanged so the next
      // refresh overwrites the widget snapshot in place.
      if currentLocation?.id == autoID {
        currentLocation = existing
      }
    } else {
      let newCurrent = SavedLocation(
        name: name, latitude: targetLat, longitude: targetLon, isCurrent: true)
      savedLocations.insert(newCurrent, at: 0)
      deviceLocationEntryID = newCurrent.id
    }
    saveLocations()
  }

  func selectLocation(_ location: SavedLocation) {
    isShowingDefaultLocationFallback = false
    currentLocation = location
    if currentWeather?.location.id != location.id {
      isLoadingWeather = true
      weatherError = nil
    }
    if loadPersistedState { Task { await refreshWeather() } }
  }

  private enum WeatherFetchResult {
    case success(DayCastWeather)
    case failure(Error)
    case timedOut
    case cancelled
  }

  /// Caps slow Open-Meteo responses so cold launch doesn't sit on skeleton shimmer indefinitely.
  private func fetchPrimaryWeather(for location: SavedLocation, units: TemperatureUnit) async -> WeatherFetchResult {
    await raceWeatherFetch(timeoutNanoseconds: 8_000_000_000) {
      do {
        let data: DayCastWeather
        if let fetch = self.fetchers.forecast {
          data = try await fetch(location, units)
        } else {
          data = try await self.openMeteo.fetchForecast(for: location, units: units)
        }
        return .success(data)
      } catch {
        if OpenMeteoService.isNonUserFacing(error) {
          return .cancelled
        }
        return .failure(error)
      }
    }
  }

  /// Races a weather fetch against a timeout, preferring a completed fetch over timeout
  /// when both finish in the same window (avoids false timeouts from dequeue order).
  private func raceWeatherFetch(
    timeoutNanoseconds: UInt64,
    operation: @escaping @MainActor () async -> WeatherFetchResult
  ) async -> WeatherFetchResult {
    await withTaskGroup(of: WeatherFetchResult.self) { group in
      group.addTask { @MainActor in
        await operation()
      }
      group.addTask {
        try? await Task.sleep(nanoseconds: timeoutNanoseconds)
        return .timedOut
      }

      var fetchOutcome: WeatherFetchResult?
      var sawTimeout = false

      for await value in group {
        switch value {
        case .success, .failure:
          fetchOutcome = value
          group.cancelAll()
        case .cancelled:
          // Timeout races cancel in-flight URLSession work. That is not a
          // user-facing failure — keep a real success/failure if one landed.
          // If the 8s deadline already fired, keep `.timedOut` (not cancelled).
          if fetchOutcome == nil, !sawTimeout {
            fetchOutcome = .cancelled
          }
          group.cancelAll()
        case .timedOut:
          // Hard deadline: stop waiting on a slow fetch, but still drain a
          // success/failure that may already be queued behind this timeout.
          sawTimeout = true
          group.cancelAll()
        }
      }

      return fetchOutcome ?? (sawTimeout ? .timedOut : .cancelled)
    }
  }

  /// Open-Meteo only for hero numbers. Last-good for this city if OM fails.
  /// NWS stays additive (alerts / station obs) — never mapped into `DayCastWeather`.
  private enum ForecastResolution {
    case fetched(DayCastWeather)
    case lastGood(DayCastWeather, Error)
    case failed(Error)
  }

  private func resolveForecast(for location: SavedLocation, units: TemperatureUnit) async -> ForecastResolution {
    switch await fetchPrimaryWeather(for: location, units: units) {
    case .success(let forecast):
      return .fetched(forecast)
    case .timedOut:
      if let lastGood = Self.lastGoodOpenMeteo(currentWeather, for: location, units: units) {
        return .lastGood(lastGood, URLError(.timedOut))
      }
      return .failed(URLError(.timedOut))
    case .cancelled:
      if let lastGood = Self.lastGoodOpenMeteo(currentWeather, for: location, units: units) {
        return .lastGood(lastGood, URLError(.cancelled))
      }
      return .failed(URLError(.cancelled))
    case .failure(let error):
      if let lastGood = Self.lastGoodOpenMeteo(currentWeather, for: location, units: units) {
        return .lastGood(lastGood, error)
      }
      return .failed(error)
    }
  }

  /// NWS / OWM / morning brief. Started once from `refreshWeather()` — callers
  /// must not also kick `refreshAlerts()` unless they need `force: true`.
  private func refreshAdditiveSources() async {
    async let alerts = refreshAlerts()
    async let nws = refreshNWSObservation()
    async let owm = refreshOpenWeatherMap()
    async let brief: () = MorningBriefGenerator.generateIfStale(weatherStore: self)
    _ = await (alerts, nws, owm, brief)
  }

  @MainActor
  private func kickRefsAgreement(
    for location: SavedLocation,
    timeZone: TimeZone,
    selection: RequestSelection
  ) {
    Task {
      guard self.requestSelection == selection else { return }
      await RefsAgreementStore.shared.refresh(for: location, timeZone: timeZone)
    }
  }

  @MainActor
  func refreshWeather() async {
    Task { await ForecastEraNotice.refreshRemote() }
    guard let loc = currentLocation else { return }
    let selection = requestSelection
    let requestID = UUID()
    forecastRequestID = requestID
    let units = selection.units
    isLoadingWeather = displayedWeather == nil
    weatherError = nil

    if loadPersistedState {
      Task {
        guard self.requestSelection == selection else { return }
        await self.refreshAdditiveSources()
      }
    }

    let resolution = await resolveForecast(for: loc, units: units)
    guard requestSelection == selection, forecastRequestID == requestID else { return }
    defer { isLoadingWeather = false }

    switch resolution {
    case .fetched(let data):
      guard let matching = Self.weatherMatchingSelection(data, location: loc, units: units) else {
        weatherError = "Weather data could not be loaded. Tap RETRY."
        return
      }
      currentWeather = matching
      syncScoreSurfacesFromCurrentWeather()
      kickRefsAgreement(for: loc, timeZone: matching.locationTimeZone, selection: selection)
      if loadPersistedState, rainAlertsEnabled {
        Task {
          guard self.requestSelection == selection else { return }
          await RainAlertService.checkAndNotify(weather: matching, units: units)
        }
      }
    case .lastGood(let data, let error):
      guard let matching = Self.weatherMatchingSelection(data, location: loc, units: units) else {
        weatherError = "Weather data could not be loaded. Tap RETRY."
        return
      }
      currentWeather = matching
      syncScoreSurfacesFromCurrentWeather()
      kickRefsAgreement(for: loc, timeZone: matching.locationTimeZone, selection: selection)
      weatherError = OpenMeteoService.weatherBannerMessage(
        for: error, isOffline: isOffline, hasLastGood: true)
    case .failed(let error):
      if displayedWeather == nil {
        weatherError = OpenMeteoService.weatherBannerMessage(
          for: error, isOffline: isOffline, hasLastGood: false)
      }
    }
  }

  /// Select `location` then run the single refresh path (weather + additives once).
  @MainActor
  func refreshWeather(for location: SavedLocation) async {
    currentLocation = location
    await refreshWeather()
  }

  /// Explicitly updates (or creates) the "Current Location" entry using the device's
  /// GPS, marks it isCurrent=true, makes it the active currentLocation, and
  /// refreshes Open-Meteo weather + NWS alerts + nearest station observation for it.
  ///
  /// This is the only path that triggers a fresh device location request.
  /// Called from UI buttons ("Use my position"), first Allow auto-acquire, and
  /// Storm Spotter flows when they want the most accurate "my location" data.
  @MainActor
  func useCurrentDeviceLocation() async {
    markLocationPermissionRequested()
    let status = locationService.authorizationStatus
    if status == .denied || status == .restricted {
      weatherError =
        isOffline
        ? "No internet connection. Check your Wi-Fi or cellular and tap RETRY."
        : "Location access was denied. Enable it in Settings to use your current position for weather and insights."
      return
    }

    hasAttemptedDeviceLocation = true
    UserDefaults.standard.set(true, forKey: hasAttemptedDeviceLocationKey)
    // Skeleton only when there is no city on screen — don't cover last-good weather.
    if displayedWeather == nil {
      isAcquiringDeviceLocation = true
    }
    defer { isAcquiringDeviceLocation = false }

    locationService.requestLocationPermission()

    do {
      let clLoc = try await locationService.requestLocation()
      let name = await locationService.reverseGeocode(clLoc) ?? "Current Location"

      updateCurrentDeviceLocationEntry(using: clLoc, name: name)

      // Set currentLocation to the (now unique) isCurrent entry, or fall back
      currentLocation = savedLocations.first(where: { $0.isCurrent }) ?? savedLocations.first
      isShowingDefaultLocationFallback = false
      await refreshWeather()

      lastSignificantRefreshDate = Date()  // mark fresh so a near-term sig delivery doesn't re-fetch
    } catch {
      if OpenMeteoService.isNonUserFacing(error) {
        await fallbackToDefaultLocationWeather()
        if currentWeather != nil {
          weatherError = Self.gpsFallbackHonestyMessage
        }
        return
      }
      let locError =
        isOffline
        ? "No internet connection. Check your Wi-Fi or cellular and tap RETRY."
        : "Could not get your location: \(OpenMeteoService.userFriendlyMessage(for: error))"
      weatherError = locError
      // Recovery so the user isn't stuck on NO SIGNAL — but never as Near Me.
      await fallbackToDefaultLocationWeather()
      if currentWeather != nil {
        weatherError = Self.gpsFallbackHonestyMessage
      } else {
        weatherError = locError
      }
    }
  }

  /// Ensures we have a usable default location (Olive Branch, MS) set as currentLocation
  /// and loads its weather forecast. Used as recovery when GPS "use my position" fails
  /// so the user isn't left stuck in NO SIGNAL. Never marks the default `isCurrent`.
  @MainActor
  func fallbackToDefaultLocationWeather() async {
    let applied = Self.applyingDefaultOliveBranchFallback(to: savedLocations)
    savedLocations = applied.saved
    currentLocation = applied.location
    isShowingDefaultLocationFallback = true
    saveLocations()

    // Always (re)load the weather for it. This is what transitions out of NO SIGNAL
    // once currentWeather becomes non-nil.
    await refreshWeather()

    // Retry once on transient server/timeout errors for default (common in simulator; 502s, timeouts etc.)
    if let err = weatherError,
      err.contains("timed out") || err.contains("timeout") || err.contains("timedOut")
        || err.contains("unavailable") || err.contains("server error")
        || err.contains("Bad Gateway")
        || err.contains("502")
    {
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      weatherError = nil
      isLoadingWeather = true  // ensure loading state for UI
      await refreshWeather()
    }
  }

  /// First-run default: only Olive Branch, never a GPS pin.
  nonisolated static func isDefaultOliveBranch(_ location: SavedLocation) -> Bool {
    let olive = SavedLocation.oliveBranch
    return abs(location.latitude - olive.latitude) < 0.01
      && abs(location.longitude - olive.longitude) < 0.01
  }

  nonisolated static func isFirstRunDefaultLocations(_ saved: [SavedLocation]) -> Bool {
    saved.allSatisfy { !$0.isCurrent }
      && (saved.isEmpty
        || (saved.count == 1 && isDefaultOliveBranch(saved[0])))
  }

  nonisolated static func shouldSkipPlaceholderWeather(
    hasAttemptedDeviceLocation: Bool,
    savedLocations: [SavedLocation]
  ) -> Bool {
    !hasAttemptedDeviceLocation && isFirstRunDefaultLocations(savedLocations)
  }

  nonisolated static func shouldAutoAcquireDeviceLocation(
    hasAttempted: Bool,
    isAuthorized: Bool,
    savedLocations: [SavedLocation]
  ) -> Bool {
    guard isAuthorized, !hasAttempted else { return false }
    return isFirstRunDefaultLocations(savedLocations)
  }

  /// GPS-fail recovery: Olive Branch as a named city, never `isCurrent` / Near Me.
  nonisolated static func applyingDefaultOliveBranchFallback(to saved: [SavedLocation]) -> (
    location: SavedLocation, saved: [SavedLocation]
  ) {
    var next = saved
    if let idx = next.firstIndex(where: { isDefaultOliveBranch($0) }) {
      var loc = next[idx]
      loc.isCurrent = false
      next[idx] = loc
      return (loc, next)
    }
    let def = SavedLocation.oliveBranch
    next.append(def)
    return (def, next)
  }

  /// Sync: flip the waiting flag before the async locate so Today cannot flash Olive Branch.
  func noteAuthorizationMayNeedDeviceLocation() {
    if Self.shouldAutoAcquireDeviceLocation(
      hasAttempted: hasAttemptedDeviceLocation,
      isAuthorized: isLocationAuthorized,
      savedLocations: savedLocations)
    {
      isAcquiringDeviceLocation = true
    }
  }

  /// After Allow (or Settings enable): one GPS attempt, then initial weather if needed.
  func handleLocationAuthorizationChange() async {
    noteAuthorizationMayNeedDeviceLocation()
    if Self.shouldAutoAcquireDeviceLocation(
      hasAttempted: hasAttemptedDeviceLocation,
      isAuthorized: isLocationAuthorized,
      savedLocations: savedLocations)
    {
      await acquireDeviceLocationIfNeeded()
      if !hasCompletedInitialLoad {
        hasCompletedInitialLoad = true
        lastSignificantRefreshDate = Date()
      }
      return
    }
    if !hasCompletedInitialLoad {
      await performInitialLoadIfNeeded()
    }
  }

  func acquireDeviceLocationIfNeeded() async {
    if let existing = deviceLocationAcquireTask {
      await existing.value
      return
    }
    guard
      Self.shouldAutoAcquireDeviceLocation(
        hasAttempted: hasAttemptedDeviceLocation,
        isAuthorized: isLocationAuthorized,
        savedLocations: savedLocations)
    else { return }

    isAcquiringDeviceLocation = true
    let task = Task<Void, Never> { @MainActor in
      defer {
        self.isAcquiringDeviceLocation = false
        self.deviceLocationAcquireTask = nil
      }
      await self.useCurrentDeviceLocation()
    }
    deviceLocationAcquireTask = task
    await task.value
  }

  // MARK: - NWS Alerts + Observations (hybrid, additive to Open-Meteo)

  @MainActor
  func refreshAlerts(force: Bool = false) async {
    guard let loc = currentLocation else { return }
    let selection = requestSelection
    let requestID = UUID()
    alertsRequestID = requestID

    // 5-minute (300s) in-memory cache per location (per spec: 5-10 min)
    let alertsCacheFresh =
      !force
      && lastAlertsFetch.map { Date().timeIntervalSince($0) < 300 } == true
      && alertsForLocation == loc.id

    if !alertsCacheFresh {
      do {
        let alerts = try await nwsService.fetchActiveAlerts(for: loc)
        guard requestSelection == selection, alertsRequestID == requestID else { return }
        activeAlerts = alerts
        alertHistory = AlertHistoryStore.merge(
          fetched: alerts,
          into: AlertHistoryStore.loadHistory(for: loc.id)
        )
        AlertHistoryStore.saveHistory(alertHistory, for: loc.id)
        lastAlertsFetch = Date()
        alertsForLocation = loc.id
        alertsAttemptedForLocation = loc.id
        lastAlertsFetchSucceeded = true
        persistWidgetAlertSummary(for: loc, alerts: alerts)
        syncScoreSurfacesFromCurrentWeather()
        await AlertNotificationService.shared.notifyIfNeeded(
          for: alerts,
          enabled: alertNotificationsEnabled
        )
      } catch is CancellationError {
        // foreground-alerts fetch cancelled (log removed)
        return
      } catch {
        guard requestSelection == selection, alertsRequestID == requestID else { return }
        // Non-fatal: retain last-known active alerts so offline UI stays accurate.
        // Only a successful fetch with an empty list authoritatively clears activeAlerts.
        alertsAttemptedForLocation = loc.id
        lastAlertsFetchSucceeded = false
        // foreground-alerts fetch failed (log removed for release)
      }
    }

    guard requestSelection == selection, alertsRequestID == requestID else { return }

    // Always kick severe refresh (its own TTL / generation guard). Pass CAP alerts when
    // they belong to this location so Storm Spotter never loses watches/warnings.
    let alertsForSevere: [NWSAlert]? =
      (alertsForLocation == loc.id) ? activeAlerts : nil
    Task {
      guard self.requestSelection == selection else { return }
      await SevereWeatherStore.shared.refresh(
        for: loc, force: force, alerts: alertsForSevere)
    }
    Task {
      guard self.requestSelection == selection else { return }
      await LocalBriefingStore.shared.refresh(for: loc, force: force)
    }
    Task {
      guard self.requestSelection == selection else { return }
      await ShortTermPrecipStore.shared.refresh(for: loc, force: force)
    }
    Task {
      guard self.requestSelection == selection else { return }
      await EnsembleAgreementStore.shared.refresh(for: loc, force: force)
    }
    // Fire data is independent — never await on the weather/alerts path.
    Task {
      guard self.requestSelection == selection else { return }
      await FireStore.shared.refreshNow(around: loc.coordinate, force: force)
      if fireProximityNotificationsEnabled {
        await FireNotificationService.notifyIfNeeded(
          snapshot: FireStore.shared.snapshot,
          origin: loc.coordinate,
          enabled: true,
          radiusMiles: fireProximityRadiusMiles
        )
      }
    }
  }

  /// Non-expired alerts for UI display. Falls back to persisted history only when the last
  /// fetch failed (offline); returns [] after a successful fetch that found no active alerts.
  /// Alerts are only valid for the location they were fetched for — after a location switch
  /// whose fetch failed, showing the previous city's warnings would be a wrong-city alert.
  var displayableActiveAlerts: [NWSAlert] {
    guard alertsForLocation == currentLocation?.id else { return [] }
    let fromActive = activeAlerts.filter { !$0.isExpired }
    if !fromActive.isEmpty { return fromActive }
    guard !lastAlertsFetchSucceeded else { return [] }
    return alertHistory.filter { !$0.isExpired }
  }

  /// One card per overlapping NWS event. Radar polygons still use `displayableActiveAlerts`.
  var displayableGroupedAlerts: [NWSAlert] {
    NWSAlertGrouping.representatives(from: displayableActiveAlerts)
  }

  /// Soft budget for BGAppRefresh / silent-push alert work (leave headroom under iOS ~30s limit).
  private static let backgroundAlertBudgetSeconds: CFAbsoluteTime = 20

  /// Background entry point for BGAppRefreshTask — uses persisted saved locations.
  ///
  /// Keeps work lightweight: NWS alerts + local notifications + optional rain check.
  /// Never calls Grok (morning brief) here — that belongs on foreground refresh only.
  ///
  /// Covers NWS alert polling, rain Minutecast checks, fire proximity, and Live Activity
  /// weather sync so Lock Screen content does not go stale solely from being backgrounded.
  ///
  /// v1 limitation: only the current/preferred location is checked (isCurrent preferred, else first
  /// saved). Multi-location background polling can be added later if user demand warrants it.
  @MainActor
  @discardableResult
  func performBackgroundRefresh(taskStart: CFAbsoluteTime? = nil) async -> Bool {
    let selection = requestSelection
    let alertRequestID = alertsRequestID
    let needsAlerts = alertNotificationsEnabled
    let needsRain = rainAlertsEnabled
    let needsFire = fireProximityNotificationsEnabled
    let needsLiveActivity =
      liveActivityEnabled
      && EntitlementChecker.canUseLiveActivity(subscription: SubscriptionManager.shared)

    guard needsAlerts || needsRain || needsLiveActivity || needsFire else {
      return true
    }
    if Self.isBackgroundBudgetExhausted(taskStart) { return false }

    let locations = loadLocationsForBackgroundCheck()
    guard let loc = locations.first else {
      return true
    }

    var alertOK = true
    // Fetch when alert pushes *or* Live Activity needs severe-variant content.
    if needsAlerts || needsLiveActivity {
      do {
        let alerts = try await nwsService.fetchActiveAlerts(for: loc, timeout: 8)
        guard requestSelection == selection, alertsRequestID == alertRequestID else { return false }
        if Self.isBackgroundBudgetExhausted(taskStart) { return false }

        if Self.sameWeatherLocation(loc, currentLocation) {
          activeAlerts = alerts
          lastAlertsFetch = Date()
          alertsForLocation = loc.id
          alertsAttemptedForLocation = loc.id
          lastAlertsFetchSucceeded = true
        }
        let merged = AlertHistoryStore.merge(
          fetched: alerts,
          into: AlertHistoryStore.loadHistory(for: loc.id)
        )
        AlertHistoryStore.saveHistory(merged, for: loc.id)
        if Self.sameWeatherLocation(loc, currentLocation) {
          alertHistory = merged
        }
        persistWidgetAlertSummary(for: loc, alerts: alerts)

        await AlertNotificationService.shared.notifyIfNeeded(
          for: alerts,
          enabled: alertNotificationsEnabled,
          taskStart: taskStart
        )
      } catch is CancellationError {
        return false
      } catch {
        guard requestSelection == selection, alertsRequestID == alertRequestID else { return false }
        if Self.sameWeatherLocation(loc, currentLocation) {
          alertsAttemptedForLocation = loc.id
          lastAlertsFetchSucceeded = false
        }
        alertOK = false
      }
    }

    guard requestSelection == selection else { return false }

    if needsFire, !Self.isBackgroundBudgetExhausted(taskStart) {
      await FireStore.shared.refreshNow(around: loc.coordinate, force: false)
      if !Self.isBackgroundBudgetExhausted(taskStart) {
        await FireNotificationService.notifyIfNeeded(
          snapshot: FireStore.shared.snapshot,
          origin: loc.coordinate,
          enabled: true,
          radiusMiles: fireProximityRadiusMiles,
          taskStart: taskStart
        )
      }
    }

    guard requestSelection == selection else { return false }

    if needsLiveActivity || needsAlerts || needsRain,
      !Self.isBackgroundBudgetExhausted(taskStart)
    {
      // Fetch without calling refreshWeather(for:), which would overwrite currentLocation
      // and yank a user off a manually selected city after BGAppRefresh / silent push.
      let foregroundRequestID = forecastRequestID
      guard let weather = await fetchWeatherWithoutSelecting(location: loc) else {
        return alertOK
      }
      if Self.isBackgroundBudgetExhausted(taskStart) { return alertOK }

      if Self.sameWeatherLocation(loc, currentLocation), foregroundRequestID == forecastRequestID {
        currentWeather = weather
        syncScoreSurfacesFromCurrentWeather()
        if needsRain {
          await RainAlertService.checkAndNotify(
            weather: weather, units: temperatureUnit, taskStart: taskStart)
        }
      } else if !Self.sameWeatherLocation(loc, currentLocation), needsLiveActivity || needsRain {
        // Keep the selected-city UI intact; still refresh LA + widgets for the BG target
        // (usually the device "Current Location" entry).
        publishBackgroundWeatherSurfaces(weather: weather, locationName: loc.name)
        if needsRain {
          await RainAlertService.checkAndNotify(
            weather: weather, units: temperatureUnit, taskStart: taskStart)
        }
      }
    }

    return alertOK
  }

  /// Primary/NWS weather fetch that never mutates `currentLocation` or loading UI.
  @MainActor
  private func fetchWeatherWithoutSelecting(location: SavedLocation) async -> DayCastWeather? {
    let selection = requestSelection
    let result = await resolveForecast(for: location, units: selection.units)
    guard requestSelection == selection else { return nil }
    switch result {
    case .fetched(let weather):
      return weather
    case .lastGood(let weather, _):
      return weather
    case .failed:
      return nil
    }
  }

  /// Last-good Open-Meteo (or previously installed forecast) for this location only.
  /// Never reuse another city's numbers as a fallback.
  nonisolated static func lastGoodOpenMeteo(
    _ weather: DayCastWeather?, for location: SavedLocation, units: TemperatureUnit? = nil
  ) -> DayCastWeather? {
    weatherMatchingSelection(weather, location: location, units: units)
  }

  /// SavedLocation equality compares only IDs; GPS updates can move the same saved entry.
  nonisolated static func sameWeatherLocation(_ lhs: SavedLocation?, _ rhs: SavedLocation?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): return true
    case (let lhs?, let rhs?):
      return lhs.id == rhs.id && lhs.latitude == rhs.latitude && lhs.longitude == rhs.longitude
        && lhs.name == rhs.name
    default: return false
    }
  }

  /// Hero/Forecast weather must match the selected city. A location-only mismatch
  /// is treated as "not ready" rather than showing the previous city's numbers.
  nonisolated static func weatherMatchingSelection(
    _ weather: DayCastWeather?, location: SavedLocation?, units: TemperatureUnit? = nil
  ) -> DayCastWeather? {
    guard let weather else { return nil }
    if let units, weather.temperatureUnitRawValue != units.rawValue { return nil }
    guard let location else { return weather }
    return sameWeatherLocation(weather.location, location) ? weather : nil
  }

  /// Updates widgets + Live Activity from a background fetch without changing the selected city.
  @MainActor
  private func publishBackgroundWeatherSurfaces(weather: DayCastWeather, locationName: String) {
    let score = DayCastScoreCalculator.score(
      for: weather, alerts: activeAlerts, units: temperatureUnit)
    let minutecast = MinutecastEngine.summary(
      from: weather.minutely15, units: temperatureUnit)
    persistWidgetSnapshot(
      from: weather,
      score: score,
      minutecast: minutecast
    )
    guard liveActivityEnabled,
      EntitlementChecker.canUseLiveActivity(subscription: SubscriptionManager.shared)
    else { return }
    WeatherLiveActivityManager.sync(
      weather: weather,
      score: score,
      minutecast: minutecast,
      locationName: locationName,
      temperatureText: formatTemperatureShort(weather.currentTemp),
      enabled: true,
      alerts: activeAlerts
    )
  }

  private static func isBackgroundBudgetExhausted(_ taskStart: CFAbsoluteTime?) -> Bool {
    guard let taskStart else { return false }
    return CFAbsoluteTimeGetCurrent() - taskStart >= backgroundAlertBudgetSeconds
  }

  /// Schedules BG refresh for alerts, rain, fire, and/or Live Activity. Does not ask for
  /// notification permission: that waits for a moment that shows its value
  /// (`offerAlertNotificationPermissionOnce`, or a Settings toggle).
  @MainActor
  func scheduleBackgroundAlertRefreshIfEnabled() async {
    BackgroundAlertRefreshService.scheduleAlertRefreshTask()
  }

  nonisolated static let notificationPromptOfferedKey = "daycast_notification_prompt_offered"

  /// True once, the first time it is asked. Marks the offer as used.
  nonisolated static func claimNotificationPromptOffer(
    defaults: UserDefaults = .standard
  ) -> Bool {
    guard !defaults.bool(forKey: notificationPromptOfferedKey) else { return false }
    defaults.set(true, forKey: notificationPromptOfferedKey)
    return true
  }

  /// Travel weather preference with the fresh-install default of off.
  nonisolated static func persistedSignificantLocationUpdatesEnabled(
    defaults: UserDefaults = .standard
  ) -> Bool {
    defaults.object(forKey: significantLocationUpdatesEnabledKey) as? Bool ?? false
  }

  /// Ask for notifications the first time the user opens an alert, when the value is clear.
  @MainActor
  func offerAlertNotificationPermissionOnce() async {
    guard alertNotificationsEnabled || rainAlertsEnabled || fireProximityNotificationsEnabled
    else { return }
    guard Self.claimNotificationPromptOffer() else { return }
    await requestAlertNotificationPermissionIfNeeded()
  }

  @MainActor
  func requestAlertNotificationPermissionIfNeeded() async {
    await refreshAlertNotificationAuthorizationStatus()
    if alertNotificationAuthorizationStatus == .notDetermined {
      let granted = await AlertNotificationService.shared.requestAuthorization()
      alertNotificationAuthorizationStatus = AlertNotificationService.shared.authorizationStatus
      // The toggle's own sync can run while the prompt is up and see no permission.
      if granted { PushRegistrationService.shared.scheduleSync() }
    }
  }

  @MainActor
  func refreshAlertNotificationAuthorizationStatus() async {
    await AlertNotificationService.shared.refreshAuthorizationStatus()
    alertNotificationAuthorizationStatus = AlertNotificationService.shared.authorizationStatus
  }

  private func loadLocationsForBackgroundCheck() -> [SavedLocation] {
    let persisted = WidgetDataStore.loadLocationsPreferringAppGroup() ?? savedLocations
    guard !persisted.isEmpty else { return [] }
    if let current = persisted.first(where: { $0.isCurrent }) {
      return [current]
    }
    return [persisted[0]]
  }

  @MainActor
  func refreshNWSObservation() async {
    guard let loc = currentLocation else { return }
    let selection = requestSelection
    let requestID = UUID()
    observationRequestID = requestID

    // 5-minute (300s) in-memory cache per location (same as alerts)
    if let last = lastObservationFetch,
      let cachedLocId = observationForLocation,
      cachedLocId == loc.id,
      Date().timeIntervalSince(last) < 300
    {
      return
    }

    do {
      let obs: NWSObservation?
      if let fetch = fetchers.observation {
        obs = try await fetch(loc)
      } else {
        obs = try await nwsService.fetchLatestObservation(for: loc)
      }
      guard requestSelection == selection, observationRequestID == requestID else { return }
      currentNWSObservation = obs
      lastObservationFetch = Date()
      observationForLocation = loc.id
    } catch {
      guard requestSelection == selection, observationRequestID == requestID else { return }
      // Non-fatal: NWS is secondary data. Silently nil so UI/prompts see no observation.
      // NWS observation fetch failed (non-fatal, log removed for release)
      currentNWSObservation = nil
    }
  }

  @MainActor
  func refreshOpenWeatherMap() async {
    guard let loc = currentLocation else { return }
    guard fetchers.openWeatherMap != nil || OpenWeatherMapRadarService.apiKeyConfigured else { return }
    let selection = requestSelection
    let requestID = UUID()
    openWeatherMapRequestID = requestID

    if let last = lastOpenWeatherMapFetch,
      let cachedLocId = openWeatherMapForLocation,
      cachedLocId == loc.id,
      Date().timeIntervalSince(last) < 300
    {
      return
    }

    do {
      let current: OpenWeatherMapCurrentWeather
      let forecast: OpenWeatherMapForecast
      if let fetch = fetchers.openWeatherMap {
        (current, forecast) = try await fetch(loc)
      } else {
        (current, forecast) = try await openWeatherMapService.fetchHybrid(for: loc)
      }
      guard requestSelection == selection, openWeatherMapRequestID == requestID else { return }
      currentOpenWeatherMapWeather = current
      openWeatherMapForecast = forecast
      lastOpenWeatherMapFetch = Date()
      openWeatherMapForLocation = loc.id
    } catch {
      guard requestSelection == selection, openWeatherMapRequestID == requestID else { return }
      // Non-fatal: preserve last-known-good hybrid data on failure.
    }
  }

  func addLocation(_ location: SavedLocation) -> Bool {
    guard
      EntitlementChecker.canAddLocation(
        locations: savedLocations, subscription: SubscriptionManager.shared)
    else {
      return false
    }
    guard
      !savedLocations.contains(where: {
        abs($0.latitude - location.latitude) < 0.01 && abs($0.longitude - location.longitude) < 0.01
      })
    else { return true }
    savedLocations.append(location)
    // Undo must not restore a city on top of a new one (and past the free limit).
    recentlyRemovedLocation = nil
    saveLocations()
    return true
  }

  struct RemovedLocation: Equatable {
    let location: SavedLocation
    let index: Int
    let wasCurrent: Bool
  }

  /// Last city the user deleted from Locations, kept so the screen can offer Undo.
  private(set) var recentlyRemovedLocation: RemovedLocation?

  /// User-initiated delete. Same as `removeLocation`, but remembers the city for Undo.
  func removeLocationWithUndo(_ location: SavedLocation) {
    guard let index = savedLocations.firstIndex(where: { $0.id == location.id }) else { return }
    let wasCurrent = currentLocation?.id == location.id
    removeLocation(location)
    recentlyRemovedLocation = RemovedLocation(
      location: location, index: index, wasCurrent: wasCurrent)
  }

  /// Puts the last deleted city back where it was, and re-selects it if it was showing.
  func undoRemoveLocation() {
    guard let removed = recentlyRemovedLocation else { return }
    recentlyRemovedLocation = nil
    guard !savedLocations.contains(where: { $0.id == removed.location.id }) else { return }
    savedLocations.insert(removed.location, at: min(removed.index, savedLocations.count))
    saveLocations()
    if removed.wasCurrent {
      selectLocation(removed.location)
    }
    WidgetTimelineReloader.requestReload()
  }

  func dismissRemovedLocationUndo() {
    recentlyRemovedLocation = nil
  }

  func removeLocation(_ location: SavedLocation) {
    savedLocations.removeAll { $0.id == location.id }
    if currentLocation?.id == location.id {
      currentLocation = savedLocations.first
      if loadPersistedState { Task { await refreshWeather() } }
    }
    WidgetDataStore.removeData(for: location.id)
    saveLocations()
    WidgetTimelineReloader.requestReload()
  }

  /// Saves the developer API key using the secure GrokAPIConfiguration (Keychain-backed).
  func saveXAIApiKey(_ key: String) {
    do {
      try grokConfig.saveDeveloperKey(key)
    } catch {
      // During development only — log for debugging
      // Failed to save Grok key securely (log removed)
      // For embedded developer key builds, we don't fall back to the old path
    }
  }

  /// Removes the Keychain developer key so an embedded TestFlight key (if any) can take over.
  func clearXAIApiKey() {
    try? grokConfig.clearDeveloperKey()
  }

  /// Clears in-memory weather and App Group widget cache for the active location.
  @MainActor
  func clearLocalWeatherCache() {
    weatherError = nil
    if let loc = currentLocation {
      WidgetDataStore.removeData(for: loc.id)
    }
    currentWeather = nil
    lastAlertsFetch = nil
    lastAlertsFetchSucceeded = false
    alertsAttemptedForLocation = nil
    WeatherLiveActivityManager.end()
    WidgetTimelineReloader.requestReload()
  }

}
