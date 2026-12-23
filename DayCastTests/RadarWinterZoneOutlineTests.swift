import XCTest

@testable import DayCast

final class RadarWinterZoneOutlineTests: XCTestCase {
  private func square(_ x: Double, _ y: Double) -> [[[[Double]]]] {
    [[[[x, y], [x + 1, y], [x + 1, y + 1], [x, y + 1], [x, y]]]]
  }

  private func alert(
    _ event: String, zones: [String]?, id: String? = nil, expiresIn: TimeInterval = 3_600
  ) -> NWSAlert {
    NWSAlert(
      id: id ?? event, event: event, severity: nil, headline: nil, description: nil,
      instruction: nil, expires: Date().addingTimeInterval(expiresIn), areaDesc: nil,
      latitude: nil, longitude: nil, zoneIDs: zones)
  }

  // MARK: - Style

  func testWarningStyles() {
    let ice = RadarWinterZoneOutline.style(forEvent: "Ice Storm Warning")
    XCTAssertEqual(ice?.hex, "#F472B6")
    XCTAssertEqual(ice?.width, 2.5)
    XCTAssertEqual(ice?.isDashed, false)
    for event in ["Winter Storm Warning", "Blizzard Warning", "Lake Effect Snow Warning"] {
      let style = RadarWinterZoneOutline.style(forEvent: event)
      XCTAssertEqual(style?.hex, "#C084FC", event)
      XCTAssertEqual(style?.width, 2.5, event)
      XCTAssertEqual(style?.isDashed, false, event)
    }
  }

  func testWatchAndAdvisoryStylesAreDashed() {
    for event in [
      "Winter Storm Watch", "Blizzard Watch", "Lake Effect Snow Watch", "Ice Storm Watch",
    ] {
      let style = RadarWinterZoneOutline.style(forEvent: event)
      XCTAssertEqual(style?.hex, "#C084FC", event)
      XCTAssertEqual(style?.isDashed, true, event)
    }
    for event in [
      "Winter Weather Advisory", "Freezing Rain Advisory", "Freezing Drizzle Advisory",
      "Lake Effect Snow Advisory",
    ] {
      let style = RadarWinterZoneOutline.style(forEvent: event)
      XCTAssertEqual(style?.hex, "#A78BFA", event)
      XCTAssertEqual(style?.width, 1.5, event)
      XCTAssertEqual(style?.isDashed, true, event)
    }
  }

  func testExcludedProductsAreNeverOutlined() {
    for event in [
      "Snow Squall Warning", "Extreme Cold Warning", "Extreme Cold Watch", "Cold Weather Advisory",
      "Freeze Warning", "Freeze Watch", "Frost Advisory", "Wind Chill Warning",
      "Wind Chill Advisory", "Freezing Fog Advisory", "Freezing Spray Advisory", "Tornado Warning",
    ] {
      XCTAssertNil(RadarWinterZoneOutline.style(forEvent: event), event)
    }
    XCTAssertEqual(RadarWarningPolygon.kind(forEvent: "Snow Squall Warning"), .snowSquall)
  }

  // MARK: - Decode

  func testAlertDecodesUGCAndRoundTrips() throws {
    let json = """
      {"features": [{"id": "a", "geometry": null, "properties": {
        "event": "Winter Storm Warning",
        "geocode": {"SAME": ["020063"], "UGC": ["KSZ029", "KSZ015"]},
        "affectedZones": ["https://api.weather.gov/zones/forecast/KSZ029"]}}]}
      """
    let decoded = try XCTUnwrap(NWSService.alerts(from: Data(json.utf8)).first)
    XCTAssertEqual(decoded.zoneIDs, ["KSZ029", "KSZ015"])
    let copy = try JSONDecoder().decode(NWSAlert.self, from: JSONEncoder().encode(decoded))
    XCTAssertEqual(copy.zoneIDs, ["KSZ029", "KSZ015"])
  }

