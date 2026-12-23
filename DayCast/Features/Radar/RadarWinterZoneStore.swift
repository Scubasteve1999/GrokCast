import Foundation
import Observation

/// Loads the zone shapes behind the winter outlines. Additive: every failure is silent and
/// draws nothing.
@MainActor
@Observable
final class RadarWinterZoneStore {
  private(set) var outlines: [RadarWinterZoneOutline.Drawn] = []

  @ObservationIgnored private let service: NWSService
  @ObservationIgnored private let cache: NWSZoneShapeCache
  @ObservationIgnored private var shapes: [String: [[[[Double]]]]] = [:]
  /// Zones that failed go to the back of the line, so one bad id cannot eat every refresh.
  @ObservationIgnored private var failed: Set<String> = []
  @ObservationIgnored private var cityZones: (key: String, ids: [String])?
  @ObservationIgnored private var paintedCity: String?
  @ObservationIgnored private var generation = 0

  init(service: NWSService = NWSService(), cache: NWSZoneShapeCache = NWSZoneShapeCache()) {
    self.service = service
    self.cache = cache
  }

  /// Changes whenever the city or its winter alerts do.
  static func refreshKey(location: SavedLocation?, alerts: [NWSAlert]) -> String {
    let ids = RadarWinterZoneOutline.drawable(alerts).map(\.alert.id).joined(separator: ",")
    return "\(location.map(cityKey) ?? "none")|\(ids)"
  }

  func refresh(for location: SavedLocation?, alerts: [NWSAlert]) async {
    generation += 1
    let current = generation
    let drawable = RadarWinterZoneOutline.drawable(alerts)
    let city = location.map(Self.cityKey)
    if city != paintedCity || drawable.isEmpty { outlines = [] }
    paintedCity = city
    guard let location, let city, !drawable.isEmpty else { return }

    if cityZones?.key != city {
      let ids = await service.fetchZoneIDs(for: location)
      guard current == generation, !Task.isCancelled else { return }
      // Empty means failed or non-US. Not remembered, so the next refresh can try again.
      guard !ids.isEmpty else { return }
      cityZones = (city, ids)
    }
    let home = cityZones?.ids ?? []

    var budget = RadarWinterZoneOutline.maxZoneRequests
    for (_, zones, _) in drawable {
      guard let cityZone = home.first(where: zones.contains) else { continue }
      budget -= await load([cityZone])
      guard current == generation, !Task.isCancelled else { return }
      publish(alerts, home)
      guard shapes[cityZone] != nil else { continue }

      let onDisk = zones.filter { shapes[$0] == nil }
      await loadCached(onDisk)
      let cached = Set(zones.filter { shapes[$0] != nil })
      let fresh = RadarWinterZoneOutline.neighborsToFetch(
        cityZone: cityZone, alertZones: zones, cached: cached.union(failed), limit: budget)
      let retries = RadarWinterZoneOutline.neighborsToFetch(
        cityZone: cityZone, alertZones: Array(failed.intersection(zones)), cached: cached,
        limit: budget - fresh.count)
      budget -= await load(fresh + retries)
      guard current == generation, !Task.isCancelled else { return }
      publish(alerts, home)
    }
  }

  private func publish(_ alerts: [NWSAlert], _ home: [String]) {
    let next = RadarWinterZoneOutline.drawn(alerts: alerts, cityZones: home, shapes: shapes)
    if next != outlines { outlines = next }
  }

  private func loadCached(_ ids: [String]) async {
    let cache = cache
    let found = await Task.detached(priority: .utility) {
      ids.reduce(into: [String: [[[[Double]]]]]()) { $0[$1] = cache.shape(for: $1) }
    }.value
    shapes.merge(found) { current, _ in current }
  }

  /// Returns how many network requests it spent.
  private func load(_ ids: [String]) async -> Int {
    await loadCached(ids.filter { shapes[$0] == nil })
    let missing = ids.filter { shapes[$0] == nil }
    let service = service
    let cache = cache
    await withTaskGroup(of: (String, [[[[Double]]]]?).self) { group in
      for id in missing {
        group.addTask {
          let shape = await service.fetchZoneShape(id: id)
          if let shape { cache.store(shape, for: id) }
          return (id, shape)
        }
      }
      for await (id, shape) in group {
        if let shape {
          shapes[id] = shape
          failed.remove(id)
        } else if !Task.isCancelled {
          failed.insert(id)
        }
      }
    }
    return missing.count
  }

  private static func cityKey(_ location: SavedLocation) -> String {
    "\(location.latitude),\(location.longitude)"
  }
}
