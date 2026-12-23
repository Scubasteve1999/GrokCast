import CoreLocation
import MapboxMaps
import SwiftUI
import UIKit

struct RadarMapboxRepresentable: UIViewRepresentable {
  @Bindable var radarState: RadarState
  var opacity: Double
  var defaultMapCenter: CLLocationCoordinate2D
  var recenterDefaultTrigger: UUID?
  var recenterUserCoordinate: CLLocationCoordinate2D?
  /// Fire overlay payload (independent refresh from precip tiles).
  var fireSnapshot: FireSnapshot = FireSnapshot()
  /// CG lightning overlay (independent of precip rasters / Metal).
  var lightningSnapshot: LightningSnapshot = LightningSnapshot()
  /// Same NWS alerts the HUD uses. Overlay filters to warning polygons only.
  var alerts: [NWSAlert] = []
  /// Winter zone outlines. Shapes load after the alerts, so they arrive separately.
  var winterOutlines: [RadarWinterZoneOutline.Drawn] = []
  /// Tracked storm cells. Empty whenever tracks are off (Site Doppler, 12-hr).
  var stormCells: [StormCell] = []
  var selectedStormCellID: String?
  /// The tapped cell, or nil when the tap landed on empty map.
  var onStormCellTap: (StormCell?) -> Void = { _ in }

  func makeUIView(context: Context) -> MapView {
    if let token = DeveloperAPIKey.mapbox, !token.isEmpty {
      MapboxOptions.accessToken = token
    }

    let scale = MapViewHostingSanitizer.screenScale
    let options = MapInitOptions(
      mapOptions: MapOptions(pixelRatio: CGFloat(scale)),
      styleURI: radarState.baseMapStyle.styleURI
    )
    let mapView = MapView(
      frame: MapViewHostingSanitizer.initialFrame,
      mapInitOptions: options
    )
    MapViewHostingSanitizer.prepareNewMapView(mapView)
    MapViewHostingSanitizer.scheduleDeferredSanitize(for: mapView)

    context.coordinator.setupMap(mapView)
    return mapView
  }

  func updateUIView(_ uiView: MapView, context: Context) {
    context.coordinator.setStormCells(
      stormCells, selectedID: selectedStormCellID, onTap: onStormCellTap)
    context.coordinator.update(
      mapView: uiView,
      radarState: radarState,
      opacity: opacity,
      defaultMapCenter: defaultMapCenter,
      recenterDefaultTrigger: recenterDefaultTrigger,
      recenterUserCoordinate: recenterUserCoordinate,
      fireSnapshot: fireSnapshot,
      lightningSnapshot: lightningSnapshot,
      alerts: alerts,
      winterOutlines: winterOutlines
    )
  }

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  private enum MapViewHostingSanitizer {
    static let initialFrame = CGRect(x: 0, y: 0, width: 1200, height: 900)
    static let minimumBoundsFallback = CGRect(x: 0, y: 0, width: 400, height: 400)

    static var screenScale: Double {
      max(1.0, Double(UIScreen.main.scale))
    }

    static func prepareNewMapView(_ mapView: MapView) {
      let scale = screenScale
      if mapView.contentScaleFactor.isNaN || mapView.contentScaleFactor <= 0 {
        mapView.contentScaleFactor = scale
      }
      mapView.autoresizingMask = [.flexibleWidth, .flexibleHeight] as UIView.AutoresizingMask
      mapView.frame = initialFrame
      mapView.setNeedsLayout()
      mapView.layoutIfNeeded()
    }

    static func scheduleDeferredSanitize(for mapView: MapView) {
      DispatchQueue.main.async { [weak mapView] in
        guard let mapView else { return }
        sanitize(mapView)
      }
    }

    static func sanitize(_ mapView: MapView) {
      let scale = screenScale

      if mapView.contentScaleFactor.isNaN || mapView.contentScaleFactor <= 0 {
        mapView.contentScaleFactor = scale
      }

      if mapView.bounds.width < 10 || mapView.bounds.height < 10 {
        if mapView.frame.width < 10 || mapView.frame.height < 10 {
          mapView.frame = minimumBoundsFallback
        }
        mapView.setNeedsLayout()
        mapView.layoutIfNeeded()
      }
    }
  }

  @MainActor
  final class Coordinator {
    private enum BufferSlot: String {
      case a
      case b

      var sourceId: String { "radar-\(rawValue)" }
      var layerId: String { "radar-layer-\(rawValue)" }

      var opposite: BufferSlot {
        switch self {
        case .a: .b
        case .b: .a
        }
      }
    }

    private var cancelables = Set<AnyCancelable>()
    private var hasAppliedInitialCenter = false
    private var lastRecenterDefaultTrigger: UUID?
    private var lastRecenterUserCoordinate: CLLocationCoordinate2D?
    private var lastCameraRequestID: UUID?
    private var lastCameraSessionID: UUID?
    private var userHasMovedCamera = false

