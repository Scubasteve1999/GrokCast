import CoreLocation
import XCTest

@testable import DayCast

final class StormCellETATests: XCTestCase {
  private let city = CLLocationCoordinate2D(latitude: 35, longitude: -90)
  /// 2026-12-22 22:02:00 UTC = 4:02 PM in Chicago.
  private let now = Date(timeIntervalSince1970: 1_797_976_920)
  private let chicago = TimeZone(identifier: "America/Chicago")!

  /// A cell placed by miles east / north of the city.
  private func cell(
    east: Double, north: Double, toward: Double? = 90, mph: Double = 30, age: Double = 0,
    id: String = "NQA-A1", radar: String = "NQA", range: Double = 20,
    hail: Double? = nil, posh: Int? = nil, meso: Int? = nil, tvs: Bool = false, dbz: Int? = nil
  ) -> StormCell {
    let miles = hypot(east, north)
    let spot = StormGeometry.destination(
      from: city, bearing: StormGeometry.bearing(x: east, y: north), miles: miles)
    return StormCell(
      id: id, radarID: radar, latitude: spot.latitude, longitude: spot.longitude,
      observedAt: now.addingTimeInterval(-age * 60), radarRangeNM: range,
      motion: toward.map { StormCell.Motion(towardDegrees: $0, speedMPH: mph) },
      maxDBZ: dbz, hailInches: hail, severeHailPercent: posh, mesocycloneRank: meso, hasTVS: tvs)
  }

  private func evaluate(_ cell: StormCell) -> StormCellETA {
    StormCellETA.evaluate(cell: cell, city: city, now: now)
  }

  private func copy(_ cell: StormCell, units: TemperatureUnit = .fahrenheit) -> String {
    StormCellETACopy.summary(
      cell: cell, eta: evaluate(cell), cityName: "Memphis", now: now, units: units,
      timeZone: chicago)
  }

  // MARK: Outcomes

  func testDirectHitArrivesAtDistanceOverSpeed() {
    guard case .arriving(let minutes) = evaluate(cell(east: -15, north: 0)).outcome else {
      return XCTFail("expected arriving")
    }
    XCTAssertEqual(minutes, 30, accuracy: 0.2)
  }

  func testNearMissPassesNorthWithNoArrivalTime() {
    let storm = cell(east: -20, north: 12)
    guard case .passingNearby(let miles, let side) = evaluate(storm).outcome else {
      return XCTFail("expected passing")
    }
    XCTAssertEqual(miles, 12, accuracy: 0.1)
    XCTAssertEqual(StormCellETACopy.sideName(side), "north")
    XCTAssertTrue(copy(storm).hasSuffix("Passing about 12 mi north of Memphis"))
    XCTAssertFalse(copy(storm).contains("PM"))
  }

  func testPassingSouthNamesTheOtherSide() {
    XCTAssertTrue(copy(cell(east: -20, north: -12)).hasSuffix("12 mi south of Memphis"))
  }

  func testCrossTrackBoundaries() {
    if case .arriving = evaluate(cell(east: -20, north: 9.9)).outcome {} else { XCTFail() }
    if case .passingNearby = evaluate(cell(east: -20, north: 10.1)).outcome {} else { XCTFail() }
    if case .passingNearby = evaluate(cell(east: -20, north: 24.9)).outcome {} else { XCTFail() }
    XCTAssertEqual(evaluate(cell(east: -20, north: 25.1)).outcome, .notAThreat)
  }

  func testMovingAwayNeverQuotesATime() {
    let storm = cell(east: 15, north: 0)
    XCTAssertEqual(evaluate(storm).outcome, .movingAway)
    XCTAssertFalse(copy(storm).contains("PM"))
  }

  func testStationaryAndUnknownMotion() {
    XCTAssertEqual(evaluate(cell(east: -15, north: 0, mph: 4.9)).outcome, .nearlyStationary)
    let unknown = cell(east: -15, north: 0, toward: nil)
    XCTAssertEqual(evaluate(unknown).outcome, .noMotion)
    XCTAssertTrue(copy(unknown).contains("motion not known yet"))
  }

  func testOverCity() {
    XCTAssertEqual(evaluate(cell(east: 2, north: 1)).outcome, .overCity)
  }

  func testHeadingWraparoundAcrossNorth() throws {
    for toward in [350.0, 10.0] {
      let back = StormGeometry.unitVector(degrees: toward)
      let storm = cell(east: -back.x * 15, north: -back.y * 15, toward: toward)
      guard case .arriving(let minutes) = evaluate(storm).outcome else {
        return XCTFail("\(toward) should arrive")
      }
      XCTAssertEqual(minutes, 30, accuracy: 0.3)
      XCTAssertEqual(StormCellETACopy.compass16(toward), "N")
    }
    XCTAssertEqual(StormCellETACopy.compass16(359), "N")
    XCTAssertEqual(StormCellETACopy.sideName(350), "north")
  }

