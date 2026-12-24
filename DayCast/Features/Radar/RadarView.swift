import CoreLocation
import SwiftUI

struct RadarView: View {
  @Environment(WeatherStore.self) private var store
  @Environment(FireStore.self) private var fireStore
  @Environment(LightningStore.self) private var lightningStore
  @Environment(ShortTermPrecipStore.self) private var shortTermStore
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var radarOpacity: Double = RadarPreferences.radarOpacity
  @State private var radarChromeWidth: CGFloat = 0
  @State private var radarState = RadarState()
  @State private var winterZoneStore = RadarWinterZoneStore()
  @State private var recenterDefaultTrigger: UUID?
  @State private var recenterUserCoordinate: CLLocationCoordinate2D?
  @State private var chaseDecluttered = RadarPreferences.chaseDecluttered
  @State private var showDisplayOptions = false
  @State private var controlPanelHeight: CGFloat = 156
  @State private var selectedStormID: String?
  /// Measured width of the right-side layer rail, so the storm card can clear it.
  @State private var layerRailWidth: CGFloat = 0
  private let stormStore = StormCellStore.shared

  /// Camera / tile center follows the selected weather location (not device GPS).
  private var selectedMapCenter: CLLocationCoordinate2D {
    store.currentLocation?.coordinate ?? SavedLocation.oliveBranch.coordinate
  }

  /// On-map dBZ key follows the paint: National floors at 15 green; Site N0B at 25.
  private var showsReflectivityColorbar: Bool {
    radarState.showRadarOverlay && !radarState.selectedProduct.isVelocityProduct
  }

  private var colorbarKeysClearAir: Bool {
    radarState.selectedProduct.isSiteProduct && !radarState.showsFuture
  }

  /// Lightning is Live-only observed CG. Hidden in 12-hr.
  private var showsLightningOverlay: Bool {
    radarState.showLightningLayer && !radarState.showsFuture && !lightningStore.isLayerUnavailable
  }

  /// Storm tracks are National Live only.
  private var showsStormCells: Bool {
    StormCellStore.isActive(
      onRadarTab: store.selectedTab == .radar,
      overlayOn: radarState.showRadarOverlay,
      isSiteProduct: radarState.selectedProduct.isSiteProduct,
      showsFuture: radarState.showsFuture
    )
  }

  private var stormCells: [StormCell] { showsStormCells ? stormStore.cells : [] }

  private var selectedStorm: StormCell? {
    stormCells.first { $0.id == selectedStormID }
  }

  private var stormCityName: String {
    ChaseRadarHUDLogic.hudCityLine(locationName: store.currentLocation?.name)
  }

  /// Combined so tab-open and location-id changes share one `handleLiveOpen`.
  private var radarOpenTaskID: String {
    "\(store.selectedTab.rawValue)-\(store.currentLocation?.id.uuidString ?? "none")"
  }

  private var radarDataUnavailable: Bool {
    store.selectedTab == .radar
      && RadarChromeCopy.showsUnavailableOverlay(
        hasContent: radarState.showContent,
        isLoading: radarState.isLoading,
        hasCompletedLoadAttempt: radarState.hasCompletedLoadAttempt
      )
  }

  private var radarControlsInteractive: Bool {
    RadarChromeCopy.controlsInteractive(
      hasContent: radarState.showContent,
      isLoading: radarState.isLoading,
      hasCompletedLoadAttempt: radarState.hasCompletedLoadAttempt
    )
  }

  private var radarTakeaway: String? {
    ChaseRadarHUDLogic.takeaway(
      showsFuture: radarState.showsFuture,
      minutecastMessage: radarMinutecastMessage,
      conditionCode: store.displayedWeather?.conditionCode
    )
  }

  private var radarMinutecastMessage: String? {
    guard let weather = store.displayedWeather else { return nil }
    let locID = store.currentLocation?.id.uuidString
    let summary: MinutecastSummary
    if let locID, shortTermStore.context.locationID == locID,
      shortTermStore.context.isUsableHRRR()
    {
      summary =
        shortTermStore.context.summary
        ?? MinutecastEngine.summary(
          from: shortTermStore.context.slots, units: store.temperatureUnit)
    } else {
      summary = MinutecastEngine.summary(
        from: weather.minutely15, units: store.temperatureUnit)
    }
    return summary.message
  }