    private var layersInstalled = false
    private var frontSlot: BufferSlot = .a
    /// Tile key currently visible on `frontSlot`.
    private var displayedFrontKey: String?
    /// Tile key being crossfaded in (back buffer); nil when idle.
    private var inFlightKey: String?
    private var appliedModeIsFuture: Bool?
    private var appliedBaseMapStyle: RadarBaseMapStyle?
    private var appliedOpacity: Double?
    private var appliedSaturation: Double?
    private var appliedContrast: Double?
    private var appliedBrightnessMin: Double?
    private var appliedHueRotate: Double?
    private var appliedEmissive: Double?
    private var appliedNearestResampling: Bool?

    private var pendingDesiredState: DesiredRasterState?
    private var crossfadeTask: Task<Void, Never>?
    private var queuedDesiredState: DesiredRasterState?

    private struct DesiredRasterState: Equatable {
      var tileURLs: [String]
      var tileKey: String
      var provider: RadarTileProvider
      var maxZoom: Double
      var opacity: Double
      var saturation: Double
      var contrast: Double
      var brightnessMin: Double
      var hueRotate: Double
      var emissive: Double
      var showsFuture: Bool
      var isAnimating: Bool
      var visible: Bool
      var fadeDuration: Double
      var tileSize: Double
      var prefetchZoomDelta: Double
      var minimumTileUpdateInterval: Double
      var nearestResampling: Bool

      static let hidden = DesiredRasterState(
        tileURLs: [],
        tileKey: "",
        provider: .rainViewer,
        maxZoom: 0,
        opacity: 0,
        saturation: 0,
        contrast: 0,
        brightnessMin: 0,
        hueRotate: 0,
        emissive: 1,
        showsFuture: false,
        isAnimating: false,
        visible: false,
        fadeDuration: 0,
        tileSize: 256,
        prefetchZoomDelta: 0,
        minimumTileUpdateInterval: 0,
        nearestResampling: false
      )
    }

    func setupMap(_ mapView: MapView) {
      IEMN0BTileInterceptor.install()
      let camera = CameraOptions(
        center: CLLocationCoordinate2D(latitude: 37.0, longitude: -95.0),
        zoom: RadarLiveCameraPolicy.conusZoom
      )
      mapView.mapboxMap.setCamera(to: camera)
      mapView.gestures.delegate = self
      mapView.ornaments.options.compass.visibility = .hidden
      mapView.ornaments.options.scaleBar.visibility = .hidden
      mapView.ornaments.options.logo.margins = CGPoint(x: 12, y: 12)
      mapView.ornaments.options.attributionButton.margins = CGPoint(x: 12, y: 12)

      mapView.mapboxMap.onStyleLoaded.observe { [weak self, weak mapView] _ in
        guard let self, let mapView else { return }
        MapViewHostingSanitizer.sanitize(mapView)
        try? mapView.mapboxMap.setProjection(StyleProjection(name: .mercator))
        (self.appliedBaseMapStyle ?? .dark).applyQuietWorkstation(to: mapView)
        self.layersInstalled = false
        self.polarLayerInstalled = false
        self.polarLayerFailed = false
        self.polarDidNotifyReady = false
        self.lastAppliedFireSignature = nil
        self.lastAppliedLightningSignature = nil
        self.lastAppliedWarningSignature = nil
        self.lastAppliedWinterSignature = nil
        self.lastAppliedStormSignature = nil
        self.mapsGLHost.onLayerStateChange = { [weak self, weak mapView] in
          guard let self, let mapView else { return }
          self.refreshDesiredState(on: mapView)
        }
        self.mapsGLHost.attach(to: mapView)
        self.flushPendingDesiredState(on: mapView)
      }.store(in: &cancelables)

      mapView.mapboxMap.onCameraChanged.observe { [weak self, weak mapView] _ in
        guard let self, let mapView else { return }
        self.refreshDesiredState(on: mapView)
      }.store(in: &cancelables)

      // Single taps only; Mapbox keeps pan, pinch and double-tap zoom to itself.
      let stormTap = TapInteraction { [weak self, weak mapView] context in
        guard let self, let mapView else { return false }
        self.onStormCellTap(
          StormCellTrack.cell(
            at: context.coordinate,
            zoom: mapView.mapboxMap.cameraState.zoom,
            in: self.pendingStormCells
          ))
        return true
      }
      AnyCancelable(mapView.mapboxMap.addInteraction(stormTap)).store(in: &cancelables)

      // Tracks come from `StormCellRadarOverlay`, so lines and taps share one feed.
      mapsGLHost.paintsStormcells = false
    }

    func setStormCells(
      _ cells: [StormCell], selectedID: String?, onTap: @escaping (StormCell?) -> Void
    ) {
      pendingStormCells = cells
      pendingSelectedStormID = selectedID
      onStormCellTap = onTap
    }

    private var lastAppliedFireSignature: String?
    private var lastShowFireLayer: Bool?
    private var pendingFireSnapshot = FireSnapshot()
    private var pendingShowFireLayer = false
    private var lastAppliedLightningSignature: String?
    private var pendingLightningSnapshot = LightningSnapshot()
    private var pendingShowLightningLayer = false
    private var lastAppliedWarningSignature: String?
    private var pendingAlerts: [NWSAlert] = []
    private var lastAppliedWinterSignature: String?
    private var pendingWinterOutlines: [RadarWinterZoneOutline.Drawn] = []
    private var lastAppliedStormSignature: String?
    private var pendingStormCells: [StormCell] = []
    private var pendingSelectedStormID: String?
    private var onStormCellTap: (StormCell?) -> Void = { _ in }
    private let mapsGLHost = MapsGLRadarHost()
    private let polarHost = Level3PolarMetalHost()
    private var polarLayerInstalled = false
    private var polarLayerFailed = false
    private var polarDidNotifyReady = false
    private var lastPolarOpacity: Float?
    private var lastPolarPrefetchIndex: Int?
    private var lastPolarPrefetchSite: String?
    private var lastRadarState: RadarState?
    private var lastSyncOpacity: Double = RadarPreferences.defaultRadarOpacity

