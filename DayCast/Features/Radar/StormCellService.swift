import CoreLocation
import Foundation

enum StormCellServiceError: Error, Equatable {
  case badResponse
}

/// NEXRAD storm attributes from the Iowa Environmental Mesonet. Free, no key, US radars
/// only. The feed is one national file, so radius and severity are applied here.
enum StormCellService {
  static let radiusMiles = 150.0
  static let limit = 50
  /// Two radars report the same storm a few miles apart.
  static let duplicateMiles = 6.0
  static let feedURL = URL(
    string: "https://mesonet.agron.iastate.edu/geojson/nexrad_attr.geojson")!
  private static let mphPerKnot = 1.150779

  /// 50 states, Puerto Rico and Guam. Elsewhere the download could only come back empty.
  static func covers(_ coordinate: CLLocationCoordinate2D) -> Bool {
    let lat = coordinate.latitude
    let lon = coordinate.longitude
    if (15.0...72.0).contains(lat), (-180.0 ... -60.0).contains(lon) { return true }
    return (10.0...17.0).contains(lat) && (141.0...148.0).contains(lon)
  }

  static func fetchCells(
    around center: CLLocationCoordinate2D, session: URLSession = .shared
  ) async throws -> [StormCell] {
    guard covers(center) else { return [] }
    var request = URLRequest(url: feedURL)
    request.setValue(LightningService.userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.timeoutInterval = 15
    let (data, response) = try await session.data(for: request)
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      throw StormCellServiceError.badResponse
    }
    return nearbySevere(try parse(data: data), around: center)
  }

  static func nearbySevere(_ cells: [StormCell], around center: CLLocationCoordinate2D)
    -> [StormCell]
  {
    let nearby = cells.filter(StormCellSeverity.isSevere)
      .map { cell -> (cell: StormCell, miles: Double) in
        let offset = StormGeometry.offset(from: center, to: cell.coordinate)
        return (cell, hypot(offset.x, offset.y))
      }
      .filter { $0.miles <= radiusMiles }
      .sorted { $0.miles < $1.miles }
      .map(\.cell)
    return Array(removingDuplicates(nearby).prefix(limit))
  }

  /// Keeps the closest radar's view of a storm. Cells from one radar are never merged.
  static func removingDuplicates(_ cells: [StormCell]) -> [StormCell] {
    var kept: [StormCell] = []
    for cell in cells.sorted(by: { $0.radarRangeNM < $1.radarRangeNM }) {
      let isDuplicate = kept.contains { other in
        guard other.radarID != cell.radarID else { return false }
        let offset = StormGeometry.offset(from: other.coordinate, to: cell.coordinate)
        return hypot(offset.x, offset.y) <= duplicateMiles
      }
      if !isDuplicate { kept.append(cell) }
    }
    let ids = Set(kept.map(\.id))
    return cells.filter { ids.contains($0.id) }
  }

  // MARK: - Decode

  static func parse(data: Data) throws -> [StormCell] {
    try JSONDecoder().decode(Envelope.self, from: data).features.compactMap(\.cell)
  }

  private struct Envelope: Decodable {
    let features: [FeatureDTO]
  }

  /// The feed mixes numbers and strings ("NONE", "5") in the same column.
  private struct LenientNumber: Decodable {
    let value: Double?
    init(from decoder: Decoder) throws {
      let container = try decoder.singleValueContainer()
      if let number = try? container.decode(Double.self) {
        value = number
      } else {
        value = (try? container.decode(String.self)).flatMap(Double.init)
      }
    }
  }

  private struct FeatureDTO: Decodable {
    let properties: Properties?
    let geometry: Geometry?

    struct Geometry: Decodable {
      let coordinates: [Double]?
    }

    struct Properties: Decodable {
      let nexrad: String?
      let stormID: String?
      let range: LenientNumber?
      let tvs: String?
      let meso: LenientNumber?
      let posh: LenientNumber?
      let maxSize: LenientNumber?
      let maxDBZ: LenientNumber?
      let drct: LenientNumber?
      let sknt: LenientNumber?
      let valid: String?

      enum CodingKeys: String, CodingKey {
        case nexrad, range, tvs, meso, posh, drct, sknt, valid
        case stormID = "storm_id"
        case maxSize = "max_size"
        case maxDBZ = "max_dbz"
      }
    }

    var cell: StormCell? {
      guard let p = properties, let radar = p.nexrad, let storm = p.stormID,
        let coordinates = geometry?.coordinates, coordinates.count >= 2,
        let observedAt = p.valid.flatMap({ try? Date($0, strategy: .iso8601) })
      else { return nil }
      let lon = coordinates[0]
      let lat = coordinates[1]
      guard abs(lat) <= 90, abs(lon) <= 180 else { return nil }

      let tvs = p.tvs?.uppercased() ?? "NONE"
      return StormCell(
        id: "\(radar)-\(storm)",
        radarID: radar,
        latitude: lat,
        longitude: lon,
        observedAt: observedAt,
        radarRangeNM: p.range?.value ?? .greatestFiniteMagnitude,
        motion: StormCellService.motion(fromDegrees: p.drct?.value, knots: p.sknt?.value),
        maxDBZ: p.maxDBZ?.value.flatMap { $0 > 0 ? Int($0) : nil },
        hailInches: p.maxSize?.value.flatMap { $0 > 0 ? $0 : nil },
        severeHailPercent: p.posh?.value.map { Int($0) },
        mesocycloneRank: p.meso?.value.map { Int($0) },
        hasTVS: !tvs.isEmpty && tvs != "NONE"
      )
    }
  }

  /// `drct` is the direction the storm comes FROM, like a wind direction, so it is
  /// reversed here. IEM does not say so outright. Checked 2026-12-22 by following cells
  /// between live scans: 402 of 428 moved opposite to `drct`, 1 moved along it.
  static func motion(fromDegrees: Double?, knots: Double?) -> StormCell.Motion? {
    guard let fromDegrees, let knots, knots > 0 else { return nil }
    return StormCell.Motion(
      towardDegrees: StormGeometry.normalized(fromDegrees + 180),
      speedMPH: knots * mphPerKnot
    )
  }
}
