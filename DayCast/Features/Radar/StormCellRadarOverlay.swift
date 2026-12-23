import CoreLocation
import Foundation
import MapboxMaps
import UIKit

/// Storm motion lines plus a ring on the selected cell. Brighter than the MapsGL tracks
/// they replace, because these can be tapped. No cones, corridors or range rings.
enum StormCellRadarOverlay {
  static let trackSourceID = "storm-cell-track-source"
  static let trackLayerID = "storm-cell-tracks"
  static let selectionSourceID = "storm-cell-selection-source"
  static let selectionLayerID = "storm-cell-selection-ring"

  /// White core for the dark map, dark edge so it still reads over bright rain.
  static let trackWidth = 3.0
  static let trackEdgeWidth = 0.75
  static let trackOpacity = 0.9

  static func overlaySignature(cells: [StormCell], selectedID: String?) -> String {
    let rows = cells.map { "\($0.id)@\($0.observedAt.timeIntervalSince1970)" }
    return "\(selectedID ?? "none")|\(rows.joined(separator: ","))"
  }

  static func ensureLayers(on mapView: MapView) {
    guard let style = mapView.mapboxMap else { return }
    do {
      for id in [trackSourceID, selectionSourceID] where !style.sourceExists(withId: id) {
        var source = GeoJSONSource(id: id)
        source.data = .featureCollection(FeatureCollection(features: []))
        try style.addSource(source)
      }
      if !style.layerExists(withId: trackLayerID) {
        var line = LineLayer(id: trackLayerID, source: trackSourceID)
        line.lineColor = .constant(StyleColor(.white))
        line.lineWidth = .constant(trackWidth)
        line.lineBorderColor = .constant(StyleColor(.black))
        line.lineBorderWidth = .constant(trackEdgeWidth)
        line.lineOpacity = .constant(trackOpacity)
        line.lineCap = .constant(.round)
        try style.addLayer(line, layerPosition: positionBelowAlerts(style))
      }
      if !style.layerExists(withId: selectionLayerID) {
        var ring = CircleLayer(id: selectionLayerID, source: selectionSourceID)
        ring.circleRadius = .constant(13)
        ring.circleOpacity = .constant(0)
        ring.circleStrokeWidth = .constant(2)
        ring.circleStrokeColor = .constant(StyleColor(.white))
        ring.circleStrokeOpacity = .constant(0.85)
        try style.addLayer(ring)
      }
    } catch {
      radarLog("[StormCells] ensureLayers failed: \(error)")
    }
  }

  static func apply(cells: [StormCell], selectedID: String?, on mapView: MapView) {
    guard let style = mapView.mapboxMap, style.isStyleLoaded else { return }
    ensureLayers(on: mapView)
    let tracks = cells.compactMap { cell -> Feature? in
      guard let end = StormCellTrack.endpoint(for: cell) else { return nil }
      return Feature(geometry: LineString([cell.coordinate, end]))
    }
    let selection = cells.filter { $0.id == selectedID }.map {
      Feature(geometry: Point($0.coordinate))
    }
    style.updateGeoJSONSource(
      withId: trackSourceID, data: .featureCollection(FeatureCollection(features: tracks)))
    style.updateGeoJSONSource(
      withId: selectionSourceID, data: .featureCollection(FeatureCollection(features: selection)))
  }

  /// Warnings and lightning stay on top of the motion lines.
  private static func positionBelowAlerts(_ style: MapboxMap) -> LayerPosition? {
    [NWSWarningRadarOverlay.fillLayerID, LightningRadarOverlay.layerID]
      .first { style.layerExists(withId: $0) }
      .map { .below($0) }
  }
}
