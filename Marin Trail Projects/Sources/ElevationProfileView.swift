// Interactive elevation profile: elevation against distance along the route, with significant climbs,
// waypoints, workout sections and the trail under the pointer. Hovering reports the distance so the
// map can show the matching spot, and the map can highlight a spot here.
import AppKit

final class ElevationProfileView: NSView {
    /// Called with meters along the route while hovering, nil when the pointer leaves.
    var onHover: ((Double?) -> Void)?

    private var profile = ElevationProfileData()
    private var route: PlannedRoute?
    private var stats: RouteStats?
    private var highlight: Double?
    private var message = "Plan a route to see its elevation profile."
    private var tracking: NSTrackingArea?

    private let lineColor = NSColor(hex: "#257DE0")!
    private let inset = NSEdgeInsets(top: 46, left: 52, bottom: 34, right: 16)

    override var isFlipped: Bool { true }

    func show(_ profile: ElevationProfileData, route: PlannedRoute, stats: RouteStats) {
        self.profile = profile
        self.route = route
        self.stats = stats
        highlight = nil
        message = profile.isUsable ? "" : "Elevation data isn't available for this route (tiles missing or offline)."
        needsDisplay = true
    }

    func clear(_ text: String = "Plan a route to see its elevation profile.") {
        profile = ElevationProfileData()
        route = nil
        stats = nil
        message = text
        needsDisplay = true
    }

    /// The highlighted spot (meters along the route), for tests.
    var highlightedDistance: Double? { highlight }

    /// Marks a spot from outside (the map), or clears it.
    func setHighlight(_ d: Double?) {
        guard d != highlight else { return }
        highlight = d
        needsDisplay = true
    }

    // MARK: Geometry

    private var plot: NSRect {
        NSRect(x: inset.left, y: inset.top, width: max(10, bounds.width - inset.left - inset.right),
               height: max(10, bounds.height - inset.top - inset.bottom))
    }

    private var yRange: (Double, Double) {
        let lo = profile.heights.min() ?? 0, hi = profile.heights.max() ?? 1
        // At least 30 m of range so flat routes don't look like mountains.
        let pad = max(30 - (hi - lo), 0) / 2 + (hi - lo) * 0.08
        return (lo - pad, hi + pad)
    }

    private func x(_ d: Double) -> CGFloat {
        let total = profile.distances.last ?? 1
        return plot.minX + CGFloat(d / max(total, 1)) * plot.width
    }

    private func y(_ h: Double) -> CGFloat {
        let (lo, hi) = yRange
        return plot.maxY - CGFloat((h - lo) / max(hi - lo, 1)) * plot.height
    }

    private func distance(atX px: CGFloat) -> Double {
        let total = profile.distances.last ?? 0
        return Double(max(0, min(1, (px - plot.minX) / plot.width))) * total
    }

    /// Round tick steps (1, 2, 5 × 10ⁿ) in display units, converted back to meters.
    private func ticks(_ lo: Double, _ hi: Double, perMeter: Double, maxTicks: Int) -> [Double] {
        let span = (hi - lo) * perMeter
        guard span > 0 else { return [] }
        let raw = span / Double(maxTicks)
        let mag = pow(10, floor(log10(raw)))
        let step = [1.0, 2, 5, 10].map { $0 * mag }.first { $0 >= raw } ?? raw
        var out: [Double] = []
        var v = ceil(lo * perMeter / step) * step
        while v <= hi * perMeter + 1e-9 { out.append(v / perMeter); v += step }
        return out
    }

    // MARK: Drawing