    func update(
      mapView: MapView,
      radarState: RadarState,
      opacity: Double,
      defaultMapCenter: CLLocationCoordinate2D,
      recenterDefaultTrigger: UUID?,
      recenterUserCoordinate: CLLocationCoordinate2D?,
      fireSnapshot: FireSnapshot,
      lightningSnapshot: LightningSnapshot,
      alerts: [NWSAlert],
      winterOutlines: [RadarWinterZoneOutline.Drawn]
    ) {
      MapViewHostingSanitizer.sanitize(mapView)
      lastRadarState = radarState
      lastSyncOpacity = opacity
      pendingFireSnapshot = fireSnapshot
      pendingShowFireLayer = radarState.showFireLayer
      pendingLightningSnapshot = lightningSnapshot
      pendingShowLightningLayer = radarState.showLightningLayer && !radarState.showsFuture
      pendingAlerts = alerts
      pendingWinterOutlines = winterOutlines

      if radarState.cameraSessionID != lastCameraSessionID {
        lastCameraSessionID = radarState.cameraSessionID
        userHasMovedCamera = false
      }

      if !hasAppliedInitialCenter {
        hasAppliedInitialCenter = true
        let opening = radarState.cameraRequest
        applyCamera(
          mapView: mapView,
          center: opening?.center ?? recenterUserCoordinate ?? defaultMapCenter,
          zoom: opening?.zoom ?? RadarLiveCameraPolicy.conusZoom,
          animated: false
        )
        if let opening { lastCameraRequestID = opening.id }
      }

      if let request = radarState.cameraRequest, request.id != lastCameraRequestID {
        lastCameraRequestID = request.id
        if !(request.respectUserPan && userHasMovedCamera) {
          applyCamera(
            mapView: mapView,
            center: request.center,
            zoom: request.zoom,
            animated: request.animated
          )
        }
      }

      if let trigger = recenterDefaultTrigger, trigger != lastRecenterDefaultTrigger {
        lastRecenterDefaultTrigger = trigger
        userHasMovedCamera = false
        applyCamera(
          mapView: mapView,
          center: defaultMapCenter,
          zoom: radarState.cameraRequest?.zoom ?? mapView.mapboxMap.cameraState.zoom,
          animated: true
        )
      }

      if let coordinate = recenterUserCoordinate {
        let last = lastRecenterUserCoordinate
        let changed =
          last == nil
          || abs((last?.latitude ?? 0) - coordinate.latitude) > 0.0001
          || abs((last?.longitude ?? 0) - coordinate.longitude) > 0.0001
        if changed {
          lastRecenterUserCoordinate = coordinate
          applyCamera(
            mapView: mapView,
            center: coordinate,
            zoom: mapView.mapboxMap.cameraState.zoom,
            animated: true
          )
        }
      }

      reconcileBaseMapStyle(mapView: mapView, style: radarState.baseMapStyle)
      reconcilePolar(mapView: mapView, radarState: radarState, opacity: opacity)

      let desired = resolveDesiredState(
        from: radarState,
        opacity: opacity,
        cameraZoom: mapView.mapboxMap.cameraState.zoom)
      pendingDesiredState = desired.visible ? desired : nil

      guard mapView.mapboxMap.isStyleLoaded else {
        if !desired.visible {
          resetRasterTracking()
        }
        return
      }

      MapViewHostingSanitizer.sanitize(mapView)
      reconcile(mapView: mapView, desired: desired)
      reconcileFireOverlay(
        mapView: mapView,
        snapshot: pendingFireSnapshot,
        showFireLayer: pendingShowFireLayer
      )
      reconcileWarningOverlay(mapView: mapView, alerts: pendingAlerts)
      reconcileWinterOverlay(mapView: mapView, outlines: pendingWinterOutlines)
      reconcileLightningOverlay(
        mapView: mapView,
        snapshot: pendingLightningSnapshot,
        showLightningLayer: pendingShowLightningLayer
      )
      reconcileStormOverlay(mapView: mapView)
    }

    private func reconcileFireOverlay(
      mapView: MapView,
      snapshot: FireSnapshot,
      showFireLayer: Bool
    ) {
      guard mapView.mapboxMap.isStyleLoaded else { return }
      let signature =
        "\(snapshot.hotspots.count)|\(snapshot.perimeters.count)|\(snapshot.lastUpdated?.timeIntervalSince1970 ?? 0)"
      if lastAppliedFireSignature != signature || lastShowFireLayer != showFireLayer {
        FireRadarOverlay.apply(snapshot: snapshot, visible: showFireLayer, on: mapView)
        lastAppliedFireSignature = signature
        lastShowFireLayer = showFireLayer
      } else if showFireLayer {
        // Style reloads clear layers — re-ensure when visible.
        FireRadarOverlay.ensureLayers(on: mapView)
        FireRadarOverlay.setVisible(true, on: mapView)
      }
    }

