import Foundation

/// Winter products as NWS zone outlines on Live Radar. Separate from the storm boxes in
/// `RadarWarningPolygon`: these cover whole zones for hours, so they are lines, not fills.
enum RadarWinterZoneOutline {
  /// City zone plus neighbors, per refresh. Cached shapes are free, so a wide alert
  /// fills in over later refreshes instead of hitting NWS all at once.
  static let maxZoneRequests = 6

  struct Style: Equatable {
    let hex: String
    let width: Double
    let isDashed: Bool
    /// Higher wins when two products cover one zone.
    let rank: Int
  }

  struct Drawn: Identifiable, Equatable {
    /// Zone id. One outline per zone.
    let id: String
    let event: String
    let style: Style
    /// GeoJSON MultiPolygon coordinates `[polygon][ring][vertex][lon, lat]`.
    let coordinates: [[[[Double]]]]

    var accessibilityLabel: String { "\(event) area" }
  }

  static func style(forEvent event: String) -> Style? {
    switch WinterPrecipAlert(event: event) {
    case .iceStormWarning: return Style(hex: "#F472B6", width: 2.5, isDashed: false, rank: 4)
    case .winterStormWarning: return Style(hex: "#C084FC", width: 2.5, isDashed: false, rank: 3)
    case .watch: return Style(hex: "#C084FC", width: 2, isDashed: true, rank: 2)
    case .advisory: return Style(hex: "#A78BFA", width: 1.5, isDashed: true, rank: 1)
    case nil: return nil
    }
  }

  /// Live winter alerts that name zones, strongest first.
  static func drawable(_ alerts: [NWSAlert]) -> [(alert: NWSAlert, zones: [String], style: Style)] {
    alerts
      .compactMap { alert -> (alert: NWSAlert, zones: [String], style: Style)? in
        guard !alert.isExpired, let zones = alert.zoneIDs, !zones.isEmpty,
          let style = style(forEvent: alert.event)
        else { return nil }
        return (alert, zones, style)
      }
      .sorted { $0.style.rank > $1.style.rank }
  }

  /// Uncached zones worth asking for. NWS numbers neighbors close together, so the nearest
  /// numbers in the city's own state go first; whether they touch is only known afterwards.
  static func neighborsToFetch(
    cityZone: String, alertZones: [String], cached: Set<String>, limit: Int
  ) -> [String] {
    let prefix = cityZone.prefix(3)
    let number = Int(cityZone.suffix(3)) ?? 0
    func order(_ id: String) -> (Int, Int, String) {
      (id.hasPrefix(prefix) ? 0 : 1, abs((Int(id.suffix(3)) ?? 0) - number), id)
    }
    return Set(alertZones)
      .filter { $0 != cityZone && !cached.contains($0) && NWSZoneID.isValid($0) }
      .sorted { order($0) < order($1) }
      .prefix(max(0, limit))
      .map { $0 }
  }

  /// The city's zone and the zones touching it in the same alert. Nothing is drawn until
  /// the city's own shape is known, so an outline never floats over the wrong place.
  static func drawn(
    alerts: [NWSAlert], cityZones: [String], shapes: [String: [[[[Double]]]]]
  ) -> [Drawn] {
    var result: [Drawn] = []
    var taken = Set<String>()
    for (alert, zones, style) in drawable(alerts) {
      guard let city = cityZones.first(where: zones.contains),
        let cityShape = RadarWarningPolygon.sanitized(shapes[city])
      else { continue }
      let cityVertices = vertexKeys(cityShape)
      for zone in [city] + zones.filter({ $0 != city }) where !taken.contains(zone) {
        guard let shape = RadarWarningPolygon.sanitized(shapes[zone]),
          zone == city || !cityVertices.isDisjoint(with: vertexKeys(shape))
        else { continue }
        taken.insert(zone)
        result.append(Drawn(id: zone, event: alert.event, style: style, coordinates: shape))
      }
    }
    return result
  }

  /// Identity of what is painted. Shapes arrive after the alerts do, so alert ids are not enough.
  static func overlaySignature(_ drawn: [Drawn]) -> String {
    drawn.map { "\($0.id):\($0.event)" }.joined(separator: "|")
  }

  /// One entry per product, strongest first. For the legend and VoiceOver.
  static func legend(_ drawn: [Drawn]) -> [Drawn] {
    var seen = Set<String>()
    return drawn
      .sorted { $0.style.rank > $1.style.rank }
      .filter { seen.insert($0.event).inserted }
  }

  private struct VertexKey: Hashable {
    let lon: Int
    let lat: Int
  }

  /// NWS cuts zones from shared borders, so touching zones repeat the same vertices.
  private static func vertexKeys(_ shape: [[[[Double]]]]) -> Set<VertexKey> {
    Set(
      shape.joined().joined().map {
        VertexKey(lon: Int(($0[0] * 10_000).rounded()), lat: Int(($0[1] * 10_000).rounded()))
      })
  }
}

/// Zone shapes on disk by UGC. Borders change about twice a year, so entries age out.
struct NWSZoneShapeCache: Sendable {
  static let maxAge: TimeInterval = 60 * 24 * 3_600

  let directory: URL

  init(directory: URL = URL.cachesDirectory.appendingPathComponent("nws-zones")) {
    self.directory = directory
  }

  func shape(for id: String) -> [[[[Double]]]]? {
    guard let file = file(for: id),
      let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate,
      Date().timeIntervalSince(modified) < Self.maxAge,
      let data = try? Data(contentsOf: file)
    else { return nil }
    return try? JSONDecoder().decode([[[[Double]]]].self, from: data)
  }

  func store(_ shape: [[[[Double]]]], for id: String) {
    guard let file = file(for: id), let data = try? JSONEncoder().encode(shape) else { return }
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? data.write(to: file, options: .atomic)
  }

  private func file(for id: String) -> URL? {
    guard NWSZoneID.isValid(id) else { return nil }
    return directory.appendingPathComponent("\(id).json")
  }
}
