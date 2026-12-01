import AppKit
import MapKit

/// MKMapView with Google-Maps-style trackpad controls:
/// two-finger scroll zooms around the pointer, click-and-drag pans, pinch still zooms.
final class TrailMapView: MKMapView {
    /// Right-click menu for a point in the view (the route planner supplies it).
    var contextMenuProvider: ((NSPoint) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuProvider?(convert(event.locationInWindow, from: nil)) ?? super.menu(for: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let dy = event.scrollingDeltaY
        guard dy != 0 else { return }
        // Trackpads report pixel deltas; mouse wheels report line deltas.
        let sensitivity = event.hasPreciseScrollingDeltas ? 0.006 : 0.12
        let factor = pow(2, -dy * sensitivity)

        let anchorPoint = convert(event.locationInWindow, from: nil)
        let anchor = MKMapPoint(convert(anchorPoint, toCoordinateFrom: self))
        let rect = visibleMapRect

        let minWidth = MKMapPointsPerMeterAtLatitude(centerCoordinate.latitude) * 150
        let newWidth = min(max(rect.width * factor, minWidth), MKMapRect.world.width)
        let scale = newWidth / rect.width
        let newRect = MKMapRect(
            x: anchor.x - (anchor.x - rect.origin.x) * scale,
            y: anchor.y - (anchor.y - rect.origin.y) * scale,
            width: newWidth,
            height: rect.height * scale)
        setVisibleMapRect(newRect, animated: false)
    }
}
