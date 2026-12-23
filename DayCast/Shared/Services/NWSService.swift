import Foundation

/// Lightweight service for official US National Weather Service (NWS) data.
/// Primary: active alerts for severe weather (used in Today banners + Storm Spotter prompts).
/// Follows the same URLSession + error patterns as OpenMeteoService but targets api.weather.gov.
/// NWS requires a User-Agent identifying the client.
/// US-only by nature of the API; non-US points return 200 with empty "features".
final class NWSService {

  private let baseURL = "https://api.weather.gov"
  private let userAgent =
    "DayCast/1.0.2 (stephenmoorecm1357@gmail.com)"
  private let session: URLSession

  init(session: URLSession = .shared) {
    self.session = session
  }

  /// Fetches currently active NWS alerts for a point (lat,lon).
  /// Returns [] on success with no alerts (common for non-US or quiet US areas).
  /// - Parameter timeout: Request timeout in seconds (shorter for background fetches).
  func fetchActiveAlerts(for location: SavedLocation, timeout: TimeInterval = 15) async throws
    -> [NWSAlert]
  {
    try Task.checkCancellation()

    let lat = location.latitude
    let lon = location.longitude

    // Direct /alerts/active?point= is the recommended starting endpoint (per NWS docs + user spec).
    // No need to hit /points first for alerts.
    guard let url = URL(string: "\(baseURL)/alerts/active?point=\(lat),\(lon)") else {
      throw NWSServiceError.invalidURL
    }

    var request = URLRequest(url: url)
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    request.timeoutInterval = timeout

    let (data, response) = try await session.data(for: request)
    try Task.checkCancellation()

    guard let http = response as? HTTPURLResponse else {
      throw NWSServiceError.networkError
    }

    // NWS returns HTTP 200 + { "features": [] } for no alerts or non-US points.
    guard (200...299).contains(http.statusCode) else {
      let body = String(data: data, encoding: .utf8) ?? ""
      throw NWSServiceError.httpError(http.statusCode, body)
    }

    return try Self.alerts(from: data)
  }

  /// Decodes an `/alerts/active` body. Malformed features are skipped (see `NWSAlertsResponse`);
  /// a payload that isn't an alerts object throws so callers keep last-known alerts.
  static func alerts(from data: Data) throws -> [NWSAlert] {
    let decoder = JSONDecoder()
    // NWS alert timestamps are ISO-8601 (RFC3339).
    decoder.dateDecodingStrategy = .iso8601

    let alertsResponse = try decoder.decode(NWSAlertsResponse.self, from: data)

    return alertsResponse.features.compactMap { feature in
      let p = feature.properties

      // Prefer the NWS-provided feature id (stable string, often a URN/URL).
      // Fall back to a constructed value if absent (still stable enough for this transient model).
      let alertId = feature.id ?? "nws-\(p.event)-\(p.expires ?? "unknown")"

      let iso = ISO8601DateFormatter()
      iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

      var sentDate: Date?
      if let sentStr = p.sent {
        sentDate = iso.date(from: sentStr)
        if sentDate == nil {
          iso.formatOptions = [.withInternetDateTime]
          sentDate = iso.date(from: sentStr)
        }
      }

      var expiresDate: Date?
      if let expStr = p.expires {
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        expiresDate = iso.date(from: expStr)
        if expiresDate == nil {
          iso.formatOptions = [.withInternetDateTime]
          expiresDate = iso.date(from: expStr)
        }
      }

      let geom = feature.geometry
      let rep = geom?.representativePoint
      return NWSAlert(
        id: alertId,
        event: p.event,
        severity: p.severity,
        headline: p.headline,
        description: p.description,
        instruction: p.instruction,
        sent: sentDate,
        expires: expiresDate,
        areaDesc: p.areaDesc,
        latitude: rep?.latitude,
        longitude: rep?.longitude,
        // Point alerts API only returns alerts that include the query point.
        containsSelectedPoint: true,
        geometryVertexCount: geom?.vertexCount,
        geometryBBoxSummary: geom?.bboxSummary,
        polygonCoordinates: geom?.polygonCoordinates,
        zoneIDs: p.zoneIDs
      )
    }
  }

