import CoreLocation
import Foundation

/// Where one storm cell is headed relative to the selected city. Straight-line motion
/// from the last radar scan: an estimate, never a warning.
struct StormCellETA: Equatable {
  enum Outcome: Equatable {
    /// Scan too old to say where the cell is now.
    case stale
    case noMotion
    case nearlyStationary
    case overCity
    case movingAway
    case arriving(minutes: Double)
    /// On course, but more than 90 minutes out. No clock time.
    case tooFarAhead
    case passingNearby(miles: Double, side: Double)
    case notAThreat
  }

  static let stationaryMPH = 5.0
  static let overCityMiles = 3.0
  static let arrivalCrossMiles = 10.0
  static let passingCrossMiles = 25.0
  static let maxArrivalMinutes = 90.0
  static let pillMinutes = 60.0
  /// Same thresholds the HUD uses for the national mosaic.
  static let agingMinutes = 8.0
  static let staleMinutes = 15.0

  let outcome: Outcome
  /// City to cell. Carried forward to `now` unless the scan is stale.
  let distanceMiles: Double
  let bearingDegrees: Double
  let ageMinutes: Double

  static func evaluate(cell: StormCell, city: CLLocationCoordinate2D, now: Date) -> StormCellETA {
    let age = cell.ageMinutes(now: now)
    var position = StormGeometry.offset(from: city, to: cell.coordinate)

    func result(_ outcome: Outcome) -> StormCellETA {
      StormCellETA(
        outcome: outcome,
        distanceMiles: hypot(position.x, position.y),
        bearingDegrees: StormGeometry.bearing(x: position.x, y: position.y),
        ageMinutes: age
      )
    }

    if age > staleMinutes { return result(.stale) }
    guard let motion = cell.motion else { return result(.noMotion) }
    guard motion.speedMPH >= stationaryMPH else { return result(.nearlyStationary) }

    // Carry the cell forward from its scan time, so distance and arrival both mean "now".
    let heading = StormGeometry.unitVector(degrees: motion.towardDegrees)
    let travelled = motion.speedMPH * age / 60
    position.x += heading.x * travelled
    position.y += heading.y * travelled

    if hypot(position.x, position.y) <= overCityMiles { return result(.overCity) }

    let along = -(position.x * heading.x + position.y * heading.y)
    guard along > 0 else { return result(.movingAway) }

    // Where the cell will be, relative to the city, at its closest approach.
    let closest = (x: position.x + heading.x * along, y: position.y + heading.y * along)
    let cross = hypot(closest.x, closest.y)
    if cross <= arrivalCrossMiles {
      let minutes = along / motion.speedMPH * 60
      return result(minutes > maxArrivalMinutes ? .tooFarAhead : .arriving(minutes: minutes))
    }
    if cross <= passingCrossMiles {
      return result(
        .passingNearby(miles: cross, side: StormGeometry.bearing(x: closest.x, y: closest.y)))
    }
    return result(.notAThreat)
  }

  /// Soonest cell due within the hour, for the auto-pill. Stale scans never qualify.
  static func soonestThreat(in cells: [StormCell], city: CLLocationCoordinate2D, now: Date)
    -> (cell: StormCell, minutes: Double)?
  {
    cells.compactMap { cell -> (cell: StormCell, minutes: Double)? in
      guard case .arriving(let minutes) = evaluate(cell: cell, city: city, now: now).outcome,
        minutes <= pillMinutes
      else { return nil }
      return (cell, minutes)
    }
    .min { $0.minutes < $1.minutes }
  }
}

/// All user-facing storm wording. Says "storm cell" and "estimated"; never promises a hit
/// and never sounds like an NWS warning.
enum StormCellETACopy {
  static let closeLabel = "Close storm details"
  private static let kilometersPerMile = 1.609344

