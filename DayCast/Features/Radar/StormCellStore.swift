import CoreLocation
import Foundation
import Observation

/// Tracked storm cells for National Live. Fails quietly: a missed poll keeps the last
/// cells, and `StormCellETA` stops quoting times once they go stale.
@MainActor
@Observable
final class StormCellStore {
  static let shared = StormCellStore()
  static let pollInterval: TimeInterval = 180

  private(set) var cells: [StormCell] = []
  private var pollTask: Task<Void, Never>?
  private var pollCenter: CLLocationCoordinate2D?

  private init() {}

  /// National Live with radar on. Off for Site Doppler and 12-hr.
  nonisolated static func isActive(
    onRadarTab: Bool, overlayOn: Bool, isSiteProduct: Bool, showsFuture: Bool
  ) -> Bool {
    onRadarTab && overlayOn && !isSiteProduct && !showsFuture
  }

  /// No-op while already polling the same city, so a trip to Control Center keeps the card.
  func startPolling(around center: CLLocationCoordinate2D) {
    if pollTask != nil, let current = pollCenter,
      current.latitude == center.latitude, current.longitude == center.longitude
    {
      return
    }
    stopPolling()
    pollCenter = center
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        if let fresh = try? await StormCellService.fetchCells(around: center) {
          guard !Task.isCancelled else { return }
          self?.cells = fresh
        }
        try? await Task.sleep(for: .seconds(Self.pollInterval))
      }
    }
  }

  /// Also clears, so a new city never shows the last city's storms.
  func stopPolling() {
    pollTask?.cancel()
    pollTask = nil
    pollCenter = nil
    cells = []
  }
}

#if DEBUG
extension StormCellStore {
  /// Simulator screenshot hook: `-PreviewStormCard` selects a tracked storm on Live
  /// Radar so the storm card can be captured without tapping a storm line.
  static var debugPreviewStormCard: Bool {
    ProcessInfo.processInfo.arguments.contains("-PreviewStormCard")
  }

  /// Used only when the live feed has no tracked cells, so the card still has
  /// something to show. Never runs outside the screenshot hook.
  func debugSeedPreviewCell(near center: CLLocationCoordinate2D) -> String {
    let cell = StormCell(
      id: "debug-preview-storm",
      radarID: "DBG",
      latitude: center.latitude + 0.25,
      longitude: center.longitude - 0.45,
      observedAt: Date().addingTimeInterval(-4 * 60),
      radarRangeNM: 30,
      motion: StormCell.Motion(towardDegrees: 70, speedMPH: 38),
      maxDBZ: 58,
      hailInches: 1.25,
      severeHailPercent: 40,
      mesocycloneRank: nil,
      hasTVS: false
    )
    if !cells.contains(where: { $0.id == cell.id }) {
      cells.append(cell)
    }
    return cell.id
  }
}
#endif