  var body: some View {
    NavigationStack {
      ZStack {
        radarMapContent
      }
      .navigationTitle("")
      .navigationBarTitleDisplayMode(.inline)
      .preferredColorScheme(.dark)
      .task(id: store.selectedTab == .radar) {
        // Cancelled when the user leaves Radar, so only unbroken time counts.
        guard store.selectedTab == .radar else { return }
        try? await Task.sleep(for: .seconds(AppReviewPrompt.radarDwellSeconds))
        guard !Task.isCancelled else { return }
        AppReviewPrompt.recordRadarDwell()
      }
      .task {
        await store.refreshAlerts()
        fireStore.refresh(around: selectedMapCenter)
        if store.selectedTab == .radar, radarState.showContent {
          radarState.presentLiveNow()
        }
      }
      .task(id: store.displayedWeather?.timezoneIdentifier) {
        radarState.displayTimeZone =
          store.displayedWeather?.locationTimeZone ?? .current
      }
      .task(id: store.currentLocation?.id) {
        fireStore.refresh(around: selectedMapCenter)
      }
      .task(id: winterZoneKey) {
        guard store.selectedTab == .radar else { return }
        await winterZoneStore.refresh(
          for: store.currentLocation, alerts: store.displayableActiveAlerts)
      }
      .task(id: lightningPollKey) {
        if store.selectedTab == .radar, showsLightningOverlay {
          lightningStore.startPolling(around: selectedMapCenter)
        } else {
          lightningStore.stopPolling()
          if store.selectedTab == .radar {
            lightningStore.checkAvailabilityIfNeeded(around: selectedMapCenter)
          }
        }
      }
      .task(id: stormPollKey) {
        #if DEBUG
        if StormCellStore.debugPreviewStormCard {
          store.selectedTab = .radar
          if radarState.selectedProduct.isSiteProduct {
            // Storm tracks only exist on National radar. Switching changes
            // stormPollKey, which restarts this task on National.
            await radarState.setProduct(.reflectivity, userInitiated: true)
            return
          }
          if showsStormCells {
            stormStore.startPolling(around: selectedMapCenter)
            for _ in 0..<20 where stormStore.cells.isEmpty {
              try? await Task.sleep(for: .milliseconds(500))
            }
            let center = selectedMapCenter
            func miles(_ cell: StormCell) -> Double {
              let o = StormGeometry.offset(from: center, to: cell.coordinate)
              return (o.x * o.x + o.y * o.y).squareRoot()
            }
            let nearest = stormStore.cells.min { miles($0) < miles($1) }
            selectedStormID =
              nearest?.id ?? stormStore.debugSeedPreviewCell(near: center)
          }
          return
        }
        #endif
        selectedStormID = nil
        if showsStormCells {
          stormStore.startPolling(around: selectedMapCenter)
        } else {
          stormStore.stopPolling()
        }
      }
      .onChange(of: radarState.showFireLayer) { _, isOn in
        if isOn {
          fireStore.refresh(around: selectedMapCenter, force: false)
        }
      }
      // One open task: tab + location used to each call `handleLiveOpen`,
      // so a single Radar entry double-probed and issued two camera requests.
      .task(id: radarOpenTaskID) {
        let center = selectedMapCenter
        await radarState.updateNearestSite(for: center)
        if store.selectedTab == .radar {
          // Re-entering Radar after a long idle rebuilds stale frames so FUTURE
          // reflects the provider's newest run; a quick switch is a no-op.
          let openFuture = store.consumePendingRadarFuture()
          await radarState.handleLiveOpen(for: center)
          if openFuture {
            radarState.setFutureMode(true)
          } else if radarState.showContent {
            radarState.presentLiveNow()
          }
        } else {
          await radarState.reloadIfStale(for: center)
        }
      }
      .task(id: radarState.transition?.id) {
        await runModeTransitionIfNeeded()
      }
      .onChange(of: store.selectedTab) { _, newTab in
        if newTab != .radar {
          radarState.stop()
          radarState.cancelModeSwitch()
          recenterDefaultTrigger = nil
          recenterUserCoordinate = nil
          lightningStore.stopPolling()
        }
      }
      .onChange(of: radarState.committedIsFuture) { _, _ in
        if radarState.isAnimating {
          radarState.start()
        }
      }
      // Returning from the background is the one way onto Radar that no `.task(id:)`
      // covers — neither the tab nor the location changed — so without this the app
      // resumes animating however old the frames were when it was suspended.
      .onChange(of: scenePhase) { _, newPhase in
        switch newPhase {
        case .active:
          guard store.selectedTab == .radar else { return }
          if showsLightningOverlay {
            lightningStore.startPolling(around: selectedMapCenter)
          } else {
            lightningStore.checkAvailabilityIfNeeded(around: selectedMapCenter)
          }
          if showsStormCells {
            stormStore.startPolling(around: selectedMapCenter)
          }
          Task {
            // reloadIfStale carries its own thresholds, so a brief trip to the app
            // switcher costs nothing while a long absence rebuilds.
            await radarState.reloadIfStale(for: selectedMapCenter)
            if radarState.showContent {
              radarState.presentLiveNow()
            }
          }
        case .background:
          // A non-repeating Timer whose fire date passed during suspension fires
          // immediately on resume; stopping first keeps playback from advancing
          // through stale frames and fetching their tiles before the reload lands.
          radarState.stop()
          lightningStore.stopPolling()
          selectedStormID = nil
          stormStore.stopPolling()
        default:
          break
        }
      }
      .onDisappear {
        radarState.stop()
        radarState.cancelModeSwitch()
        recenterDefaultTrigger = nil
        recenterUserCoordinate = nil
        lightningStore.stopPolling()
        stormStore.stopPolling()
      }
      // Opacity is @State so Mapbox updates live; mirror to prefs so the next
      // launch restores the last slider position (speed/overlay already do this).
      .onChange(of: radarOpacity) { _, newValue in
        RadarPreferences.radarOpacity = newValue
      }
      .onChange(of: chaseDecluttered) { _, newValue in
        RadarPreferences.chaseDecluttered = newValue
      }
    }
  }