  /// Fetches the latest official observation from the nearest NWS station (ground truth).
  /// Returns nil gracefully for non-US, no stations, or any error (non-fatal, same as alerts).
  /// Uses the exact flow from the NWS hybrid plan: /points -> first observationStation -> /observations/latest.
  func fetchLatestObservation(for location: SavedLocation) async throws -> NWSObservation? {
    // 1. Get points for the lat/lon to discover observation stations
    let points: NWSPointsResponse
    do {
      points = try await fetchPoints(for: location)
    } catch {
      return nil
    }

    // observationStations is now a URL to the stations collection (not an array)
    guard let stationsCollectionURLStr = points.properties.observationStations,
      let stationsCollectionURL = URL(string: stationsCollectionURLStr)
    else {
      return nil
    }

    // Fetch the stations collection to get the list of station URLs
    var stationsReq = URLRequest(url: stationsCollectionURL)
    stationsReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    stationsReq.timeoutInterval = 15

    let (stationsData, stationsResp) = try await session.data(for: stationsReq)
    guard let stationsHTTP = stationsResp as? HTTPURLResponse,
      (200...299).contains(stationsHTTP.statusCode)
    else {
      return nil
    }

    let stations: NWSStationsResponse
    do {
      stations = try JSONDecoder().decode(NWSStationsResponse.self, from: stationsData)
    } catch {
      // NWS stations collection decode failed (logs removed)
      return nil
    }

    guard let firstStation = stations.features.first else {
      return nil  // no stations (common for non-US or remote areas)
    }
    let firstStationURL = firstStation.id  // e.g. https://api.weather.gov/stations/KOLV

    // 2. Fetch latest observation for that station
    guard let obsURL = URL(string: "\(firstStationURL)/observations/latest") else {
      return nil
    }
    var obsRequest = URLRequest(url: obsURL)
    obsRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    obsRequest.timeoutInterval = 15

    let (obsData, obsHTTPResponse) = try await session.data(for: obsRequest)
    guard let obsHTTP = obsHTTPResponse as? HTTPURLResponse,
      (200...299).contains(obsHTTP.statusCode)
    else {
      return nil
    }

    let decodedObs: NWSObservationResponse
    do {
      decodedObs = try JSONDecoder().decode(NWSObservationResponse.self, from: obsData)
    } catch {
      // NWS obs decode failed (logs removed)
      return nil
    }
    let props = decodedObs.properties

    // Extract station ID from the station URL (e.g. .../stations/KOLV)
    let stationId: String
    if let stationStr = props.station, let last = stationStr.split(separator: "/").last {
      stationId = String(last)
    } else {
      stationId = "unknown"
    }

    // Parse timestamp (robust for NWS formats)
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var observedAt = iso.date(from: props.timestamp)
    if observedAt == nil {
      // Fallback without fractional
      iso.formatOptions = [.withInternetDateTime]
      observedAt = iso.date(from: props.timestamp)
    }
    guard let observedAt = observedAt else {
      // observation timestamp parse failed (log removed)
      return nil
    }

    // Convert units by reading the declared unitCode (robust, no more blind "Celsius" assumption).
    var tempF: Double?
    if let t = props.temperature?.value {
      let unit = (props.temperature?.unitCode ?? "").lowercased()
      if unit.contains("degf") || unit.contains("fahrenheit") {
        tempF = t
      } else {
        // NWS standard for observations/latest is degC
        tempF = (t * 9.0 / 5.0) + 32.0
      }
    }

    var windMph: Double?
    if let w = props.windSpeed?.value {
      let unit = (props.windSpeed?.unitCode ?? "").lowercased()
      if unit.contains("mph") || unit.contains("mi_h") {
        windMph = w
      } else if unit.contains("km_h") || unit.contains("km/h") {
        windMph = w * 0.621371
      } else {
        // fallback m/s
        windMph = w * 2.23694
      }
    }

    var windDir: Int?
    if let d = props.windDirection?.value {
      windDir = Int(d.rounded())
    }

    return NWSObservation(
      stationId: stationId,
      observedAt: observedAt,
      temperatureF: tempF,
      windSpeedMph: windMph,
      windDirectionDegrees: windDir
    )
  }