  // MARK: Age

  func testAgeCarriesTheCellForward() {
    let eta = evaluate(cell(east: -15, north: 0, age: 10))
    guard case .arriving(let minutes) = eta.outcome else { return XCTFail("expected arriving") }
    XCTAssertEqual(minutes, 20, accuracy: 0.2)
    XCTAssertEqual(eta.distanceMiles, 10, accuracy: 0.1)
  }

  func testStaleCellNeverQuotesATimeOrBecomesAThreat() {
    let storm = cell(east: -15, north: 0, age: 15.1)
    XCTAssertEqual(evaluate(storm).outcome, .stale)
    XCTAssertFalse(copy(storm).contains("PM"))
    XCTAssertNil(StormCellETA.soonestThreat(in: [storm], city: city, now: now))
  }

  func testAgingScanSaysSo() {
    XCTAssertEqual(StormCellETACopy.ageLine(minutes: 5), "Estimated from radar, 5 min old")
    XCTAssertTrue(StormCellETACopy.ageLine(minutes: 9).contains("older radar scan, 9 min old"))
    XCTAssertTrue(StormCellETACopy.ageLine(minutes: 16).contains("out of date"))
  }

  func testBeyondNinetyMinutesHasNoClockTime() {
    let storm = cell(east: -50, north: 0)
    XCTAssertEqual(evaluate(storm).outcome, .tooFarAhead)
    XCTAssertTrue(copy(storm).hasSuffix("More than 90 minutes away"))
    XCTAssertFalse(copy(storm).contains("PM"))
  }

  // MARK: Copy

  func testSummaryUnits() {
    let storm = cell(east: -15, north: 0)
    XCTAssertEqual(
      copy(storm),
      "Storm cell 15 mi W of Memphis, moving E at 30 mph. Estimated arrival around 4:30 PM")
    XCTAssertTrue(copy(storm, units: .celsius).contains("24 km W of Memphis, moving E at 48 km/h"))
  }

  func testArrivalRoundsToFiveMinutesInCityTimeZone() {
    XCTAssertEqual(
      StormCellETACopy.arrivalTime(minutes: 20, now: now, timeZone: chicago), "4:20 PM")
    XCTAssertEqual(
      StormCellETACopy.arrivalTime(minutes: 21, now: now, timeZone: chicago), "4:25 PM")
    XCTAssertEqual(
      StormCellETACopy.arrivalTime(
        minutes: 21, now: now, timeZone: TimeZone(identifier: "America/New_York")!), "5:25 PM")
  }

  func testCopyNeverPromisesAHit() {
    let cells = [
      cell(east: -15, north: 0), cell(east: -20, north: 12), cell(east: 15, north: 0),
      cell(east: 0, north: 1), cell(east: -50, north: 0), cell(east: -15, north: 0, age: 20),
    ]
    for storm in cells {
      let text = copy(storm).lowercased()
      XCTAssertTrue(text.contains("storm cell"))
      XCTAssertFalse(text.contains("will hit"))
      XCTAssertFalse(text.contains("warning"))
    }
  }

  func testAttributesShowOnlyWhatWasReported() {
    XCTAssertNil(StormCellETACopy.attributes(for: cell(east: 1, north: 1), units: .fahrenheit))
    XCTAssertEqual(
      StormCellETACopy.attributes(
        for: cell(east: 1, north: 1, hail: 1.5, meso: 6, tvs: true, dbz: 62), units: .fahrenheit),
      "Tornado vortex signature · Rotation · Hail up to 1.5 in · Max 62 dBZ")
  }

  // MARK: Feed

  func testDecodeReversesFromHeadingAndToleratesNulls() throws {
    let json = """
      {"type":"FeatureCollection","features":[
      {"type":"Feature","id":0,"properties":{"nexrad":"NQA","storm_id":"D9","range":9,
       "tvs":"TVS","meso":"7","posh":40,"max_size":1.25,"max_dbz":61,"drct":241,"sknt":20,
       "valid":"2026-12-22T22:00:00Z"},"geometry":{"type":"Point","coordinates":[-90.5,35.1]}},
      {"type":"Feature","id":1,"properties":{"nexrad":"NQA","storm_id":"E1","range":null,
       "tvs":"NONE","meso":"NONE","posh":null,"max_size":0.0,"max_dbz":null,"drct":0,"sknt":0,
       "valid":"2026-12-22T22:00:00Z"},"geometry":{"type":"Point","coordinates":[-90.6,35.2]}},
      {"type":"Feature","id":2,"properties":{"nexrad":"NQA","storm_id":"X"},"geometry":null}
      ]}
      """
    let cells = try StormCellService.parse(data: Data(json.utf8))
    XCTAssertEqual(cells.map(\.id), ["NQA-D9", "NQA-E1"])
    // FROM the west-southwest (241) means moving TOWARD the east-northeast (61).
    XCTAssertEqual(cells[0].motion?.towardDegrees ?? -1, 61, accuracy: 0.001)
    XCTAssertEqual(cells[0].motion?.speedMPH ?? 0, 23.0, accuracy: 0.1)
    XCTAssertTrue(cells[0].hasTVS)
    XCTAssertEqual(cells[0].mesocycloneRank, 7)
    XCTAssertNil(cells[1].motion)
    XCTAssertNil(cells[1].maxDBZ)
    XCTAssertNil(cells[1].hailInches)
    XCTAssertFalse(cells[1].hasTVS)
  }