  @ViewBuilder
  private var radarMapContent: some View {
    ZStack {
      Group {
        if store.selectedTab == .radar {
          GeometryReader { geo in
            if geo.size.width > 50 && geo.size.height > 50 {
              RadarMapboxRepresentable(
                radarState: radarState,
                opacity: radarOpacity,
                defaultMapCenter: selectedMapCenter,
                recenterDefaultTrigger: recenterDefaultTrigger,
                recenterUserCoordinate: recenterUserCoordinate,
                fireSnapshot: fireStore.snapshot,
                lightningSnapshot: lightningStore.snapshot,
                alerts: store.displayableActiveAlerts,
                winterOutlines: winterZoneStore.outlines,
                stormCells: stormCells,
                selectedStormCellID: selectedStormID,
                onStormCellTap: { selectStorm($0) }
              )
              .frame(width: geo.size.width, height: geo.size.height)
              .ignoresSafeArea(edges: [.top, .bottom])
            } else {
              Color.clear
                .frame(width: geo.size.width, height: geo.size.height)
                .ignoresSafeArea(edges: [.top, .bottom])
            }
          }
        } else {
          Color.clear.ignoresSafeArea(edges: [.top, .bottom])
        }
      }
      .ignoresSafeArea(edges: .bottom)
      .allowsHitTesting(radarControlsInteractive)
      .opacity(radarDataUnavailable ? 0.45 : 1)
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { radarChromeWidth = $0 }
    .overlay(alignment: .top) {
      if store.selectedTab == .radar {
        radarTopChrome
      }
    }
    .overlay(alignment: .topLeading) {
      if store.selectedTab == .radar {
        warningPolygonVoiceOver
        stormCellVoiceOver
      }
    }
    .overlay(alignment: .bottomTrailing) {
      if store.selectedTab == .radar {
        RadarLayerRail(radarState: radarState) {
          showDisplayOptions = true
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { layerRailWidth = $0 }
        .padding(.trailing, DesignTokens.Spacing.space12)
        .padding(
          .bottom,
          RadarMapChromeLayout.fieldOverlayBottomInset(controlPanelHeight: controlPanelHeight)
        )
        .opacity(radarDataUnavailable ? 0.4 : 1)
        .allowsHitTesting(radarControlsInteractive)
        .accessibilityHidden(radarDataUnavailable)
      }
    }
    .overlay(alignment: .bottomLeading) {
      if store.selectedTab == .radar {
        VStack(alignment: .leading, spacing: 6) {
          if showsLightningOverlay, lightningStore.showsQuietAttribution {
            Text(lightningStore.attributionLabel)
              .font(DesignTokens.Typography.micro())
              .foregroundStyle(DesignTokens.Palette.radarTextSecondary)
              .padding(.horizontal, 8)
              .padding(.vertical, 4)
              .background(
                DesignTokens.Palette.cardBackground.opacity(0.94),
                in: Capsule()
              )
              .accessibilityLabel(lightningStore.attributionLabel)
              .allowsHitTesting(false)
          }
          if !winterZoneStore.outlines.isEmpty {
            RadarWinterLegend(entries: RadarWinterZoneOutline.legend(winterZoneStore.outlines))
              .allowsHitTesting(false)
          }
          // The card takes the colorbar's spot; stacked, they run into the top HUD.
          if selectedStorm != nil {
            stormCard
              .padding(
                .trailing,
                RadarMapChromeLayout.stormCardTrailingClearance(railWidth: layerRailWidth)
              )
          } else if showsReflectivityColorbar {
            RadarMapColorbar(keysClearAir: colorbarKeysClearAir)
              .allowsHitTesting(false)
          }
        }
        .padding(.leading, DesignTokens.Spacing.space12)
        .padding(
          .bottom,
          RadarMapChromeLayout.fieldOverlayBottomInset(controlPanelHeight: controlPanelHeight)
        )
      }
    }
    .overlay(alignment: .bottom) {
      WeatherStageSheet.fill
        .frame(height: WeatherStageSheet.tabBarClearance)
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    .overlay(alignment: .bottom) {
      // Keep the panel mounted so sheet @State survives declutter.
      RadarControlPanel(
        radarState: radarState,
        opacity: $radarOpacity,
        isDecluttered: $chaseDecluttered,
        showDisplayOptions: $showDisplayOptions,
        recenterDefaultTrigger: $recenterDefaultTrigger,
        recenterUserCoordinate: $recenterUserCoordinate
      )
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlPanelHeight = $0 }
      .padding(.bottom, WeatherStageSheet.tabBarClearance)
      .opacity(
        RadarChromeVisibility.showsControlSheet(mapOnly: chaseDecluttered) && radarControlsInteractive
          ? 1 : (radarDataUnavailable ? 0.35 : 0)
      )
      .allowsHitTesting(
        RadarChromeVisibility.showsControlSheet(mapOnly: chaseDecluttered)
          && radarControlsInteractive
      )
      .accessibilityHidden(
        !RadarChromeVisibility.showsControlSheet(mapOnly: chaseDecluttered)
          || radarDataUnavailable
      )
    }
    .overlay {
      if radarDataUnavailable {
        ZStack {
          Color.black.opacity(0.42)
            .ignoresSafeArea()
            .allowsHitTesting(true)
          radarUnavailableCard
        }
      }
    }
    .overlay {
      if radarState.showModeSwitchOverlay {
        ZStack {
          Color.black.opacity(0.15)
            .ignoresSafeArea()
          ProgressView()
        }
        .allowsHitTesting(false)
      }
    }
  }

  private var radarTopChromeBudget: RadarTopChromeLayout.Budget {
    RadarTopChromeLayout.budget(
      containerWidth: radarChromeWidth,
      isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
    )
  }

  /// One top bar — chip + HUD — so they cannot independently overlap.
  @ViewBuilder
  private var radarTopChrome: some View {
    let budget = radarTopChromeBudget
    Group {
      if budget.stacksVertically {
        VStack(alignment: .leading, spacing: RadarTopChromeLayout.gap) {
          radarLeadingChrome
            .frame(maxWidth: budget.chipMaxWidth, alignment: .leading)
          chaseRadarHUD
            .frame(maxWidth: budget.hudMaxWidth, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
      } else {
        HStack(alignment: .top, spacing: RadarTopChromeLayout.gap) {
          radarLeadingChrome
            .frame(maxWidth: budget.chipMaxWidth, alignment: .leading)
            .layoutPriority(0)
          Spacer(minLength: 0)
          chaseRadarHUD
            .frame(maxWidth: budget.hudMaxWidth, alignment: .trailing)
            .layoutPriority(1)
        }
      }
    }
    .padding(.horizontal, RadarTopChromeLayout.horizontalInset)
    .safeAreaPadding(.top)
    .padding(.top, 4)
  }

  private var radarLeadingChrome: some View {
    VStack(alignment: .leading, spacing: 8) {
      // Keep offline cue even when decluttered — it's safety-critical chrome.
      if store.isOffline {
        Text("Offline — showing last loaded tiles if available")
          .font(DesignTokens.Typography.micro())
          .foregroundStyle(DesignTokens.Palette.warning)
          .padding(.horizontal, DesignTokens.Spacing.space12)
          .padding(.vertical, 6)
          .background(DesignTokens.Palette.cardBackground.opacity(0.92), in: Capsule())
      }
      radarLocationChip
      stormPill
    }
  }

  private var chaseRadarHUD: some View {
    ChaseRadarHUD(
      radarState: radarState,
      mapCenter: selectedMapCenter,
      alerts: store.displayableActiveAlerts,
      takeaway: radarTakeaway,
      isDecluttered: $chaseDecluttered
    )
    .opacity(radarDataUnavailable ? 0.4 : 1)
    .allowsHitTesting(radarControlsInteractive)
    .accessibilityHidden(radarDataUnavailable)
  }

  private var radarLocationChip: some View {
    Button {
      Haptic.impact(.light)
      recenterUserCoordinate = nil
      recenterDefaultTrigger = UUID()
    } label: {
      HStack(spacing: DesignTokens.Spacing.space8) {
        if let weather = store.displayedWeather {
          Image(systemName: weather.symbolName)
            .font(DesignTokens.Typography.callout())
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(Color.white)
        }
        Text(store.currentLocation?.name ?? weatherNameFallback)
          .font(DesignTokens.Typography.subsection())
          .foregroundStyle(Color.white)
          .lineLimit(1)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 7)
      .frame(minHeight: DesignTokens.Layout.minHitTarget)
      .background(Color.black.opacity(0.46), in: Capsule())
      .overlay(Capsule().stroke(DesignTokens.Palette.cardHairline, lineWidth: 1))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Recenter to \(store.currentLocation?.name ?? weatherNameFallback)")
  }

  private var weatherNameFallback: String {
    store.displayedWeather?.location.name ?? "Radar"
  }

  private var radarUnavailableCard: some View {
    VStack(spacing: DesignTokens.Spacing.space12) {
      Text(RadarChromeCopy.unavailableTitle)
        .font(DesignTokens.Typography.headline())
        .foregroundStyle(DesignTokens.Palette.textPrimary)
        .multilineTextAlignment(.center)
      Text(RadarChromeCopy.unavailableHint)
        .font(DesignTokens.Typography.callout())
        .foregroundStyle(DesignTokens.Palette.textSecondary)
        .multilineTextAlignment(.center)
      Button {
        Haptic.impact(.medium)
        Task { await radarState.handleLiveOpen(for: selectedMapCenter) }
      } label: {
        Text(RadarChromeCopy.unavailableRetry)
          .font(DesignTokens.Typography.body().weight(.semibold))
          .frame(maxWidth: .infinity)
          .padding(.vertical, DesignTokens.Spacing.space12)
      }
      .buttonStyle(.borderedProminent)
      .tint(DesignTokens.Palette.accent)
      .accessibilityIdentifier(DayCastAccessibility.Radar.unavailableRetry)
      .accessibilityLabel("Retry loading radar")
    }
    .padding(DesignTokens.Spacing.space24)
    .frame(maxWidth: 320)
    .cardStyle()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(DayCastAccessibility.Radar.unavailableCard)
  }

  /// VoiceOver names for painted boxes. GeoJSON layers don't eat pan; this overlay doesn't either.
  private var warningPolygonVoiceOver: some View {
    let boxes = RadarWarningPolygon.drawn(from: store.displayableActiveAlerts)
    return Color.clear
      .frame(width: 1, height: 1)
      .allowsHitTesting(false)
      .accessibilityElement(children: .contain)
      .accessibilityChildren {
        ForEach(boxes) { box in
          Text(box.accessibilityLabel)
            .accessibilityLabel(box.accessibilityLabel)
        }
      }
  }

  @ViewBuilder
  private var stormPill: some View {
    TimelineView(.periodic(from: .now, by: 30)) { context in
      if let threat = StormCellETA.soonestThreat(
        in: stormCells, city: selectedMapCenter, now: context.date)
      {
        Button {
          Haptic.impact(.light)
          selectStorm(threat.cell)
          radarState.focusStorm(at: threat.cell.coordinate, city: selectedMapCenter)
        } label: {
          Text(StormCellETACopy.pill(minutes: threat.minutes))
            .font(.footnote.weight(.semibold))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(DesignTokens.Palette.radarTextPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: DesignTokens.Layout.minHitTarget)
            .background(Color.black.opacity(0.46), in: Capsule())
            .overlay(Capsule().stroke(DesignTokens.Palette.cardHairline, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
          StormCellETACopy.pillAccessibilityLabel(
            minutes: threat.minutes, cityName: stormCityName)
        )
        .accessibilityIdentifier(DayCastAccessibility.Radar.stormPill)
      }
    }
  }

  @ViewBuilder
  private var stormCard: some View {
    if let cell = selectedStorm {
      TimelineView(.periodic(from: .now, by: 30)) { context in
        StormCellETACard(
          cell: cell,
          eta: StormCellETA.evaluate(cell: cell, city: selectedMapCenter, now: context.date),
          cityName: stormCityName,
          now: context.date,
          units: store.temperatureUnit,
          timeZone: radarState.displayTimeZone,
          onClose: { selectStorm(nil) }
        )
      }
      .transition(.opacity)
    }
  }

  private func selectStorm(_ cell: StormCell?) {
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
      selectedStormID = cell?.id
    }
  }

  /// Storm lines are drawn by Mapbox, so VoiceOver gets its own button per cell.
  private var stormCellVoiceOver: some View {
    let now = Date()
    return Color.clear
      .frame(width: 1, height: 1)
      .allowsHitTesting(false)
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Nearby storm cells")
      .accessibilityChildren {
        ForEach(stormCells) { cell in
          Button(
            StormCellETACopy.summary(
              cell: cell,
              eta: StormCellETA.evaluate(cell: cell, city: selectedMapCenter, now: now),
              cityName: stormCityName,
              now: now,
              units: store.temperatureUnit,
              timeZone: radarState.displayTimeZone
            )
          ) { selectStorm(cell) }
        }
      }
  }

  /// Restart storm polls when tab, product, Live/12-hr, overlay or city changes.
  private var stormPollKey: String {
    "\(showsStormCells)|\(store.currentLocation?.id.uuidString ?? "olive")"
  }

  private func runModeTransitionIfNeeded() async {
    guard let activeTransition = radarState.transition else { return }

    try? await Task.sleep(for: RadarTimelineConfig.modeSwitchDelay)
    guard !Task.isCancelled, radarState.transition?.id == activeTransition.id else {
      // Only roll back if OUR transition is still active — a newer transition from a
      // rapid FUTURE↔LIVE tap must not be torn down here.
      radarState.abortTransition(expectedID: activeTransition.id)
      return
    }

    if activeTransition.targetIsFuture {
      let forecastReady = await radarState.refreshForecastTileAvailability()
      guard !Task.isCancelled, radarState.transition?.id == activeTransition.id else {
        radarState.abortTransition(expectedID: activeTransition.id)
        return
      }
      guard forecastReady else {
        radarState.abortTransitionKeepingForecastStatus(expectedID: activeTransition.id)
        return
      }
    }

    radarState.completeTransition()
  }

  /// Reload winter zone shapes when the tab, city, or winter alerts change.
  private var winterZoneKey: String {
    let key = RadarWinterZoneStore.refreshKey(
      location: store.currentLocation, alerts: store.displayableActiveAlerts)
    return "\(store.selectedTab == .radar)|\(key)"
  }

  /// Restart lightning polls when tab, toggle, Live/12-hr, or city changes.
  private var lightningPollKey: String {
    let locationID = store.currentLocation?.id.uuidString ?? "olive"
    return "\(store.selectedTab == .radar)|\(showsLightningOverlay)|\(locationID)"
  }
}

#Preview {
  RadarView()
    .environment(WeatherStore())
    .environment(FireStore.shared)
    .environment(LightningStore.shared)
    .environment(ShortTermPrecipStore.shared)
    .environment(SubscriptionManager.shared)
}