  // MARK: - Primary forecast via NWS grid system (location-aware, --grid-system --primary-source)
  // Exact flow: /points/{lat,lon} -> gridId/X/Y -> /gridpoints/{office}/{x},{y}/forecast
  // Returns mapped to existing DayCastWeather (no struct changes, Date ids preserved)
  private func fetchPoints(for location: SavedLocation) async throws -> NWSPointsResponse {
    guard
      let pointsURL = URL(string: "\(baseURL)/points/\(location.latitude),\(location.longitude)")
    else {
      throw NWSServiceError.invalidURL
    }
    let pointsData = try await getData(url: pointsURL)
    return try JSONDecoder().decode(NWSPointsResponse.self, from: pointsData)
  }

  /// CWA office id for the point (`MEG` for Olive Branch). nil for non-US / 404 / missing field.
  func fetchCWA(for location: SavedLocation) async -> String? {
    do {
      let points = try await fetchPoints(for: location)
      let cwa = points.properties.cwa?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return cwa.isEmpty ? nil : cwa
    } catch {
      return nil
    }
  }

  /// Forecast zone and county ids for the point. Empty for non-US or any failure.
  func fetchZoneIDs(for location: SavedLocation) async -> [String] {
    (try? await fetchPoints(for: location))?.properties.zoneIDs ?? []
  }

  /// MultiPolygon rings for one zone or county. Nil on any failure: the radar draws nothing.
  func fetchZoneShape(id: String) async -> [[[[Double]]]]? {
    guard let url = NWSZoneID.url(for: id), let data = try? await getData(url: url) else {
      return nil
    }
    return (try? JSONDecoder().decode(NWSZoneResponse.self, from: data))?.geometry?
      .polygonCoordinates
  }

  func fetchTextProductSummaries(type: String, cwa: String) async -> [NWSTextProductSummary] {
    guard
      let encodedType = type.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
      let encodedCWA = cwa.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
      let url = URL(string: "\(baseURL)/products/types/\(encodedType)/locations/\(encodedCWA)")
    else { return [] }
    do {
      let data = try await getData(url: url)
      return try JSONDecoder().decode(NWSTextProductCollection.self, from: data).graph
    } catch {
      return []
    }
  }

  func fetchTextProduct(id: String) async -> NWSTextProduct? {
    guard
      let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
      let url = URL(string: "\(baseURL)/products/\(encoded)")
    else { return nil }
    do {
      let data = try await getData(url: url)
      return try JSONDecoder().decode(NWSTextProduct.self, from: data)
    } catch {
      return nil
    }
  }

  func fetchOfficeName(cwa: String) async -> String? {
    guard
      let encoded = cwa.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
      let url = URL(string: "\(baseURL)/offices/\(encoded)")
    else { return nil }
    do {
      let data = try await getData(url: url)
      let name = try JSONDecoder().decode(NWSOfficeResponse.self, from: data).name?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return name.isEmpty ? nil : name
    } catch {
      return nil
    }
  }

  private func getData(url: URL, timeout: TimeInterval = 15) async throws -> Data {
    try Task.checkCancellation()
    var request = URLRequest(url: url)
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    request.timeoutInterval = timeout
    let (data, response) = try await session.data(for: request)
    try Task.checkCancellation()
    guard let http = response as? HTTPURLResponse else {
      throw NWSServiceError.networkError
    }
    guard (200...299).contains(http.statusCode) else {
      let body = String(data: data, encoding: .utf8) ?? ""
      throw NWSServiceError.httpError(http.statusCode, body)
    }
    return data
  }
}

// MARK: - Errors (non-fatal at call sites)

enum NWSServiceError: Error, LocalizedError {
  case invalidURL
  case networkError
  case httpError(Int, String)

  var errorDescription: String? {
    switch self {
    case .invalidURL:
      return "Invalid NWS URL constructed"
    case .networkError:
      return "Network error contacting NWS"
    case .httpError(let code, let body):
      return "NWS HTTP \(code): \(body.prefix(200))"
    }
  }
}