  func testAffectedZonesFillInForMissingUGC() throws {
    let json = """
      {"features": [{"id": "a", "properties": {
        "event": "Winter Storm Warning",
        "affectedZones": ["https://api.weather.gov/zones/forecast/KSZ029",
          "https://api.weather.gov/zones/county/KSC063", "https://evil.example/../x"]}}]}
      """
    let decoded = try XCTUnwrap(NWSService.alerts(from: Data(json.utf8)).first)
    XCTAssertEqual(decoded.zoneIDs, ["KSZ029", "KSC063"])
  }

  func testMalformedGeocodeNeverDropsTheAlert() throws {
    let json = """
      {"features": [{"id": "a", "properties": {
        "event": "Tornado Warning", "geocode": "oops", "affectedZones": 4}}]}
      """
    let decoded = try XCTUnwrap(NWSService.alerts(from: Data(json.utf8)).first)
    XCTAssertEqual(decoded.event, "Tornado Warning")
    XCTAssertNil(decoded.zoneIDs)
  }

  func testLegacyHistoryDecodesWithoutZones() throws {
    let json = #"{"id": "legacy", "event": "Winter Storm Warning", "firstSeen": 0}"#
    XCTAssertNil(try JSONDecoder().decode(NWSAlert.self, from: Data(json.utf8)).zoneIDs)
  }

  func testHistoryMergeKeepsZones() {
    let fresh = alert("Winter Storm Warning", zones: ["KSZ029"], id: "a")
    let old = alert("Winter Storm Warning", zones: nil, id: "a")
    XCTAssertEqual(AlertHistoryStore.merge(fetched: [fresh], into: []).first?.zoneIDs, ["KSZ029"])
    XCTAssertEqual(
      AlertHistoryStore.merge(fetched: [fresh], into: [old]).first?.zoneIDs, ["KSZ029"])
    XCTAssertEqual(
      AlertHistoryStore.merge(fetched: [old], into: [fresh]).first?.zoneIDs, ["KSZ029"])
  }

  func testPointsDecodesForecastZoneAndCounty() throws {
    let json = """
      {"properties": {"forecastZone": "https://api.weather.gov/zones/forecast/KSZ029",
        "county": "https://api.weather.gov/zones/county/KSC063"}}
      """
    let points = try JSONDecoder().decode(NWSPointsResponse.self, from: Data(json.utf8))
    XCTAssertEqual(points.properties.zoneIDs, ["KSZ029", "KSC063"])
  }

  // MARK: - URLs

  func testZoneURLs() {
    XCTAssertEqual(
      NWSZoneID.url(for: "KSZ029")?.absoluteString,
      "https://api.weather.gov/zones/forecast/KSZ029")
    XCTAssertEqual(
      NWSZoneID.url(for: "KSC063")?.absoluteString, "https://api.weather.gov/zones/county/KSC063")
    for bad in ["", "KSX029", "KSZ29", "../KSZ029", "KSZ029/x", "ksz029", "KSZ029\n"] {
      XCTAssertNil(NWSZoneID.url(for: bad), bad)
    }
  }

  // MARK: - Request plan

  func testNeighborPlanIsCappedSkipsCacheAndPrefersNearbyNumbers() {
    let zones = (1...30).map { String(format: "KSZ%03d", $0) } + ["NEZ015"]
    let plan = RadarWinterZoneOutline.neighborsToFetch(
      cityZone: "KSZ015", alertZones: zones, cached: ["KSZ014", "KSZ015"], limit: 5)
    XCTAssertEqual(plan, ["KSZ016", "KSZ013", "KSZ017", "KSZ012", "KSZ018"])
    XCTAssertEqual(
      RadarWinterZoneOutline.neighborsToFetch(
        cityZone: "KSZ015", alertZones: ["KSZ015"], cached: [], limit: 5), [])
  }

  // MARK: - Drawn