    private func text(_ s: String, size: CGFloat = 10, color: NSColor = .secondaryLabelColor, weight: NSFont.Weight = .regular) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }

    override func draw(_ dirtyRect: NSRect) {
        let header = route.map { _ in "Elevation" } ?? "Elevation profile"
        text(header, size: 12, color: .labelColor, weight: .semibold).draw(at: NSPoint(x: 14, y: 8))
        if let s = stats, let g = s.gain, let l = s.loss {
            var summary = "↑ \(Fmt.elevation(g))   ↓ \(Fmt.elevation(l))   \(Fmt.distance(s.distance))"
            if let lo = s.minElevation, let hi = s.maxElevation { summary += "   \(Fmt.elevation(lo)) – \(Fmt.elevation(hi))" }
            text(summary, size: 11).draw(at: NSPoint(x: 86, y: 9))
        }
        guard profile.isUsable, let route else {
            text(message, size: 11).draw(at: NSPoint(x: 14, y: bounds.midY - 6))
            return
        }
        let p = plot
        let perUnit = Fmt.units == .metric ? 1.0 : 3.28084
        let (lo, hi) = yRange

        // Recessive grid and axis labels.
        NSColor(white: 0.88, alpha: 1).setStroke()
        for v in ticks(lo, hi, perMeter: perUnit, maxTicks: 4) {
            let yy = y(v).rounded() + 0.5
            let line = NSBezierPath()
            line.move(to: NSPoint(x: p.minX, y: yy)); line.line(to: NSPoint(x: p.maxX, y: yy))
            line.lineWidth = 0.5
            line.stroke()
            let label = text(Fmt.grouped(Int((v * perUnit).rounded())))
            label.draw(at: NSPoint(x: p.minX - label.size().width - 6, y: yy - 7))
        }
        text(Fmt.elevationUnit).draw(at: NSPoint(x: p.minX - 26, y: p.minY - 16))
        let total = profile.distances.last!
        let distPer = Fmt.units == .metric ? 1 / 1000.0 : 1 / 1609.344
        for v in ticks(0, total, perMeter: distPer, maxTicks: max(2, Int(p.width / 70))) {
            let xx = x(v)
            let n = v * distPer
            let label = text((n == n.rounded() ? String(Int(n)) : String(format: "%.1f", n)) + (v == 0 ? " \(Fmt.distanceUnit)" : ""))
            label.draw(at: NSPoint(x: xx - (v == 0 ? 0 : label.size().width / 2), y: p.maxY + 12))
        }

        // Trail under the pointer: a faint band over its span.
        if let h = highlight, let seg = segment(at: h) {
            let geo = cumulative(route)
            let a = geo[min(seg.start, geo.count - 1)], b = geo[min(seg.end, geo.count - 1)]
            NSColor(white: 0, alpha: 0.05).setFill()
            NSRect(x: x(a), y: p.minY, width: max(1, x(b) - x(a)), height: p.height).fill()
        }

        // Significant climbs: a warm tint behind them.
        for c in profile.climbs {
            NSColor(srgbRed: 0.93, green: 0.27, blue: 0.28, alpha: 0.08).setFill()
            NSRect(x: x(c.start), y: p.minY, width: max(1, x(c.end) - x(c.start)), height: p.height).fill()
        }

        // The area and its line.
        let area = NSBezierPath()
        area.move(to: NSPoint(x: x(0), y: p.maxY))
        for (d, h) in zip(profile.distances, profile.heights) { area.line(to: NSPoint(x: x(d), y: y(h))) }
        area.line(to: NSPoint(x: x(total), y: p.maxY))
        area.close()
        lineColor.withAlphaComponent(0.16).setFill()
        area.fill()
        let line = NSBezierPath()
        for (i, (d, h)) in zip(profile.distances, profile.heights).enumerated() {
            let pt = NSPoint(x: x(d), y: y(h))
            if i == 0 { line.move(to: pt) } else { line.line(to: pt) }
        }
        line.lineWidth = 2
        line.lineJoinStyle = .round
        lineColor.setStroke()
        line.stroke()

        // Label the three biggest climbs.
        for c in profile.climbs.sorted(by: { $0.change > $1.change }).prefix(3) {
            let peak = profile.height(at: c.end) ?? hi
            let label = text("↑\(Fmt.elevation(c.change)) · \(Fmt.grade(c.grade))", size: 9, color: .secondaryLabelColor, weight: .medium)
            let lx = max(p.minX, min(p.maxX - label.size().width, (x(c.start) + x(c.end)) / 2 - label.size().width / 2))
            label.draw(at: NSPoint(x: lx, y: max(p.minY - 2, y(peak) - 14)))
        }

        // Workout sections: a labeled strip under the plot, with 2 px gaps.
        if !route.sections.isEmpty {
            for s in route.sections where s.end > s.start {
                let r = NSRect(x: x(s.start) + 1, y: p.maxY + 2, width: max(1, x(s.end) - x(s.start) - 2), height: 7)
                s.role.color.setFill()
                NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2).fill()
            }
        }

        // Waypoints: S, numbered stops, F.
        let n = route.waypointDistances.count
        for (i, d) in route.waypointDistances.enumerated() {
            let label = i == 0 ? "S" : i == n - 1 ? "F" : "\(i)"
            if i == n - 1 && n > 1 && abs(d - route.waypointDistances[0]) < 1 && total > 1 { continue }
            let xx = x(min(d, total))
            NSColor(white: 0.55, alpha: 1).setStroke()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: xx, y: p.minY)); tick.line(to: NSPoint(x: xx, y: p.maxY))
            tick.setLineDash([2, 3], count: 2, phase: 0)
            tick.lineWidth = 1
            tick.stroke()
            let dot = NSRect(x: xx - 7, y: p.minY - 15, width: 14, height: 14)
            (i == 0 ? NSColor.systemGreen : i == n - 1 ? NSColor.systemRed : NSColor.darkGray).setFill()
            NSBezierPath(ovalIn: dot).fill()
            let t = text(label, size: 8, color: .white, weight: .bold)
            t.draw(at: NSPoint(x: dot.midX - t.size().width / 2, y: dot.minY + 2))
        }

        // Crosshair and tooltip.
        if let h = highlight, let elev = profile.height(at: h) {
            let xx = x(h), yy = y(elev)
            NSColor(white: 0.3, alpha: 0.8).setStroke()
            let cross = NSBezierPath()
            cross.move(to: NSPoint(x: xx, y: p.minY)); cross.line(to: NSPoint(x: xx, y: p.maxY))
            cross.lineWidth = 1
            cross.stroke()
            let dot = NSBezierPath(ovalIn: NSRect(x: xx - 5, y: yy - 5, width: 10, height: 10))
            lineColor.setFill(); dot.fill()
            NSColor.white.setStroke(); dot.lineWidth = 2; dot.stroke()

            var lines = ["\(Fmt.distance(h)) · \(Fmt.elevation(elev))"]
            if let g = profile.grade(at: h) { lines.append("Grade \(Fmt.grade(g))") }
            if let seg = segment(at: h) {
                lines.append([seg.name ?? (seg.kind == .road ? "Unnamed road" : "Unnamed \(seg.kind.label.lowercased())"),
                              seg.kind.label, seg.difficulty?.label].compactMap { $0 }.joined(separator: " · "))
            }
            if let s = route.sections.first(where: { h >= $0.start && h <= $0.end && $0.end > $0.start }) { lines.append(s.label) }
            let body = text(lines.joined(separator: "\n"), size: 10, color: .labelColor)
            let size = body.size()
            var box = NSRect(x: xx + 10, y: p.minY + 4, width: size.width + 12, height: size.height + 8)
            if box.maxX > bounds.maxX - 4 { box.origin.x = xx - 10 - box.width }
            NSColor.white.withAlphaComponent(0.95).setFill()
            let bg = NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5)
            bg.fill()
            NSColor(white: 0.8, alpha: 1).setStroke()
            bg.lineWidth = 0.5
            bg.stroke()
            body.draw(at: NSPoint(x: box.minX + 6, y: box.minY + 4))
        }
    }

    private var cachedCumulative: (PlannedRoute, [Double])?

    private func cumulative(_ route: PlannedRoute) -> [Double] {
        if let c = cachedCumulative, c.0 == route { return c.1 }
        let c = RouteGeometry(route).cumulative
        cachedCumulative = (route, c)
        return c
    }

    /// The route segment at `d` meters.
    func segment(at d: Double) -> RouteSegment? {
        guard let route else { return nil }
        let c = cumulative(route)
        return route.segments.first { c[min($0.start, c.count - 1)] <= d && d <= c[min($0.end, c.count - 1)] }
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(tracking!)
    }

    override func mouseMoved(with event: NSEvent) {
        guard profile.isUsable else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard p.x >= plot.minX - 4, p.x <= plot.maxX + 4 else { return mouseExited(with: event) }
        let d = distance(atX: p.x)
        setHighlight(d)
        onHover?(d)
    }

    override func mouseExited(with event: NSEvent) {
        setHighlight(nil)
        onHover?(nil)
    }
}
