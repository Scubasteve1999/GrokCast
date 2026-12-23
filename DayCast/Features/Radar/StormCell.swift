import CoreLocation
import Foundation

/// One radar-tracked storm cell from the NWS storm attribute table, relayed by the
/// Iowa Environmental Mesonet (`nexrad_attr.geojson`).
struct StormCell: Equatable, Identifiable {
  /// Bearing is always the direction the cell moves TOWARD, 0 = north, clockwise.
  struct Motion: Equatable {
    let towardDegrees: Double
    let speedMPH: Double
  }

  let id: String
  let radarID: String
  let latitude: Double
  let longitude: Double
  let observedAt: Date
  /// Distance from the reporting radar, nautical miles. Closer radars see a cell better.
  let radarRangeNM: Double
  /// Nil when the tracker has not established a motion yet (the feed sends 0 knots).
  let motion: Motion?
  let maxDBZ: Int?
  let hailInches: Double?
  let severeHailPercent: Int?
  /// Mesocyclone strength rank, 1 (weak) to 25.
  let mesocycloneRank: Int?
  let hasTVS: Bool

  var coordinate: CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
  }

  func ageMinutes(now: Date) -> Double { max(0, now.timeIntervalSince(observedAt) / 60) }
}

/// Keeps the map to the same SVR/TOR class of cell the radar already painted.
/// The feed has no trait labels, so they are derived from its hail and rotation fields.
enum StormCellSeverity {
  /// NWS severe hail criterion.
  static let severeHailInches = 1.0
  static let severeHailPercent = 30
  /// Ranks 1-4 are weak shear, which shows up in roughly a third of ordinary cells.
  static let rotationRank = 5

  static func traitType(hailInches: Double?, severeHailPercent: Int?, mesocycloneRank: Int?)
    -> String?
  {
    if (mesocycloneRank ?? 0) >= rotationRank { return "rotating" }
    if (hailInches ?? 0) >= severeHailInches { return "hail" }
    if (severeHailPercent ?? 0) >= Self.severeHailPercent { return "hail" }
    return nil
  }

  static func isSevere(_ cell: StormCell) -> Bool {
    MapsGLLiveRainLayers.isSevereStormcell(
      traitType: traitType(
        hailInches: cell.hailInches,
        severeHailPercent: cell.severeHailPercent,
        mesocycloneRank: cell.mesocycloneRank
      ),
      tvs: cell.hasTVS ? 1 : 0
    )
  }
}

/// Flat-earth math around a local origin. Good to well under a mile at the 150-mile
/// query radius, and simple enough to check by hand.
enum StormGeometry {
  static let milesPerDegree = 69.0
  static let metersPerMile = 1609.344

  /// East / north miles from `origin` to `point`.
  static func offset(from origin: CLLocationCoordinate2D, to point: CLLocationCoordinate2D)
    -> (x: Double, y: Double)
  {
    var deltaLon = point.longitude - origin.longitude
    if deltaLon > 180 { deltaLon -= 360 }
    if deltaLon < -180 { deltaLon += 360 }
    return (
      deltaLon * milesPerDegree * cos(origin.latitude * .pi / 180),
      (point.latitude - origin.latitude) * milesPerDegree
    )
  }

  static func unitVector(degrees: Double) -> (x: Double, y: Double) {
    (sin(degrees * .pi / 180), cos(degrees * .pi / 180))
  }

  static func bearing(x: Double, y: Double) -> Double {
    normalized(atan2(x, y) * 180 / .pi)
  }

  static func normalized(_ degrees: Double) -> Double {
    let wrapped = degrees.truncatingRemainder(dividingBy: 360)
    return wrapped < 0 ? wrapped + 360 : wrapped
  }

  static func destination(from start: CLLocationCoordinate2D, bearing: Double, miles: Double)
    -> CLLocationCoordinate2D
  {
    let unit = unitVector(degrees: bearing)
    let cosLat = max(0.01, cos(start.latitude * .pi / 180))
    return CLLocationCoordinate2D(
      latitude: start.latitude + unit.y * miles / milesPerDegree,
      longitude: start.longitude + unit.x * miles / (milesPerDegree * cosLat)
    )
  }
}

/// The drawn motion line, and the taps that land on it.
enum StormCellTrack {
  /// Matches the auto-pill window: a line that reaches the city means within the hour.
  static let forecastMinutes = 60.0
  static let tapTolerancePoints = 24.0

  static func endpoint(for cell: StormCell) -> CLLocationCoordinate2D? {
    guard let motion = cell.motion, motion.speedMPH >= StormCellETA.stationaryMPH else {
      return nil
    }
    return StormGeometry.destination(
      from: cell.coordinate,
      bearing: motion.towardDegrees,
      miles: motion.speedMPH * forecastMinutes / 60
    )
  }

  /// Mapbox zoom is defined on 512-point tiles.
  static func milesPerPoint(zoom: Double, latitude: Double) -> Double {
    78_271.517 * cos(latitude * .pi / 180) / pow(2, zoom) / StormGeometry.metersPerMile
  }

  /// Nearest cell whose point or motion line is within the tap tolerance.
  static func cell(
    at tap: CLLocationCoordinate2D, zoom: Double, in cells: [StormCell]
  ) -> StormCell? {
    let tolerance = tapTolerancePoints * milesPerPoint(zoom: zoom, latitude: tap.latitude)
    return
      cells
      .map { ($0, distanceMiles(from: tap, to: $0)) }
      .filter { $0.1 <= tolerance }
      .min { $0.1 < $1.1 }?.0
  }

  private static func distanceMiles(from tap: CLLocationCoordinate2D, to cell: StormCell) -> Double
  {
    let a = StormGeometry.offset(from: tap, to: cell.coordinate)
    guard let end = endpoint(for: cell) else { return hypot(a.x, a.y) }
    let b = StormGeometry.offset(from: tap, to: end)
    let dx = b.x - a.x
    let dy = b.y - a.y
    let lengthSquared = dx * dx + dy * dy
    guard lengthSquared > 0 else { return hypot(a.x, a.y) }
    let t = min(1, max(0, -(a.x * dx + a.y * dy) / lengthSquared))
    return hypot(a.x + t * dx, a.y + t * dy)
  }
}

/// Camera for a storm picked from the pill.
enum StormCellFocus {
  /// National tiles return "Zoom Level Not Supported" placeholders when pushed closer.
  static let maxZoom = 6.5
  static let minZoom = 5.0
  /// Map height left between the top HUD and the storm card.
  static let clearHeightPoints = 120.0
  /// That clear strip sits above mid-screen because the control panel covers the bottom.
  static let clearStripOffsetPoints = 130.0

  static func camera(storm: CLLocationCoordinate2D, city: CLLocationCoordinate2D)
    -> (center: CLLocationCoordinate2D, zoom: Double)
  {
    let offset = StormGeometry.offset(from: city, to: storm)
    let miles = max(hypot(offset.x, offset.y), 1)
    let milesPerPointAtZoomZero = StormCellTrack.milesPerPoint(zoom: 0, latitude: city.latitude)
    let zoom = min(
      maxZoom, max(minZoom, log2(milesPerPointAtZoomZero * clearHeightPoints / miles)))
    let midpoint = CLLocationCoordinate2D(
      latitude: (storm.latitude + city.latitude) / 2,
      longitude: (storm.longitude + city.longitude) / 2
    )
    let shift =
      clearStripOffsetPoints * StormCellTrack.milesPerPoint(zoom: zoom, latitude: city.latitude)
    return (StormGeometry.destination(from: midpoint, bearing: 180, miles: shift), zoom)
  }
}