  func testDrawsCityZoneAndOnlyTouchingZonesInTheSameAlert() {
    let shapes = [
      "KSZ001": square(0, 0), "KSZ002": square(1, 0), "KSZ003": square(5, 5),
      "KSZ004": square(0, 1),
    ]
    let drawn = RadarWinterZoneOutline.drawn(
      alerts: [alert("Winter Storm Warning", zones: ["KSZ001", "KSZ002", "KSZ003"])],
      cityZones: ["KSZ001", "KSC001"], shapes: shapes)
    XCTAssertEqual(drawn.map(\.id), ["KSZ001", "KSZ002"])
    XCTAssertEqual(drawn.first?.accessibilityLabel, "Winter Storm Warning area")
  }

  func testStrongestProductWinsPerZone() {
    let shapes = ["KSZ001": square(0, 0), "KSZ002": square(1, 0)]
    let drawn = RadarWinterZoneOutline.drawn(
      alerts: [
        alert("Winter Weather Advisory", zones: ["KSZ001", "KSZ002"]),
        alert("Ice Storm Warning", zones: ["KSZ001"]),
      ],
      cityZones: ["KSZ001"], shapes: shapes)
    XCTAssertEqual(drawn.map(\.event), ["Ice Storm Warning", "Winter Weather Advisory"])
    XCTAssertEqual(Set(drawn.map(\.id)).count, drawn.count)
  }

  func testDrawsNothingWithoutShapesZonesOrACityMatch() {
    let shapes = ["KSZ001": square(0, 0), "KSZ002": square(1, 0)]
    let warning = alert("Winter Storm Warning", zones: ["KSZ001", "KSZ002"])
    func ids(_ alerts: [NWSAlert], city: [String], _ shapes: [String: [[[[Double]]]]]) -> [String] {
      RadarWinterZoneOutline.drawn(alerts: alerts, cityZones: city, shapes: shapes).map(\.id)
    }
    XCTAssertEqual(ids([warning], city: ["KSZ001"], [:]), [])
    XCTAssertEqual(ids([warning], city: ["KSZ001"], ["KSZ002": square(1, 0)]), [])
    XCTAssertEqual(ids([warning], city: ["KSZ009"], shapes), [])
    XCTAssertEqual(ids([warning], city: [], shapes), [])
    XCTAssertEqual(
      ids([alert("Winter Storm Warning", zones: nil)], city: ["KSZ001"], shapes), [])
    XCTAssertEqual(
      ids([alert("Extreme Cold Warning", zones: ["KSZ001"])], city: ["KSZ001"], shapes), [])
    XCTAssertEqual(
      ids(
        [alert("Winter Storm Warning", zones: ["KSZ001"], expiresIn: -60)], city: ["KSZ001"],
        shapes), [])
    XCTAssertEqual(
      ids([warning], city: ["KSZ001"], ["KSZ001": [[[[-89.9], [-89.8, 34.9]]]]]), [])
  }

  func testSignatureTracksShapesNotJustAlerts() {
    let warning = alert("Winter Storm Warning", zones: ["KSZ001", "KSZ002"])
    func signature(_ shapes: [String: [[[[Double]]]]]) -> String {
      RadarWinterZoneOutline.overlaySignature(
        RadarWinterZoneOutline.drawn(alerts: [warning], cityZones: ["KSZ001"], shapes: shapes))
    }
    XCTAssertEqual(signature([:]), "")
    let one = signature(["KSZ001": square(0, 0)])
    XCTAssertNotEqual(one, "")
    XCTAssertNotEqual(one, signature(["KSZ001": square(0, 0), "KSZ002": square(1, 0)]))
  }

  // MARK: - Fetch + cache

  private func tempCache() -> NWSZoneShapeCache {
    NWSZoneShapeCache(
      directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("zones-\(UUID().uuidString)"))
  }