    private func reconcileLightningOverlay(
      mapView: MapView,
      snapshot: LightningSnapshot,
      showLightningLayer: Bool
    ) {
      guard mapView.mapboxMap.isStyleLoaded else { return }
      let signature = LightningRadarOverlay.overlaySignature(
        from: snapshot, visible: showLightningLayer)
      if lastAppliedLightningSignature != signature {
        LightningRadarOverlay.apply(snapshot: snapshot, visible: showLightningLayer, on: mapView)
        lastAppliedLightningSignature = signature
      } else if showLightningLayer {
        LightningRadarOverlay.ensureLayers(on: mapView)
        LightningRadarOverlay.setVisible(true, on: mapView)
      }
    }

    private func reconcileStormOverlay(mapView: MapView) {
      guard mapView.mapboxMap.isStyleLoaded else { return }
      let signature = StormCellRadarOverlay.overlaySignature(
        cells: pendingStormCells, selectedID: pendingSelectedStormID)
      guard lastAppliedStormSignature != signature else { return }
      StormCellRadarOverlay.apply(
        cells: pendingStormCells, selectedID: pendingSelectedStormID, on: mapView)
      lastAppliedStormSignature = signature
    }

    private func reconcileWarningOverlay(mapView: MapView, alerts: [NWSAlert]) {
      guard mapView.mapboxMap.isStyleLoaded else { return }
      let signature = RadarWarningPolygon.overlaySignature(from: alerts)
      if lastAppliedWarningSignature != signature {
        NWSWarningRadarOverlay.apply(alerts: alerts, on: mapView)
        lastAppliedWarningSignature = signature
      } else {
        NWSWarningRadarOverlay.ensureLayers(on: mapView)
      }
    }

    private func reconcileWinterOverlay(
      mapView: MapView, outlines: [RadarWinterZoneOutline.Drawn]
    ) {
      guard mapView.mapboxMap.isStyleLoaded else { return }
      let signature = RadarWinterZoneOutline.overlaySignature(outlines)
      if lastAppliedWinterSignature != signature {
        NWSWarningRadarOverlay.applyWinter(outlines: outlines, on: mapView)
        lastAppliedWinterSignature = signature
      } else {
        NWSWarningRadarOverlay.ensureWinterLayers(on: mapView)
      }
    }

    private func reconcilePolar(
      mapView: MapView, radarState: RadarState, opacity: Double
    ) {
      guard mapView.mapboxMap.isStyleLoaded else { return }
      ensurePolarLayer(on: mapView)
      let polarOpacity = Float(opacity)
      polarHost.setSweep(
        Self.polarSweep(from: radarState),
        opacity: polarOpacity,
        isAnimating: radarState.isAnimating
      ) { [weak self, weak mapView] in
        guard let self, let mapView else { return }
        if !self.polarDidNotifyReady {
          self.polarDidNotifyReady = true
          self.refreshDesiredState(on: mapView)
        }
        mapView.mapboxMap.triggerRepaint()
      }
      prefetchPolarAhead(radarState)
      if lastPolarOpacity != polarOpacity {
        lastPolarOpacity = polarOpacity
        mapView.mapboxMap.triggerRepaint()
      }
    }

    /// Warm the next few loop volumes so 2x play never waits on a cold field.
    private func prefetchPolarAhead(_ radarState: RadarState) {
      let frames = radarState.activeFrames
      guard !frames.isEmpty,
        let site = radarState.activeSiteProductSite?.id ?? radarState.nearestSite?.id
      else { return }
      let start = radarState.currentIndex
      if lastPolarPrefetchIndex == start, lastPolarPrefetchSite == site { return }
      lastPolarPrefetchIndex = start
      lastPolarPrefetchSite = site
      let ahead = min(6, frames.count)
      var specs: [(String, Date)] = []
      specs.reserveCapacity(ahead)
      for i in 0..<ahead {
        let frame = frames[(start + i) % frames.count]
        guard frame.paintsPolarRadials else { continue }
        specs.append((site, frame.timestamp))
      }
      guard !specs.isEmpty else { return }
      Task.detached(priority: .userInitiated) {
        for (site, timestamp) in specs {
          guard
            let sweep = Level3N0BSweepStore.shared.sweep(site: site, timestamp: timestamp)
          else { continue }
          _ = Level3PolarMeshCache.shared.mesh(for: sweep)
        }
      }
    }

