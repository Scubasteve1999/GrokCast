import Foundation

struct RainViewerRadarFrame: Equatable {
  let time: Int
  let path: String
}

struct RainViewerRadarPayload: Equatable {
  var host: String = "https://tilecache.rainviewer.com"
  var pastFrames: [RainViewerRadarFrame] = []
  var nowcastFrames: [RainViewerRadarFrame] = []
  static let empty = RainViewerRadarPayload()
}

struct RainViewerRadarDataset: Equatable {
  var live: [RadarFrame] = []
  var nowcast: [RadarFrame] = []
  static let empty = RainViewerRadarDataset()
}

final class RainViewerRadarService {

  private static let metadataURLs = [
    "https://api.rainviewer.com/public/weather-maps.json",
    "https://tilecache.rainviewer.com/api/maps.json",
  ]

  static func loadLiveFrames() async -> [RadarFrame] {
    await loadDataset().live
  }

  static func loadNowcastFrames() async -> [RadarFrame] {
    await loadDataset().nowcast
  }

  /// Single metadata fetch for live past frames + short-horizon nowcast.
  static func loadDataset() async -> RainViewerRadarDataset {
    let payload = await loadPayload()
    return RainViewerRadarDataset(
      live: frames(from: payload.pastFrames, host: payload.host, kind: .livePrecipitation),
      nowcast: frames(
        from: payload.nowcastFrames, host: payload.host, kind: .forecastPrecipitation)
    )
  }

  /// Live and nowcast both come from one metadata document. Today and the Radar
  /// tab ask for them separately, often at the same time. Share one in-flight
  /// fetch, and reuse a successful payload for a short window so a tab switch
  /// does not download `weather-maps.json` again. Failures are not cached.
  private static func loadPayload() async -> RainViewerRadarPayload {
    await RainViewerMetadataCoalescer.shared.payload {
      await fetchPayload()
    }
  }

  private static func fetchPayload() async -> RainViewerRadarPayload {
    for urlString in metadataURLs {
      guard let url = URL(string: urlString) else { continue }
      do {
        let data = try await fetchWithTimeout(seconds: 8.0) {
          let (responseData, _) = try await URLSession.shared.data(from: url)
          return responseData
        }
        let payload = buildPayload(from: data)
        if !payload.pastFrames.isEmpty || !payload.nowcastFrames.isEmpty {
          return payload
        }
      } catch {
        radarLog("[RADAR] RainViewer fetch failed for \(urlString): \(error)")
      }
    }

    radarLog("[RADAR] RainViewer fetch failed: all endpoints exhausted")
    return .empty
  }

  private static func frames(
    from infos: [RainViewerRadarFrame],
    host: String,
    kind: RadarFrame.Kind
  ) -> [RadarFrame] {
    infos.map { info in
      RadarFrame(
        provider: .rainViewer,
        kind: kind,
        tileEpoch: info.time,
        timestamp: Date(timeIntervalSince1970: TimeInterval(info.time)),
        tileURLTemplates: [tileTemplate(host: host, path: info.path)]
      )
    }
  }

  private static func tileTemplate(host: String, path: String) -> String {
    "\(host)\(path)/256/{z}/{x}/{y}/2/1_1.png"
  }

  private static func buildPayload(from data: Data) -> RainViewerRadarPayload {
    let (host, pastInfos, nowcastInfos) = parseRainViewerResponse(data)
    let now = Int(Date().timeIntervalSince1970)
    var payload = RainViewerRadarPayload(host: host)

    if !pastInfos.isEmpty {
      let fresh = pastInfos.filter { now - $0.time < 7200 }
      if !fresh.isEmpty {
        let recent = Array(fresh.suffix(12))
        payload.pastFrames = recent.map { RainViewerRadarFrame(time: $0.time, path: $0.path) }
      }
    }

    if !nowcastInfos.isEmpty {
      payload.nowcastFrames = nowcastInfos.map {
        RainViewerRadarFrame(time: $0.time, path: $0.path)
      }
    }

    return payload
  }

  private static func parseRainViewerResponse(_ data: Data) -> (
    String, [(time: Int, path: String)], [(time: Int, path: String)]
  ) {
    var host = "https://tilecache.rainviewer.com"
    var pastInfos: [(time: Int, path: String)] = []
    var nowcastInfos: [(time: Int, path: String)] = []
    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      if let parsedHost = json["host"] as? String, !parsedHost.isEmpty {
        host = parsedHost
      }
      if let radar = json["radar"] as? [String: Any] {
        if let past = radar["past"] as? [[String: Any]] {
          pastInfos = past.compactMap(parseFrameItem)
        }
        if let nowcast = radar["nowcast"] as? [[String: Any]] {
          nowcastInfos = nowcast.compactMap(parseFrameItem)
        }
      }
    }
    return (host, pastInfos, nowcastInfos)
  }

  private static func parseFrameItem(_ item: [String: Any]) -> (time: Int, path: String)? {
    guard let t = item["time"] as? Int, let p = item["path"] as? String else { return nil }
    return (t, p)
  }

  private static func fetchWithTimeout<T>(
    seconds: TimeInterval, operation: @escaping () async throws -> T
  ) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
      group.addTask {
        try await operation()
      }
      group.addTask {
        try await Task.sleep(for: .seconds(seconds))
        throw URLError(.timedOut)
      }
      guard let result = try await group.next() else {
        group.cancelAll()
        throw URLError(.unknown)
      }
      group.cancelAll()
      return result
    }
  }
}

/// One metadata fetch at a time, plus a short reuse window for a successful payload.
private actor RainViewerMetadataCoalescer {
  static let shared = RainViewerMetadataCoalescer()

  private var cached: (payload: RainViewerRadarPayload, fetchedAt: Date)?
  private var inFlight: Task<RainViewerRadarPayload, Never>?
  /// Radar frames turn over every few minutes. This only skips a repeat of the index.
  private let ttl: TimeInterval = 30

  func payload(
    fetch: @Sendable @escaping () async -> RainViewerRadarPayload
  ) async -> RainViewerRadarPayload {
    let now = Date()
    if let cached, now.timeIntervalSince(cached.fetchedAt) < ttl, Self.isUsable(cached.payload) {
      return cached.payload
    }
    if let inFlight {
      return await inFlight.value
    }
    let task = Task { await fetch() }
    inFlight = task
    let payload = await task.value
    inFlight = nil
    if Self.isUsable(payload) {
      cached = (payload, Date())
    }
    return payload
  }

  private static func isUsable(_ payload: RainViewerRadarPayload) -> Bool {
    !payload.pastFrames.isEmpty || !payload.nowcastFrames.isEmpty
  }
}