  func testDiskCacheRoundTripsAndRejectsBadIDs() {
    let cache = tempCache()
    XCTAssertNil(cache.shape(for: "KSZ001"))
    cache.store(square(0, 0), for: "KSZ001")
    XCTAssertEqual(cache.shape(for: "KSZ001"), square(0, 0))
    cache.store(square(0, 0), for: "../KSZ001")
    XCTAssertNil(cache.shape(for: "../KSZ001"))
  }

  @MainActor
  private func store(cache: NWSZoneShapeCache) -> RadarWinterZoneStore {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ZoneStub.self]
    return RadarWinterZoneStore(
      service: NWSService(session: URLSession(configuration: config)), cache: cache)
  }

  @MainActor
  func testRefreshCapsZoneRequestsAndUsesTheCacheNextTime() async {
    ZoneStub.reset()
    let cache = tempCache()
    let city = SavedLocation(name: "Gove", latitude: 38.95, longitude: -100.48)
    let zones = (1...20).map { String(format: "KSZ%03d", $0) }
    let warning = alert("Winter Storm Warning", zones: zones)

    let first = store(cache: cache)
    await first.refresh(for: city, alerts: [warning])
    XCTAssertEqual(ZoneStub.zoneRequests.count, RadarWinterZoneOutline.maxZoneRequests)
    XCTAssertEqual(ZoneStub.zoneRequests.first, "KSZ010")
    XCTAssertEqual(Set(first.outlines.map(\.id)), ["KSZ009", "KSZ010", "KSZ011"])

    let before = Set(ZoneStub.zoneRequests)
    ZoneStub.reset()
    let second = store(cache: cache)
    await second.refresh(for: city, alerts: [warning])
    XCTAssertTrue(before.isDisjoint(with: ZoneStub.zoneRequests))
    XCTAssertEqual(second.outlines.count, 3)

    await second.refresh(for: city, alerts: [])
    XCTAssertTrue(second.outlines.isEmpty)
  }

  @MainActor
  func testFailedFetchDrawsNothing() async {
    ZoneStub.reset()
    ZoneStub.fails = true
    let store = store(cache: tempCache())
    await store.refresh(
      for: SavedLocation(name: "Gove", latitude: 38.95, longitude: -100.48),
      alerts: [alert("Winter Storm Warning", zones: ["KSZ010"])])
    XCTAssertTrue(store.outlines.isEmpty)
  }

  @MainActor
  func testNoWinterAlertMakesNoRequests() async {
    ZoneStub.reset()
    let store = store(cache: tempCache())
    await store.refresh(
      for: SavedLocation(name: "Gove", latitude: 38.95, longitude: -100.48),
      alerts: [alert("Tornado Warning", zones: ["KSZ010"])])
    XCTAssertEqual(ZoneStub.allRequests, 0)
  }
}

/// Zones are unit squares in a row, so only consecutive numbers touch. City is KSZ010.
private final class ZoneStub: URLProtocol {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var _zones: [String] = []
  nonisolated(unsafe) private static var _all = 0
  nonisolated(unsafe) static var fails = false

  static var zoneRequests: [String] { lock.withLock { _zones } }
  static var allRequests: Int { lock.withLock { _all } }

  static func reset() {
    lock.withLock {
      _zones = []
      _all = 0
    }
    fails = false
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    let url = request.url!
    let id = url.lastPathComponent
    let isZone = url.path.hasPrefix("/zones/")
    Self.lock.withLock {
      Self._all += 1
      if isZone { Self._zones.append(id) }
    }
    let body: String
    if isZone {
      let x = Double(id.suffix(3)) ?? 0
      body = """
        {"geometry": {"type": "Polygon", "coordinates":
          [[[\(x),0],[\(x + 1),0],[\(x + 1),1],[\(x),1],[\(x),0]]]}}
        """
    } else {
      body = #"{"properties": {"forecastZone": "https://api.weather.gov/zones/forecast/KSZ010"}}"#
    }
    let status = Self.fails && isZone ? 500 : 200
    client?.urlProtocol(
      self,
      didReceive: HTTPURLResponse(
        url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
      cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
}