    private func ensurePolarLayer(on mapView: MapView) {
      if polarLayerFailed { return }
      if polarHost.onNeedsDisplay == nil {
        polarHost.onNeedsDisplay = { [weak mapView] in
          mapView?.mapboxMap.triggerRepaint()
        }
      }
      if polarLayerInstalled { return }
      let position = RadarBaseMapStyle.polarUnderlayLayerPosition(on: mapView)
      if mapView.mapboxMap.layerExists(withId: Level3PolarMetalHost.layerID) {
        if let position {
          try? mapView.mapboxMap.moveLayer(
            withId: Level3PolarMetalHost.layerID, to: position)
        }
        polarLayerInstalled = true
        return
      }
      do {
        try mapView.mapboxMap.addCustomLayer(
          withId: Level3PolarMetalHost.layerID,
          layerHost: polarHost,
          layerPosition: position)
        polarLayerInstalled = true
        if let below = RadarBaseMapStyle.polarUnderlayBelowLayerID(
          in: mapView.mapboxMap.allLayerIdentifiers.map(\.id))
        {
          radarLog("[Level3] polar Metal layer below \(below)")
        } else {
          radarLog("[Level3] polar Metal layer at default (no label ids)")
        }
      } catch {
        polarLayerFailed = true
        Level3PolarGPUCache.shared.abandonPrefetch()
        radarLog("[Level3] polar Metal layer failed: \(error)")
      }
    }

    static func polarSweep(from radarState: RadarState) -> Level3N0BSweep? {
      guard radarState.showRadarOverlay,
        let frame = radarState.currentFrame,
        frame.paintsPolarRadials
      else { return nil }
      if let site = radarState.activeSiteProductSite?.id ?? radarState.nearestSite?.id,
        let sweep = Level3N0BSweepStore.shared.sweep(site: site, timestamp: frame.timestamp)
      {
        return sweep
      }
      guard let url = frame.tileURLTemplates.first,
        let ref = Level3PolarTilePainter.parse(url)
      else { return nil }
      return Level3N0BSweepStore.shared.sweep(site: ref.site, timestamp: ref.timestamp)
    }

    private func resolveDesiredState(
      from radarState: RadarState, opacity: Double, cameraZoom: Double
    ) -> DesiredRasterState {
      mapsGLHost.sync(radarState: radarState, opacity: opacity)
      let mapsGLRain = MapsGLRadarPalette.shouldUseMapsGL(
        overlayOn: radarState.showRadarOverlay,
        isSiteProduct: radarState.selectedProduct.isSiteProduct,
        keysPresent: MapsGLRadarHost.isUsable(
          future: radarState.showsFuture, forecastProvider: radarState.activeForecastProvider),
        nationalUsesMRMS: radarState.nationalUsesMRMSPaint
      )
      // Encoded MapsGL rain replaces baked PNG only after the Metal layer is up.
      // If add fails, the existing PNG path (MRMS tiles or Xweather) stays visible.
      if mapsGLRain, mapsGLHost.isReady { return .hidden }
      // Level III polar Metal trapezoids replace mercator PNG nearest-sample.
      // Hide IEM/CPU tiles as soon as a sweep is loaded so 5–10 dBZ cyan
      // cannot composite under the gates.
      if Self.polarSweep(from: radarState) != nil, !polarLayerFailed, !polarHost.pipelineFailed {
        return .hidden
      }

      guard radarState.showRadarOverlay,
        radarState.activeShowsTiles,
        let frame = radarState.currentFrame,
        !frame.tileURLTemplates.isEmpty
      else {
        return .hidden
      }

      let isFuture = radarState.showsFuture
      // Xweather live + forecast use @2x retina templates (512px).
      let isXweatherRetina = frame.provider == .xweather
      let fadeDuration = MapsGLRadarPalette.liveRasterFadeDurationMs(
        provider: frame.provider,
        isAnimating: radarState.isAnimating,
        isFuture: isFuture
      )

      // Live reflectivity (N0B and national PNG fallback) keeps the NWS scale.
      // Vibrant sat/contrast/hue was the TWC-green mush next to Site Doppler.
      let useNeutralPaint = !isFuture && !radarState.selectedProduct.isVelocityProduct
      let scheme = radarState.colorScheme
      let saturation: Double
      let contrast: Double
      let brightnessMin: Double
      let hueRotate: Double
      let emissive: Double
      if useNeutralPaint {
        saturation = 0
        contrast = 0
        brightnessMin = 0
        hueRotate = 0
        emissive = 1
      } else {
        saturation = scheme.rasterSaturation
        contrast = scheme.rasterContrast
        brightnessMin = scheme.rasterBrightnessMin
        hueRotate = scheme.rasterHueRotate
        emissive = scheme.rasterEmissiveStrength
      }
      let nearestResampling = MapsGLRadarPalette.usesNearestResampling(
        provider: frame.provider,
        isFuture: isFuture,
        cameraZoom: cameraZoom,
        paintsPolarRadials: frame.paintsPolarRadials
      )

      return DesiredRasterState(
        tileURLs: frame.tileURLTemplates,
        tileKey: frame.tileKey,
        provider: frame.provider,
        maxZoom: MapsGLRadarPalette.displayMaxZoom(
          provider: frame.provider, paintsPolarRadials: frame.paintsPolarRadials),
        opacity: opacity,
        saturation: saturation,
        contrast: contrast,
        brightnessMin: brightnessMin,
        hueRotate: hueRotate,
        emissive: emissive,
        showsFuture: isFuture,
        isAnimating: radarState.isAnimating,
        visible: true,
        fadeDuration: fadeDuration,
        tileSize: isXweatherRetina ? 512 : 256,
        prefetchZoomDelta: Self.prefetchZoomDelta(for: frame.provider, isAnimating: radarState.isAnimating),
        minimumTileUpdateInterval: Self.minimumTileUpdateInterval(for: frame.provider),
        nearestResampling: nearestResampling
      )
    }