  static func summary(
    cell: StormCell, eta: StormCellETA, cityName: String, now: Date,
    units: TemperatureUnit, timeZone: TimeZone
  ) -> String {
    let place =
      "\(distance(eta.distanceMiles, units: units)) \(compass16(eta.bearingDegrees)) of \(cityName)"
    let here = "Storm cell \(place)"
    guard eta.outcome != .stale else {
      return "Storm cell last seen \(place). Scan is too old to estimate arrival"
    }
    guard let motion = cell.motion, eta.outcome != .noMotion else {
      return "\(here), motion not known yet"
    }
    let moving =
      "\(here), moving \(compass16(motion.towardDegrees)) at \(speed(motion.speedMPH, units: units))"

    switch eta.outcome {
    case .stale, .noMotion:
      return here
    case .nearlyStationary:
      return "\(here), nearly stationary"
    case .overCity:
      return "Storm cell over or very near \(cityName) now"
    case .movingAway:
      return "\(moving). Moving away from \(cityName)"
    case .arriving(let minutes):
      let arrival = arrivalTime(minutes: minutes, now: now, timeZone: timeZone)
      return "\(moving). Estimated arrival around \(arrival)"
    case .tooFarAhead:
      return "\(moving). More than 90 minutes away"
    case .passingNearby(let miles, let side):
      return
        "\(moving). Passing about \(distance(miles, units: units)) \(sideName(side)) of \(cityName)"
    case .notAThreat:
      return "\(moving). Not heading for \(cityName)"
    }
  }

  static func arrivalTime(minutes: Double, now: Date, timeZone: TimeZone) -> String {
    let step = 5.0 * 60
    let arrival = now.addingTimeInterval(minutes * 60).timeIntervalSince1970
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "h:mm a"
    return formatter.string(from: Date(timeIntervalSince1970: (arrival / step).rounded() * step))
  }

  /// Only what the radar reported. Nil when there is nothing to add.
  static func attributes(for cell: StormCell, units: TemperatureUnit) -> String? {
    var parts: [String] = []
    if cell.hasTVS { parts.append("Tornado vortex signature") }
    if (cell.mesocycloneRank ?? 0) >= StormCellSeverity.rotationRank { parts.append("Rotation") }
    if let hail = cell.hailInches {
      let size =
        units == .fahrenheit
        ? String(format: "%.2g in", hail) : String(format: "%.0f mm", hail * 25.4)
      parts.append("Hail up to \(size)")
    }
    if let dbz = cell.maxDBZ { parts.append("Max \(dbz) dBZ") }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  static func ageLine(minutes: Double) -> String {
    let whole = Int(minutes)
    let age = whole < 1 ? "under a minute old" : "\(whole) min old"
    if minutes > StormCellETA.staleMinutes { return "Radar scan \(age) · out of date" }
    if minutes > StormCellETA.agingMinutes { return "Estimated from an older radar scan, \(age)" }
    return "Estimated from radar, \(age)"
  }

  static func pill(minutes: Double) -> String { "Storm ~\(pillMinutes(minutes)) min away" }

  static func pillAccessibilityLabel(minutes: Double, cityName: String) -> String {
    "Storm cell estimated about \(pillMinutes(minutes)) minutes from \(cityName). Show details"
  }

  private static func pillMinutes(_ minutes: Double) -> Int {
    max(5, Int((minutes / 5).rounded()) * 5)
  }

  static func distance(_ miles: Double, units: TemperatureUnit) -> String {
    let value = units == .fahrenheit ? miles : miles * kilometersPerMile
    let unit = units == .fahrenheit ? "mi" : "km"
    return value < 1 ? "under 1 \(unit)" : "\(Int(value.rounded())) \(unit)"
  }

  static func speed(_ mph: Double, units: TemperatureUnit) -> String {
    units == .fahrenheit
      ? "\(Int(mph.rounded())) mph" : "\(Int((mph * kilometersPerMile).rounded())) km/h"
  }

  static func compass16(_ degrees: Double) -> String {
    let names = [
      "N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE",
      "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW",
    ]
    return names[Int((StormGeometry.normalized(degrees) / 22.5).rounded()) % 16]
  }

  static func sideName(_ degrees: Double) -> String {
    let names = [
      "north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest",
    ]
    return names[Int((StormGeometry.normalized(degrees) / 45).rounded()) % 8]
  }
}
