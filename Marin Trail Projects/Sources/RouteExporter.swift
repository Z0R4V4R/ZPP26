// GPX 1.1 export: the full track (with elevations when known), waypoints and workout sections.
import Foundation
import MapKit

enum RouteExporter {
    static func gpx(name: String, description: String, activity: Activity, route: PlannedRoute,
                    waypoints: [Waypoint], profile: ElevationProfileData?) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        func coord(_ v: Double) -> String { String(format: "%.6f", v) }
        let geo = RouteGeometry(route)
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Marin Trail Project" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata>
            <name>\(esc(name))</name>
            <desc>\(esc(description))</desc>
            <time>\(ISO8601DateFormatter().string(from: Date()))</time>
          </metadata>

        """
        for (i, w) in waypoints.enumerated() {
            let label = w.name ?? (i == 0 ? "Start" : i == waypoints.count - 1 && route.waypointDistances.count > 1 ? "Finish" : "Stop \(i)")
            out += "  <wpt lat=\"\(coord(w.lat))\" lon=\"\(coord(w.lon))\"><name>\(esc(label))</name></wpt>\n"
        }
        for s in route.sections where s.role == .work || s.role == .tempo {
            let c = geo.coordinate(at: s.start)
            out += "  <wpt lat=\"\(coord(c.latitude))\" lon=\"\(coord(c.longitude))\"><name>\(esc(s.label)) start</name><type>\(s.role.rawValue)</type></wpt>\n"
        }
        out += "  <trk>\n    <name>\(esc(name))</name>\n    <type>\(activity == .bike ? "mountain_biking" : "running")</type>\n    <trkseg>\n"
        let usable = profile?.isUsable == true
        for (i, c) in geo.coordinates.enumerated() {
            out += "      <trkpt lat=\"\(coord(c.latitude))\" lon=\"\(coord(c.longitude))\">"
            if usable, let h = profile?.height(at: geo.cumulative[i]) { out += "<ele>\(String(format: "%.1f", h))</ele>" }
            out += "</trkpt>\n"
        }
        out += "    </trkseg>\n  </trk>\n</gpx>\n"
        return out
    }

    static func write(_ gpx: String, to url: URL) throws {
        try gpx.data(using: .utf8)!.write(to: url, options: .atomic)
    }

    /// A safe file name from a route name.
    static func fileName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        return (cleaned.isEmpty ? "Route" : cleaned) + ".gpx"
    }
}