    /// IEM tiles are CDN-cached (max-age 300); lower prefetch to avoid melting mesonet servers.
    private static func prefetchZoomDelta(for provider: RadarTileProvider, isAnimating: Bool) -> Double {
      switch provider {
      case .iem, .mrms, .hrrr:
        return isAnimating ? 1 : 0
      case .rainViewer, .openWeatherMap, .xweather:
        return isAnimating ? 2 : 1
      }
    }

    /// Match provider cache headers where known (IEM `Cache-Control: max-age=300`).
    private static func minimumTileUpdateInterval(for provider: RadarTileProvider) -> Double {
      switch provider {
      case .iem, .hrrr: 300
      case .mrms: 60
      default: 0
      }
    }

    private func reconcileBaseMapStyle(mapView: MapView, style: RadarBaseMapStyle) {
      if appliedBaseMapStyle == nil {
        appliedBaseMapStyle = style
        return
      }
      guard appliedBaseMapStyle != style else { return }
      appliedBaseMapStyle = style
      resetRasterTracking()
      mapView.mapboxMap.loadStyle(style.styleURI) { error in
        if let error {
          radarLog("[Mapbox] Style load failed: \(error)")
        }
      }
    }

    private func refreshDesiredState(on mapView: MapView) {
      guard mapView.mapboxMap.isStyleLoaded else { return }
      MapViewHostingSanitizer.sanitize(mapView)
      guard let radarState = lastRadarState else {
        flushPendingDesiredState(on: mapView)
        return
      }
      reconcilePolar(mapView: mapView, radarState: radarState, opacity: lastSyncOpacity)
      let desired = resolveDesiredState(
        from: radarState,
        opacity: lastSyncOpacity,
        cameraZoom: mapView.mapboxMap.cameraState.zoom)
      pendingDesiredState = desired.visible ? desired : nil
      reconcile(mapView: mapView, desired: desired)
      reconcileFireOverlay(
        mapView: mapView,
        snapshot: pendingFireSnapshot,
        showFireLayer: pendingShowFireLayer
      )
      reconcileWarningOverlay(mapView: mapView, alerts: pendingAlerts)
      reconcileWinterOverlay(mapView: mapView, outlines: pendingWinterOutlines)
      reconcileLightningOverlay(
        mapView: mapView,
        snapshot: pendingLightningSnapshot,
        showLightningLayer: pendingShowLightningLayer
      )
      reconcileStormOverlay(mapView: mapView)
    }

    private func flushPendingDesiredState(on mapView: MapView) {
      guard mapView.mapboxMap.isStyleLoaded else { return }
      MapViewHostingSanitizer.sanitize(mapView)
      if let radarState = lastRadarState {
        reconcilePolar(mapView: mapView, radarState: radarState, opacity: lastSyncOpacity)
      }
      if let desired = pendingDesiredState {
        reconcile(mapView: mapView, desired: desired)
      }
      reconcileFireOverlay(
        mapView: mapView,
        snapshot: pendingFireSnapshot,
        showFireLayer: pendingShowFireLayer
      )
      reconcileWarningOverlay(mapView: mapView, alerts: pendingAlerts)
      reconcileWinterOverlay(mapView: mapView, outlines: pendingWinterOutlines)
      reconcileLightningOverlay(
        mapView: mapView,
        snapshot: pendingLightningSnapshot,
        showLightningLayer: pendingShowLightningLayer
      )
      reconcileStormOverlay(mapView: mapView)
    }

    private func reconcile(mapView: MapView, desired: DesiredRasterState) {
      MapViewHostingSanitizer.sanitize(mapView)

      guard desired.visible else {
        removeLayers(mapView)
        return
      }

      if !layersInstalled {
        installDualLayers(mapView: mapView, desired: desired)
        return
      }

      if appliedModeIsFuture != desired.showsFuture {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        queuedDesiredState = nil
        removeLayers(mapView)
        installDualLayers(mapView: mapView, desired: desired)
        return
      }

      updatePaintIfNeeded(mapView: mapView, desired: desired)

      guard desired.tileKey != displayedFrontKey else {
        // Already showing the desired frame — but if a crossfade to a *different* frame
        // is still in flight, letting it finish would leave the map on the wrong frame
        // (out of sync with the scrubber). Queue the desired frame so the drain returns to it.
        if crossfadeTask != nil, inFlightKey != desired.tileKey {
          queuedDesiredState = desired
        }
        return
      }

      if crossfadeTask != nil {
        // Keep only the latest frame that isn't already visible or in-flight.
        if desired.tileKey != inFlightKey {
          queuedDesiredState = desired
        }
        return
      }

      crossfadeToFrame(mapView: mapView, desired: desired)
    }