  func testSevereFilterAndRadius() {
    let kept = StormCellService.nearbySevere(
      [
        cell(east: 10, north: 0, id: "NQA-weak", meso: 4, dbz: 58),
        cell(east: 20, north: 0, id: "NQA-hail", hail: 1.0),
        cell(east: 30, north: 0, id: "NQA-posh", posh: 30),
        cell(east: 40, north: 0, id: "NQA-meso", meso: 5),
        cell(east: 50, north: 0, id: "NQA-tvs", tvs: true),
        cell(east: 151, north: 0, id: "NQA-far", tvs: true),
      ], around: city)
    XCTAssertEqual(kept.map(\.id), ["NQA-hail", "NQA-posh", "NQA-meso", "NQA-tvs"])
  }

  func testSameStormFromTwoRadarsIsKeptOnceFromTheCloserRadar() {
    let far = cell(east: 20, north: 0, id: "GWX-B2", radar: "GWX", range: 90, tvs: true)
    let near = cell(east: 23, north: 0, id: "NQA-A1", range: 20, tvs: true)
    let sameRadar = cell(east: 26, north: 0, id: "NQA-A2", range: 22, tvs: true)
    XCTAssertEqual(
      StormCellService.nearbySevere([far, near, sameRadar], around: city).map(\.id),
      ["NQA-A1", "NQA-A2"])
  }

  func testCoverageSkipsPlacesTheFeedCannotReach() {
    XCTAssertTrue(StormCellService.covers(city))
    XCTAssertFalse(
      StormCellService.covers(CLLocationCoordinate2D(latitude: 51.5, longitude: -0.1)))
  }

  // MARK: Threat ranking, taps, gating

  func testSoonestThreatWinsOverNearest() {
    let nearSlow = cell(east: -10, north: 0, mph: 12, id: "slow")
    let farFast = cell(east: -30, north: 0, mph: 60, id: "fast")
    let away = cell(east: 5, north: 0, id: "away")
    let late = cell(east: -35, north: 0, id: "late")
    let cells = [nearSlow, away, late, farFast]
    XCTAssertEqual(
      StormCellETA.soonestThreat(in: cells, city: city, now: now)?.cell.id, "fast")
    XCTAssertNil(StormCellETA.soonestThreat(in: [away, late], city: city, now: now))
  }

  func testTapHitsTheMotionLineButNotEmptyMap() {
    let storm = cell(east: -20, north: 0)
    let zoom = 7.0
    let tolerance =
      StormCellTrack.tapTolerancePoints
      * StormCellTrack.milesPerPoint(zoom: zoom, latitude: city.latitude)
    func tap(north: Double) -> StormCell? {
      let spot = StormGeometry.destination(from: city, bearing: 0, miles: north)
      return StormCellTrack.cell(at: spot, zoom: zoom, in: [storm])
    }
    XCTAssertEqual(tap(north: tolerance * 0.9)?.id, storm.id)
    XCTAssertNil(tap(north: tolerance * 1.1))
  }

  func testFocusStaysWithinNationalTileZoomAndKeepsBothPointsClear() {
    for miles in [4.0, 20, 60] {
      let storm = cell(east: 0, north: -miles)
      let camera = StormCellFocus.camera(storm: storm.coordinate, city: city)
      XCTAssertLessThanOrEqual(camera.zoom, StormCellFocus.maxZoom)
      let perPoint = StormCellTrack.milesPerPoint(zoom: camera.zoom, latitude: city.latitude)
      for point in [storm.coordinate, city] {
        let up = StormGeometry.offset(from: camera.center, to: point).y / perPoint
        XCTAssertEqual(up, StormCellFocus.clearStripOffsetPoints, accuracy: 62)
      }
    }
  }

  @MainActor
  func testStormCellsAreNationalLiveOnly() {
    func active(tab: Bool = true, overlay: Bool = true, site: Bool = false, future: Bool = false)
      -> Bool
    {
      StormCellStore.isActive(
        onRadarTab: tab, overlayOn: overlay, isSiteProduct: site, showsFuture: future)
    }
    XCTAssertTrue(active())
    XCTAssertFalse(active(tab: false))
    XCTAssertFalse(active(overlay: false))
    XCTAssertFalse(active(site: true))
    XCTAssertFalse(active(future: true))
  }
}