    private func installDualLayers(mapView: MapView, desired: DesiredRasterState) {
      MapViewHostingSanitizer.sanitize(mapView)
      do {
        for slot in [BufferSlot.a, BufferSlot.b] {
          var source = RasterSource(id: slot.sourceId)
          source.tiles = desired.tileURLs
          source.tileSize = desired.tileSize
          source.minzoom = 0
          source.maxzoom = desired.maxZoom
          source.prefetchZoomDelta = desired.prefetchZoomDelta
          source.minimumTileUpdateInterval = desired.minimumTileUpdateInterval
          source.tileNetworkRequestsDelay = 0
          try mapView.mapboxMap.addSource(source)

          var layer = RasterLayer(id: slot.layerId, source: slot.sourceId)
          layer.rasterFadeDuration = .constant(desired.fadeDuration)
          layer.rasterEmissiveStrength = .constant(desired.emissive)
          layer.rasterOpacity = .constant(slot == frontSlot ? desired.opacity : 0)
          layer.rasterSaturation = .constant(desired.saturation)
          layer.rasterContrast = .constant(desired.contrast)
          layer.rasterBrightnessMin = .constant(desired.brightnessMin)
          layer.rasterHueRotate = .constant(desired.hueRotate)
          layer.rasterResampling = .constant(desired.nearestResampling ? .nearest : .linear)
          // Same below-label slot polar Metal uses so PNG / Future / MRMS
          // fallback cannot sit above punched road + settlement names.
          let position = RadarBaseMapStyle.polarUnderlayLayerPosition(on: mapView)
          try mapView.mapboxMap.addLayer(layer, layerPosition: position)
        }

        layersInstalled = true
        displayedFrontKey = desired.tileKey
        inFlightKey = nil
        appliedModeIsFuture = desired.showsFuture
        appliedOpacity = desired.opacity
        appliedSaturation = desired.saturation
        appliedContrast = desired.contrast
        appliedBrightnessMin = desired.brightnessMin
        appliedHueRotate = desired.hueRotate
        appliedEmissive = desired.emissive
        appliedNearestResampling = desired.nearestResampling
      } catch {
        radarLog("[Mapbox] Dual layer setup failed: \(error)")
        resetRasterTracking()
      }
    }

    private func crossfadeToFrame(mapView: MapView, desired: DesiredRasterState) {
      let backSlot = frontSlot.opposite
      updateSource(
        mapView: mapView,
        slot: backSlot,
        desired: desired
      )
      setLayerFade(mapView: mapView, slot: backSlot, duration: desired.fadeDuration)
      setLayerFade(mapView: mapView, slot: frontSlot, duration: desired.fadeDuration)
      setLayerOpacity(mapView: mapView, slot: backSlot, opacity: desired.opacity)
      setLayerOpacity(mapView: mapView, slot: frontSlot, opacity: 0)

      inFlightKey = desired.tileKey
      appliedOpacity = desired.opacity
      appliedSaturation = desired.saturation
      appliedContrast = desired.contrast
      appliedBrightnessMin = desired.brightnessMin
      appliedHueRotate = desired.hueRotate
      appliedEmissive = desired.emissive
      appliedNearestResampling = desired.nearestResampling

      #if DEBUG
      let zoom = Int(mapView.mapboxMap.cameraState.zoom.rounded())
      RadarTileTrafficMonitor.recordFrameTransition(
        tileKey: desired.tileKey,
        provider: desired.provider,
        zoom: zoom,
        prefetchDelta: Int(desired.prefetchZoomDelta),
        isAnimating: desired.isAnimating
      )
      #endif

      let fadeSeconds = desired.fadeDuration / 1000
      crossfadeTask = Task { @MainActor [weak self, weak mapView] in
        if fadeSeconds > 0 {
          try? await Task.sleep(nanoseconds: UInt64(fadeSeconds * 1_000_000_000))
        }
        guard let self, let mapView, !Task.isCancelled else { return }
        self.frontSlot = backSlot
        self.displayedFrontKey = self.inFlightKey
        self.inFlightKey = nil
        self.crossfadeTask = nil
        self.drainQueuedCrossfade(on: mapView)
      }
    }

    /// Apply the latest queued frame after a crossfade completes; repeats if more queued.
    private func drainQueuedCrossfade(on mapView: MapView) {
      guard let queued = queuedDesiredState else { return }
      queuedDesiredState = nil
      guard queued.tileKey != displayedFrontKey else {
        drainQueuedCrossfade(on: mapView)
        return
      }
      crossfadeToFrame(mapView: mapView, desired: queued)
    }

    private func updatePaintIfNeeded(mapView: MapView, desired: DesiredRasterState) {
      if appliedOpacity != desired.opacity {
        let opacitySlot = crossfadeTask != nil ? frontSlot.opposite : frontSlot
        setLayerOpacity(mapView: mapView, slot: opacitySlot, opacity: desired.opacity)
        appliedOpacity = desired.opacity
      }
      let paintChanged =
        appliedSaturation != desired.saturation
        || appliedContrast != desired.contrast
        || appliedBrightnessMin != desired.brightnessMin
        || appliedHueRotate != desired.hueRotate
        || appliedEmissive != desired.emissive
        || appliedNearestResampling != desired.nearestResampling
      if paintChanged {
        for slot in [BufferSlot.a, BufferSlot.b] {
          guard mapView.mapboxMap.layerExists(withId: slot.layerId) else { continue }
          try? mapView.mapboxMap.setLayerProperty(
            for: slot.layerId,
            property: "raster-saturation",
            value: desired.saturation
          )
          try? mapView.mapboxMap.setLayerProperty(
            for: slot.layerId,
            property: "raster-contrast",
            value: desired.contrast
          )
          try? mapView.mapboxMap.setLayerProperty(
            for: slot.layerId,
            property: "raster-brightness-min",
            value: desired.brightnessMin
          )
          try? mapView.mapboxMap.setLayerProperty(
            for: slot.layerId,
            property: "raster-hue-rotate",
            value: desired.hueRotate
          )
          try? mapView.mapboxMap.setLayerProperty(
            for: slot.layerId,
            property: "raster-emissive-strength",
            value: desired.emissive
          )
          try? mapView.mapboxMap.setLayerProperty(
            for: slot.layerId,
            property: "raster-resampling",
            value: desired.nearestResampling ? "nearest" : "linear"
          )
        }
        appliedSaturation = desired.saturation
        appliedContrast = desired.contrast
        appliedBrightnessMin = desired.brightnessMin
        appliedHueRotate = desired.hueRotate
        appliedEmissive = desired.emissive
        appliedNearestResampling = desired.nearestResampling
      }
    }

    private func updateSource(mapView: MapView, slot: BufferSlot, desired: DesiredRasterState) {
      do {
        try mapView.mapboxMap.setSourceProperty(
          for: slot.sourceId,
          property: "tiles",
          value: desired.tileURLs
        )
        try mapView.mapboxMap.setSourceProperty(
          for: slot.sourceId,
          property: "maxzoom",
          value: desired.maxZoom
        )
        // tile-size is immutable after source creation — set only in installDualLayers.
        try mapView.mapboxMap.setSourceProperty(
          for: slot.sourceId,
          property: "prefetch-zoom-delta",
          value: desired.prefetchZoomDelta
        )
        try mapView.mapboxMap.setSourceProperty(
          for: slot.sourceId,
          property: "minimum-tile-update-interval",
          value: desired.minimumTileUpdateInterval
        )
      } catch {
        radarLog("[Mapbox] Failed to update \(slot.sourceId): \(error)")
      }
    }

    private func setLayerOpacity(mapView: MapView, slot: BufferSlot, opacity: Double) {
      guard mapView.mapboxMap.layerExists(withId: slot.layerId) else { return }
      try? mapView.mapboxMap.setLayerProperty(
        for: slot.layerId,
        property: "raster-opacity",
        value: opacity
      )
    }

    private func setLayerFade(mapView: MapView, slot: BufferSlot, duration: Double) {
      guard mapView.mapboxMap.layerExists(withId: slot.layerId) else { return }
      try? mapView.mapboxMap.setLayerProperty(
        for: slot.layerId,
        property: "raster-fade-duration",
        value: duration
      )
    }

    private func applyCamera(
      mapView: MapView,
      center: CLLocationCoordinate2D,
      zoom: Double,
      animated: Bool
    ) {
      let options = CameraOptions(center: center, zoom: zoom)
      if animated {
        mapView.camera.ease(to: options, duration: 0.55)
      } else {
        mapView.mapboxMap.setCamera(to: options)
      }
    }

    private func removeLayers(_ mapView: MapView) {
      guard mapView.mapboxMap.isStyleLoaded else {
        resetRasterTracking()
        return
      }

      crossfadeTask?.cancel()
      crossfadeTask = nil
      queuedDesiredState = nil

      for slot in [BufferSlot.a, BufferSlot.b] {
        if mapView.mapboxMap.layerExists(withId: slot.layerId) {
          try? mapView.mapboxMap.removeLayer(withId: slot.layerId)
        }
        if mapView.mapboxMap.sourceExists(withId: slot.sourceId) {
          try? mapView.mapboxMap.removeSource(withId: slot.sourceId)
        }
      }

      resetRasterTracking()
    }

    private func resetRasterTracking() {
      crossfadeTask?.cancel()
      crossfadeTask = nil
      queuedDesiredState = nil
      layersInstalled = false
      frontSlot = .a
      displayedFrontKey = nil
      inFlightKey = nil
      appliedModeIsFuture = nil
      appliedOpacity = nil
      appliedSaturation = nil
      appliedContrast = nil
      appliedBrightnessMin = nil
      appliedHueRotate = nil
      appliedEmissive = nil
      appliedNearestResampling = nil
    }
  }
}

extension RadarMapboxRepresentable.Coordinator: GestureManagerDelegate {
  nonisolated func gestureManager(
    _ gestureManager: GestureManager, didBegin gestureType: GestureType
  ) {
    _ = gestureManager
    switch gestureType {
    case .pan, .pinch, .quickZoom, .doubleTapToZoomIn, .doubleTouchToZoomOut:
      Task { @MainActor in
        self.userHasMovedCamera = true
      }
    default:
      break
    }
  }

  nonisolated func gestureManager(
    _ gestureManager: GestureManager, didEnd gestureType: GestureType, willAnimate: Bool
  ) {
    _ = gestureManager
    _ = gestureType
    _ = willAnimate
  }

  nonisolated func gestureManager(
    _ gestureManager: GestureManager, didEndAnimatingFor gestureType: GestureType
  ) {
    _ = gestureManager
    _ = gestureType
  }
}
