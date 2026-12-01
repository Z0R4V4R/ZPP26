// The route planner: state, map interaction and drawing. MapViewController forwards clicks, drags,
// hover and overlay/annotation requests here while the planner is open. The planner only *reads*
// TrailStore (through a snapshot on the routing queue), so planning can never change a trail.
import AppKit
import MapKit

// MARK: - Map objects

/// A line drawn for the route, above every trail.
final class RouteLine: MKPolyline {
    enum Kind { case casing, main, colored, climb, descent }
    var kind = Kind.main
    var color = NSColor.systemPink
    var width: CGFloat = 5
    var arrows = false
}

/// Route line renderer that can draw direction chevrons along the line.
final class RouteLineRenderer: MKPolylineRenderer {
    var arrows = false

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        super.draw(mapRect, zoomScale: zoomScale, in: context)
        guard arrows, polyline.pointCount >= 2 else { return }
        let spacing = 90 / zoomScale, size = 4.5 / zoomScale
        let pts = polyline.points()
        var carry = spacing / 2
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(1.8 / zoomScale)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let visible = mapRect.insetBy(dx: -spacing, dy: -spacing)
        for i in 1..<polyline.pointCount {
            let a = pts[i - 1], b = pts[i]
            let dx = b.x - a.x, dy = b.y - a.y
            let len = (dx * dx + dy * dy).squareRoot()
            guard len > 0 else { continue }
            var t = carry
            while t < len {
                let p = MKMapPoint(x: a.x + dx * t / len, y: a.y + dy * t / len)
                if visible.contains(p) {
                    let c = point(for: p)
                    let ux = dx / len, uy = dy / len
                    context.move(to: CGPoint(x: c.x - ux * size - uy * size, y: c.y - uy * size + ux * size))
                    context.addLine(to: CGPoint(x: c.x, y: c.y))
                    context.addLine(to: CGPoint(x: c.x - ux * size + uy * size, y: c.y - uy * size - ux * size))
                    context.strokePath()
                }
                t += spacing
            }
            carry = t - len
        }
    }
}

final class RouteMarker: NSObject, MKAnnotation {
    enum Kind: Equatable { case start, finish, startFinish, stop(Int), distance(String), repeatCount(String), hover }
    @objc dynamic var coordinate: CLLocationCoordinate2D
    let kind: Kind
    /// For waypoint markers: which waypoint.
    var waypointIndex: Int?

    init(_ c: CLLocationCoordinate2D, kind: Kind, waypointIndex: Int? = nil) {
        coordinate = c
        self.kind = kind
        self.waypointIndex = waypointIndex
    }

    var image: NSImage {
        switch kind {
        case .start: Self.badge("S", fill: .systemGreen, size: 22)
        case .finish: Self.badge("F", fill: .systemRed, size: 22)
        case .startFinish: Self.badge("S·F", fill: .systemGreen, size: 26)
        case .stop(let n): Self.badge("\(n)", fill: NSColor(white: 0.2, alpha: 1), size: 20)
        case .distance(let s): Self.pill(s, fill: .white, text: .black, size: 9)
        case .repeatCount(let s): Self.pill(s, fill: NSColor(white: 0.15, alpha: 0.9), text: .white, size: 11)
        case .hover:
            NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
                let c = NSBezierPath(ovalIn: r.insetBy(dx: 2, dy: 2))
                NSColor(hex: "#257DE0")!.setFill(); c.fill()
                NSColor.white.setStroke(); c.lineWidth = 2.5; c.stroke()
                return true
            }
        }
    }

    static func badge(_ s: String, fill: NSColor, size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            let c = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
            fill.setFill(); c.fill()
            NSColor.white.setStroke(); c.lineWidth = 2; c.stroke()
            let t = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size * 0.45, weight: .bold),
                                                              .foregroundColor: NSColor.white])
            t.draw(at: NSPoint(x: r.midX - t.size().width / 2, y: r.midY - t.size().height / 2))
            return true
        }
    }

    static func pill(_ s: String, fill: NSColor, text: NSColor, size: CGFloat) -> NSImage {
        let t = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold),
                                                          .foregroundColor: text])
        let sz = NSSize(width: t.size().width + 10, height: t.size().height + 4)
        return NSImage(size: sz, flipped: false) { r in
            let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: r.height / 2, yRadius: r.height / 2)
            fill.setFill(); p.fill()
            NSColor(white: 0.3, alpha: 0.6).setStroke(); p.lineWidth = 1; p.stroke()
            t.draw(at: NSPoint(x: 5, y: 2))
            return true
        }
    }
}

/// A saved place on the map.
final class PlaceAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var location: SavedLocation

    init(_ l: SavedLocation) {
        location = l
        coordinate = l.coordinate
    }

    var title: String? { location.name }

    var image: NSImage {
        let l = location
        let name = NSAttributedString(string: l.name, attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.black,
            .strokeColor: NSColor.white, .strokeWidth: -3])
        let w = max(26, name.size().width + 4)
        return NSImage(size: NSSize(width: w, height: 40), flipped: false) { r in
            let circle = NSRect(x: r.midX - 12, y: 14, width: 24, height: 24)
            let c = NSBezierPath(ovalIn: circle)
            l.nsColor.setFill(); c.fill()
            NSColor.white.setStroke(); c.lineWidth = 2; c.stroke()
            if let sym = NSImage(systemSymbolName: l.symbol, accessibilityDescription: l.name)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .bold).applying(.init(paletteColors: [.white]))) {
                sym.draw(in: NSRect(x: circle.midX - sym.size.width / 2, y: circle.midY - sym.size.height / 2,
                                    width: sym.size.width, height: sym.size.height))
            }
            name.draw(at: NSPoint(x: r.midX - name.size().width / 2, y: 0))
            return true
        }
    }
}

/// Route markers and pins never take mouse events: the map's own recognizers handle clicks and drags.
final class MarkerView: MKAnnotationView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Controller

struct SearchResult {
    var title: String
    var subtitle: String
    var coordinate: CLLocationCoordinate2D
    var locationID: UUID?
}

final class RoutePlannerController: NSObject {
    unowned let vc: MapViewController
    var mapView: TrailMapView { vc.mapView }
    var trails: TrailStore { vc.store }
    let engine = RouteEngine.shared
    let routes = RouteStore()
    let places = LocationStore()
    var interpreter: RouteRequestInterpreter = RuleBasedInterpreter()
    let panel = RoutePlannerPanel()
    let profileView = ElevationProfileView()
    let profilePanel = FloatingPanel()

    private(set) var isActive = false

    // MARK: State

    var settings: PlannerSettings {
        get { routes.settings }
        set { routes.settings = newValue; routes.saveSettings() }
    }
    var activity: Activity { settings.activity }
    var routeType: RouteType { settings.routeType }
    var prefs: RoutePreferences {
        get { activity == .bike ? settings.bikePrefs : settings.runPrefs }
        set { if activity == .bike { settings.bikePrefs = newValue } else { settings.runPrefs = newValue } }
    }
    var workout: WorkoutPlan {
        get { settings.workout }
        set { settings.workout = newValue }
    }

    private(set) var waypoints: [Waypoint] = []
    private(set) var candidates: [RouteCandidate] = []
    private(set) var selected = 0
    var current: RouteCandidate? { candidates.indices.contains(selected) ? candidates[selected] : nil }
    private(set) var geometry: RouteGeometry?
    private(set) var status = "" { didSet { statusIsError = false } }
    /// The status is an error (shown in red) rather than a hint.
    private(set) var statusIsError = false
    private(set) var isBusy = false
    private(set) var interpretation: [String] = []
    /// The saved route on screen, if one was opened (Save then updates it).
    private(set) var openRouteID: UUID?
    private(set) var openRouteStatus: RouteDataStatus?
    /// The route on screen is a workout (recalculating rebuilds the workout).
    private(set) var showingWorkout = false
    /// How the route on screen was made, so Recalculate reproduces it.
    private var lastWasGenerated = false

    enum PickMode { case none, start, stop, destination, dropPin }
    private(set) var pickMode = PickMode.none
    private var undoStack: [[Waypoint]] = []
    private var generation = 0

    private var routeOverlays: [MKOverlay] = []
    private var markers: [RouteMarker] = []
    private var placeAnnotations: [PlaceAnnotation] = []
    private let hover = RouteMarker(CLLocationCoordinate2D(), kind: .hover)
    private var hoverShown = false
    private enum Drag { case waypoint(Int, RouteMarker), insert(Int, RouteMarker), place(UUID, PlaceAnnotation) }
    private var drag: Drag?
    var isDragging: Bool { drag != nil }
    private var placeEditor: NSPopover?

    init(vc: MapViewController) {
        self.vc = vc
        super.init()
        Fmt.units = settings.units
        panel.planner = self
        profileView.onHover = { [weak self] d in self?.profileHovered(d) }
        profilePanel.stack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        profilePanel.stack.addArrangedSubview(profileView)
        profileView.translatesAutoresizingMaskIntoConstraints = false
        profileView.heightAnchor.constraint(equalToConstant: 170).isActive = true
        profileView.widthAnchor.constraint(equalTo: profilePanel.widthAnchor).isActive = true
        panel.isHidden = true
        profilePanel.isHidden = true
        places.onChange = { [weak self] in self?.syncPlaces(); self?.panel.refresh() }
        engine.onGraphReady = { [weak self] in self?.panel.refresh() }
        syncPlaces()
        panel.reloadAll()
    }

    // MARK: Opening and closing

    func setActive(_ on: Bool) {
        guard on != isActive else { return }
        isActive = on
        panel.isHidden = !on
        profilePanel.isHidden = !on
        if on {
            engine.update(trails: trails)
            drawRoute()
            panel.reloadAll()
        } else {
            pickMode = .none
            removeRouteFromMap()
            hideHover()
        }
    }

    /// Trails changed (an edit, undo or revert): the network will be rebuilt before the next route.
    func trailsChanged() {
        if isActive { engine.update(trails: trails) }
        if let id = openRouteID, let r = routes.route(id) { openRouteStatus = RouteStore.status(r, trails: trails) }
        panel.refresh()
    }

    // MARK: Settings from the panel

    func setActivity(_ a: Activity) {
        guard a != activity else { return }
        settings.activity = a
        panel.reloadAll()
        if !waypoints.isEmpty && !showingWorkout { recalculate() }
    }

    func setRouteType(_ t: RouteType) {
        guard t != routeType else { return }
        settings.routeType = t
        showingWorkout = false
        lastWasGenerated = false
        panel.reloadAll()
        recalculate()
    }

    func setUnits(_ u: Units) {
        settings.units = u
        Fmt.units = u
        drawRoute()
        if let c = current { profileView.show(c.profile, route: c.route, stats: c.stats) }
        panel.reloadAll()
    }

    func updatePrefs(_ change: (inout RoutePreferences) -> Void) {
        var p = prefs
        change(&p)
        guard p != prefs else { return }
        prefs = p
        // Preferences reshape manual routes right away; generated ones on the next Generate.
        if !waypoints.isEmpty && !lastWasGenerated && !showingWorkout { recalculate() }
        panel.refresh()
    }

    func updateWorkout(_ change: (inout WorkoutPlan) -> Void) {
        var w = workout
        change(&w)
        workout = w
        panel.refresh()
    }

    func updateDisplay(_ change: (inout PlannerSettings) -> Void) {
        var s = settings
        change(&s)
        settings = s
        drawRoute()
        syncPlaces()
        panel.refresh()
    }

    func setPickMode(_ m: PickMode) {
        pickMode = pickMode == m ? .none : m
        panel.refresh()
    }

    // MARK: Waypoints

    private func setWaypoints(_ w: [Waypoint], recalc: Bool = true) {
        if w != waypoints {
            undoStack.append(waypoints)
            if undoStack.count > 100 { undoStack.removeFirst() }
        }
        waypoints = w
        showingWorkout = false
        lastWasGenerated = false
        if recalc { recalculate() } else { drawRoute(); panel.refresh() }
    }

    var canUndo: Bool { !undoStack.isEmpty }

    func undo() {
        guard let w = undoStack.popLast() else { return }
        waypoints = w
        showingWorkout = false
        lastWasGenerated = false
        recalculate()
    }

    func setStart(_ w: Waypoint) {
        var list = waypoints
        if list.isEmpty { list = [w] } else { list[0] = w }
        setWaypoints(list)
    }

    /// The last waypoint is the destination (point to point) or turnaround (out & back).
    func setDestination(_ w: Waypoint) {
        var list = waypoints
        if list.isEmpty { list = [w] }
        else if list.count == 1 || routeType == .loop { list.append(w) }
        else { list[list.count - 1] = w }
        setWaypoints(list)
    }

    /// A stop before the destination (or at the end of a loop's stops).
    func addStop(_ w: Waypoint) {
        var list = waypoints
        if list.isEmpty { list = [w] }
        else if routeType == .loop || list.count == 1 { list.append(w) }
        else { list.insert(w, at: list.count - 1) }
        setWaypoints(list)
    }

    /// A click on the map: start first, then destination / next stop.
    func appendPoint(_ w: Waypoint) {
        var list = waypoints
        list.append(w)
        setWaypoints(list)
    }

    func removeWaypoint(_ i: Int) {
        guard waypoints.indices.contains(i) else { return }
        var list = waypoints
        list.remove(at: i)
        setWaypoints(list)
    }

    func moveWaypoint(_ i: Int, by delta: Int) {
        let j = i + delta
        guard waypoints.indices.contains(i), waypoints.indices.contains(j) else { return }
        var list = waypoints
        list.swapAt(i, j)
        setWaypoints(list)
    }

    func moveWaypoint(_ i: Int, to c: CLLocationCoordinate2D) {
        guard waypoints.indices.contains(i) else { return }
        var list = waypoints
        list[i] = Waypoint(c, name: nil)
        list[i].id = waypoints[i].id
        setWaypoints(list)
    }

    func insertWaypoint(_ w: Waypoint, at i: Int) {
        var list = waypoints
        list.insert(w, at: max(0, min(i, list.count)))
        setWaypoints(list)
    }

    func clear() {
        generation += 1
        undoStack.append(waypoints)
        waypoints = []
        candidates = []
        geometry = nil
        openRouteID = nil
        openRouteStatus = nil
        showingWorkout = false
        lastWasGenerated = false
        interpretation = []
        status = ""
        isBusy = false
        drawRoute()
        profileView.clear()
        panel.refresh()
    }

    /// Reverses the route on screen (waypoints and geometry) and re-plans it in the new direction.
    func reverse() {
        guard waypoints.count >= 2 || current != nil else { return }
        if showingWorkout, var c = current {
            c.route = c.route.reversed()
            candidates[selected] = c
            reanalyze()
            return
        }
        let list = routeType == .loop ? [waypoints[0]] + waypoints.dropFirst().reversed() : Array(waypoints.reversed())
        setWaypoints(list)
    }

    // MARK: Planning

    private func begin(_ text: String) -> Int {
        generation += 1
        isBusy = true
        status = engine.isReady ? text : "Loading the trail and road network…"
        engine.update(trails: trails)
        panel.refresh()
        return generation
    }

    private var job: PlanJob {
        PlanJob(activity: activity, routeType: routeType, waypoints: waypoints, prefs: prefs, units: settings.units)
    }

    /// Re-plans the route through the current waypoints (or rebuilds the workout).
    func recalculate() {
        if showingWorkout { return buildWorkout() }
        let needed = routeType == .pointToPoint || routeType == .outAndBack || routeType == .loop ? 2 : 1
        guard waypoints.count >= needed else {
            generation += 1
            candidates = []
            geometry = nil
            isBusy = false
            status = waypoints.isEmpty ? "" : routeType == .loop
                ? "Click the map to add stops for your loop, or press Generate Loop."
                : routeType == .outAndBack ? "Click the map to set a turnaround point, or press Generate Out & Back."
                : "Click the map or search to set the destination."
            drawRoute()
            profileView.clear()
            panel.refresh()
            return
        }
        let gen = begin("Planning…")
        let job = self.job
        engine.run({ e, g in try e.planManual(job, g) }) { [weak self] result in
            self?.deliver(result.map { [$0] }, generation: gen, generated: false)
        }
    }

    /// Generates routes from the start using the preferences: loops, out & backs, or a stretched A→B.
    func generate() {
        guard !waypoints.isEmpty else {
            status = "Set a start first: click the map, search for a place, or pick a saved place."
            panel.refresh()
            return
        }
        undoStack.append(waypoints)   // generated routes replace the points; ⌘Z brings them back
        let gen = begin("Finding routes…")
        var job = self.job
        let type = routeType
        if type == .pointToPoint && waypoints.count >= 2 { job.waypoints = [waypoints.first!, waypoints.last!] }
        engine.run({ e, g -> [RouteCandidate] in
            switch type {
            case .loop: return try e.generateLoops(job, g)
            case .outAndBack:
                job.waypoints = [job.waypoints[0]]
                return try e.generateOutAndBack(job, g)
            case .pointToPoint: return try e.generatePointToPoint(job, g)
            }
        }) { [weak self] result in
            self?.deliver(result, generation: gen, generated: true)
        }
    }

    func buildWorkout() {
        guard !waypoints.isEmpty else {
            status = "Set a start first (Plan tab, or click the map)."
            panel.refresh()
            return
        }
        settings.activity = .run
        showingWorkout = true   // so preference changes meanwhile don't replace it with a plain route
        let gen = begin("Building the workout…")
        let plan = workout
        let job = PlanJob(activity: .run, routeType: .loop, waypoints: [waypoints[0]], prefs: settings.runPrefs, units: settings.units)
        engine.run({ e, g in try e.buildWorkout(plan, job: job, g) }) { [weak self] result in
            self?.deliver(result, generation: gen, generated: true, workout: true)
        }
    }

    private func deliver(_ result: Result<[RouteCandidate], Error>, generation gen: Int, generated: Bool, workout: Bool = false) {
        guard gen == generation else { return }   // a newer request superseded this one
        isBusy = false
        switch result {
        case .success(let list):
            candidates = list
            selected = 0
            lastWasGenerated = generated
            showingWorkout = workout
            if let c = list.first, generated {
                waypoints = c.waypoints
                settings.routeType = c.routeType
            }
            status = list.count > 1 ? "\(list.count) options. Pick one below; drag its points to adjust." : ""
            if let note = pendingNote { status = note + (status.isEmpty ? "" : " " + status) }
            pendingNote = nil
            showCurrent()
        case .failure(let error):
            pendingNote = nil
            showingWorkout = false
            candidates = []
            geometry = nil
            status = error.localizedDescription
            statusIsError = true
            drawRoute()
            profileView.clear(error.localizedDescription)
        }
        panel.reloadAll()
    }

    func selectCandidate(_ i: Int) {
        guard candidates.indices.contains(i) else { return }
        selected = i
        waypoints = candidates[i].waypoints
        settings.routeType = candidates[i].routeType
        showCurrent()
        panel.refresh()
    }

    private func showCurrent() {
        guard let c = current else { return }
        geometry = RouteGeometry(c.route)
        drawRoute()
        profileView.show(c.profile, route: c.route, stats: c.stats)
    }

    /// Recomputes statistics for the route on screen (after reversing a workout or opening a saved route).
    private func reanalyze() {
        guard let c = current else { return }
        let gen = begin("Measuring…")
        let act = activity, speed = prefs.speed
        engine.run({ e, _ in e.analyze(c.route, act, speed) }) { [weak self] result in
            guard let self, gen == generation, case .success(let (stats, profile)) = result else { return }
            isBusy = false
            status = ""
            candidates[selected].stats = stats
            candidates[selected].profile = profile
            showCurrent()
            panel.reloadAll()
        }
    }

    // MARK: Natural language

    func generate(fromText text: String) {
        let req = interpreter.interpret(text, activity: activity, prefs: prefs, units: settings.units)
        settings.activity = req.activity
        prefs = req.prefs
        if let t = req.routeType { settings.routeType = t }
        interpretation = req.interpretation
        panel.reloadAll()
        resolveRequestPlaces(req) { [weak self] start, end, note in
            guard let self else { return }
            guard let start else {
                status = note ?? "Couldn't work out where to start."
                panel.refresh()
                return
            }
            if let note { interpretation.append(note) }
            var list = [start]
            if let end { list.append(end) }
            undoStack.append(waypoints)
            waypoints = list
            if let w = req.workout {
                workout = w
                panel.selectTab(.workout)
                buildWorkout()
            } else if req.routeType == .pointToPoint && end != nil && req.prefs.targetDistance == nil
                        && req.prefs.targetDuration == nil {
                recalculate()
            } else {
                if req.routeType == .pointToPoint && end == nil { settings.routeType = .loop }
                generate()
            }
        }
    }

    /// Finds the request's start and end: saved places, trail names, then addresses (Apple Maps search).
    /// No start given → the current start, else a place called Home, else the middle of the map.
    private func resolveRequestPlaces(_ req: RouteRequest,
                                      _ done: @escaping (Waypoint?, Waypoint?, String?) -> Void) {
        func resolve(_ name: String?, fallback: Waypoint?, _ k: @escaping (Waypoint?, String?) -> Void) {
            guard let name else { return k(fallback, nil) }
            if let l = places.match(name) { return k(Waypoint(l.coordinate, name: l.name, locationID: l.id), nil) }
            search(name, includeAddresses: true) { results in
                if let r = results.first { k(Waypoint(r.coordinate, name: r.title, locationID: r.locationID), "“\(name)” → \(r.title)") }
                else { k(nil, "Couldn't find “\(name)”. Add it as a saved place, or set the start on the map.") }
            }
        }
        var fallback = waypoints.first
        var note: String?
        if fallback == nil {
            if let home = places.locations.first(where: { $0.category == .home }) {
                fallback = Waypoint(home.coordinate, name: home.name, locationID: home.id)
                note = "Starting at \(home.name) (your Home place)."
            } else {
                fallback = Waypoint(mapView.centerCoordinate, name: "Map center")
                note = "No start given, so the route starts at the middle of the map. Add a Home place to start there by default."
            }
        }
        resolve(req.startPlace, fallback: fallback) { [weak self] start, startNote in
            guard self != nil else { return }
            guard let start else { return done(nil, nil, startNote) }
            resolve(req.endPlace, fallback: nil) { end, endNote in
                if req.endPlace != nil && end == nil { return done(nil, nil, endNote) }
                done(start, end, [req.startPlace == nil ? note : startNote, endNote].compactMap { $0 }.joined(separator: " ").nilIfEmpty)
            }
        }
    }

    // MARK: Search

    /// Saved places, coordinates and trail names right away; addresses through Apple Maps.
    func search(_ query: String, includeAddresses: Bool = true, completion: @escaping ([SearchResult]) -> Void) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return completion([]) }
        var results: [SearchResult] = []
        if let c = Self.parseCoordinate(q) {
            results.append(SearchResult(title: String(format: "%.5f, %.5f", c.latitude, c.longitude), subtitle: "Coordinates", coordinate: c))
        }
        for l in places.search(q).prefix(5) {
            results.append(SearchResult(title: l.name, subtitle: "Saved place · \(l.category.label)", coordinate: l.coordinate, locationID: l.id))
        }
        // Trails: the named segment nearest the middle of the map.
        let center = MKMapPoint(mapView.centerCoordinate)
        var byName: [String: (LoadedTrail, Double)] = [:]
        for t in trails.trails {
            guard let name = t.trail.name, name.localizedCaseInsensitiveContains(q) else { continue }
            let d = TrailStore.project(center, onto: t.mapPoints).distance
            if d < (byName[name]?.1 ?? .infinity) { byName[name] = (t, d) }
        }
        for (name, (t, _)) in byName.sorted(by: { $0.value.1 < $1.value.1 }).prefix(6) {
            let mid = t.mapPoints[t.mapPoints.count / 2].coordinate
            results.append(SearchResult(title: name, subtitle: "Trail · \(t.trail.cat.label)", coordinate: mid))
        }
        guard includeAddresses else { return completion(results) }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = q
        request.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 38.02, longitude: -122.65),
                                            span: MKCoordinateSpan(latitudeDelta: 0.55, longitudeDelta: 0.6))
        MKLocalSearch(request: request).start { response, _ in
            for item in response?.mapItems.prefix(6) ?? [] {
                let pm = item.placemark
                let address = [pm.subThoroughfare, pm.thoroughfare, pm.locality].compactMap { $0 }.joined(separator: " ")
                results.append(SearchResult(title: item.name ?? address, subtitle: address.isEmpty ? "Address" : address,
                                            coordinate: pm.coordinate))
            }
            completion(results)
        }
    }

    /// "37.9, -122.6", "37.9 -122.6" or "37°54'N 122°36'W"-style decimal pairs.
    static func parseCoordinate(_ s: String) -> CLLocationCoordinate2D? {
        let nums = s.replacingOccurrences(of: #"[°NnEe]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(\d)\s*[Ww]"#, with: "$1 W", options: .regularExpression)
        let re = try! NSRegularExpression(pattern: #"^\s*(-?\d{1,2}(?:\.\d+)?)\s*[, ]\s*(-?\d{1,3}(?:\.\d+)?)\s*(W)?\s*$"#)
        guard let m = re.firstMatch(in: nums, range: NSRange(nums.startIndex..., in: nums)),
              let a = Range(m.range(at: 1), in: nums), let b = Range(m.range(at: 2), in: nums),
              let lat = Double(nums[a]), var lon = Double(nums[b]) else { return nil }
        if m.range(at: 3).location != NSNotFound { lon = -abs(lon) }
        guard abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    // MARK: Saved routes

    /// Saves the route on screen. If it was opened from the library, `asNew` decides update vs. copy.
    @discardableResult
    func saveCurrent(name: String, notes: String, collection: String?, asNew: Bool) -> SavedRoute? {
        guard let c = current else { return nil }
        var r = SavedRoute(name: name, notes: notes, activity: showingWorkout ? .run : activity, routeType: c.routeType,
                           waypoints: waypoints, route: c.route, distance: c.stats.distance, gain: c.stats.gain,
                           loss: c.stats.loss, minElevation: c.stats.minElevation, maxElevation: c.stats.maxElevation,
                           preferences: prefs, workout: showingWorkout ? workout : nil, favorite: false, collection: collection,
                           trails: RouteStore.refs(c.route, trails: trails))
        if !asNew, let id = openRouteID, let old = routes.route(id) {
            r.id = id
            r.created = old.created
            r.favorite = old.favorite
        }
        routes.save(r)
        openRouteID = r.id
        openRouteStatus = .current
        panel.reloadAll()
        return r
    }

    /// Shows a saved route exactly as saved (its stored geometry), then measures it.
    func open(_ id: UUID) {
        guard let r = routes.route(id) else { return }
        generation += 1
        settings.activity = r.activity
        settings.routeType = r.routeType
        prefs = r.preferences
        if let w = r.workout { workout = w }
        waypoints = r.waypoints
        undoStack = []
        showingWorkout = r.workout != nil
        lastWasGenerated = true
        openRouteID = r.id
        openRouteStatus = RouteStore.status(r, trails: trails)
        var stats = RouteStats()
        stats.distance = r.distance
        stats.gain = r.gain
        stats.loss = r.loss
        candidates = [RouteCandidate(route: r.route, stats: stats, profile: ElevationProfileData(), waypoints: r.waypoints,
                                     routeType: r.routeType, title: r.name, explanation: "")]
        selected = 0
        status = ""
        showCurrent()
        reanalyze()
        mapView.setVisibleMapRect(boundingRect(r.route), edgePadding: NSEdgeInsets(top: 60, left: 60, bottom: 220, right: 380), animated: false)
        panel.selectTab(.plan)
    }

    /// Shown with the next generated result (why the points changed).
    private var pendingNote: String?

    /// Whether you've asked for a distance or time (so Recalculate should fit the route to it).
    var hasDistanceTarget: Bool {
        let p = prefs
        return p.targetDistance != nil || p.minDistance != nil || p.maxDistance != nil || p.targetDuration != nil
            || (routeType == .outAndBack && p.turnaroundDistance != nil)
    }

    /// The Recalculate button. With a distance or time target, the route is re-planned from the start
    /// (and destination, point to point) to fit it; stops in between are replaced and ⌘Z brings them
    /// back. Without a target it re-routes through the current points.
    func recalculateToPreferences() {
        if showingWorkout { return buildWorkout() }
        let canFit = routeType == .pointToPoint ? waypoints.count >= 2 : !waypoints.isEmpty
        if hasDistanceTarget && canFit {
            let stops = waypoints.count - (routeType == .pointToPoint ? 2 : 1)
            pendingNote = "Re-planned to fit your target" + (stops > 0 ? "; your \(stops == 1 ? "stop was" : "\(stops) stops were") replaced (⌘Z brings \(stops == 1 ? "it" : "them") back)." : ".")
            return generate()
        }
        lastWasGenerated = false
        recalculate()
    }

    /// Re-plans an opened saved route on today's trail data (keeps the saved copy until you save).
    func recalculateOpened() {
        lastWasGenerated = false
        recalculate()
    }

    func exportGPX(to url: URL, name: String) throws {
        guard let c = current else { throw RouteError.nothingFound("There's no route to export.") }
        let notes = c.explanation.isEmpty ? (routes.route(openRouteID ?? UUID())?.notes ?? "") : c.explanation
        try RouteExporter.write(RouteExporter.gpx(name: name, description: notes, activity: activity, route: c.route,
                                                  waypoints: waypoints, profile: c.profile), to: url)
    }

    func exportSaved(_ id: UUID, to url: URL) throws {
        guard let r = routes.route(id) else { return }
        try RouteExporter.write(RouteExporter.gpx(name: r.name, description: r.notes, activity: r.activity, route: r.route,
                                                  waypoints: r.waypoints, profile: nil), to: url)
    }

    private func boundingRect(_ route: PlannedRoute) -> MKMapRect {
        var coords = route.coordinates
        return MKPolyline(coordinates: &coords, count: coords.count).boundingMapRect
    }

    func zoomToRoute(animated: Bool = true) {
        guard let c = current else { return }
        mapView.setVisibleMapRect(boundingRect(c.route), edgePadding: NSEdgeInsets(top: 60, left: 380, bottom: 240, right: 380), animated: animated)
    }

    // MARK: Places

    @discardableResult
    func addPlace(at c: CLLocationCoordinate2D, name: String = "New place", category: PlaceCategory = .custom,
                  edit: Bool = true) -> SavedLocation {
        let l = places.add(SavedLocation(name: name, category: category, coordinate: c))
        lookUpAddress(l.id)
        if edit { editPlace(l.id) }
        return l
    }

    /// Fills in a place's street address from Apple's geocoder (needs a network connection).
    func lookUpAddress(_ id: UUID) {
        guard let l = places.location(id) else { return }
        CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: l.lat, longitude: l.lon)) { [weak self] marks, _ in
            guard let pm = marks?.first else { return }
            let address = [[pm.subThoroughfare, pm.thoroughfare].compactMap { $0 }.joined(separator: " "), pm.locality ?? ""]
                .filter { !$0.isEmpty }.joined(separator: ", ")
            guard !address.isEmpty else { return }
            self?.places.update(id) { if $0.address == nil { $0.address = address } }
        }
    }

    func editPlace(_ id: UUID) {
        guard let l = places.location(id) else { return }
        placeEditor?.close()
        let editor = PlaceEditorViewController(location: l, planner: self)
        let pop = NSPopover()
        pop.contentViewController = editor
        pop.behavior = .transient
        placeEditor = pop
        let p = mapView.convert(l.coordinate, toPointTo: mapView)
        if mapView.bounds.contains(p) {
            pop.show(relativeTo: NSRect(x: p.x - 4, y: p.y + 10, width: 8, height: 8), of: mapView, preferredEdge: .maxY)
        } else {
            pop.show(relativeTo: panel.bounds, of: panel, preferredEdge: .minX)
        }
    }

    func waypoint(for l: SavedLocation) -> Waypoint { Waypoint(l.coordinate, name: l.name, locationID: l.id) }

    func showPlace(_ id: UUID) {
        guard let l = places.location(id) else { return }
        let r = MKMapRect(origin: MKMapPoint(l.coordinate), size: MKMapSize(width: 0, height: 0))
        mapView.setVisibleMapRect(r.insetBy(dx: -1500, dy: -1500), animated: true)
    }

    private func syncPlaces() {
        mapView.removeAnnotations(placeAnnotations)
        placeAnnotations = settings.showPlaces ? places.locations.map(PlaceAnnotation.init) : []
        mapView.addAnnotations(placeAnnotations)
    }

    // MARK: Drawing

    private func removeRouteFromMap() {
        mapView.removeOverlays(routeOverlays)
        mapView.removeAnnotations(markers)
        routeOverlays = []
        markers = []
    }

    /// Puts the route, its markers and the waypoints on the map (above every trail).
    func drawRoute() {
        removeRouteFromMap()
        guard isActive else { return }
        var overlays: [MKOverlay] = []
        if let c = current, let geo = geometry, settings.showRoute, geo.coordinates.count >= 2 {
            func line(_ coords: [CLLocationCoordinate2D], _ kind: RouteLine.Kind, _ color: NSColor, _ width: CGFloat,
                      arrows: Bool = false) -> RouteLine {
                var cs = coords
                let l = RouteLine(coordinates: &cs, count: cs.count)
                l.kind = kind; l.color = color; l.width = width; l.arrows = arrows
                return l
            }
            if settings.highlightClimbs {
                for s in c.profile.climbs { overlays.append(line(geo.slice(from: s.start, to: s.end), .climb, NSColor(hex: "#EC4647")!.withAlphaComponent(0.35), 16)) }
                for s in c.profile.descents { overlays.append(line(geo.slice(from: s.start, to: s.end), .descent, NSColor(hex: "#257DE0")!.withAlphaComponent(0.3), 16)) }
            }
            overlays.append(line(geo.coordinates, .casing, .white, 9))
            if !c.route.sections.isEmpty {
                for s in c.route.sections where s.end - s.start > 1 {
                    overlays.append(line(geo.slice(from: s.start, to: s.end), .colored, s.role.color, 5, arrows: settings.arrows))
                }
            } else if settings.gradientColors && c.profile.isUsable {
                overlays += gradientLines(c.profile, geo).map { line($0.0, .colored, $0.1, 5, arrows: settings.arrows) }
            } else {
                overlays.append(line(geo.coordinates, .main, NSColor(hex: "#D6247A")!, 5, arrows: settings.arrows))
            }
            if settings.distanceMarkers {
                let unit = settings.units == .metric ? 1000.0 : 1609.344
                let every = geo.length / unit > 30 ? 5.0 : 1
                var d = unit * every
                while d < geo.length - unit * 0.3 {
                    markers.append(RouteMarker(geo.coordinate(at: d), kind: .distance(String(Int((d / unit).rounded())))))
                    d += unit * every
                }
            }
            for r in c.route.repeats {
                markers.append(RouteMarker(CLLocationCoordinate2D(latitude: r.lat, longitude: r.lon), kind: .repeatCount(r.label)))
            }
        }
        // Waypoints: S, numbered stops, F (a loop's start is also its finish).
        let loop = routeType == .loop
        for (i, w) in waypoints.enumerated() {
            let kind: RouteMarker.Kind = i == 0 ? (loop && waypoints.count > 1 ? .startFinish : .start)
                : i == waypoints.count - 1 && !loop ? .finish : .stop(i)
            markers.append(RouteMarker(w.coordinate, kind: kind, waypointIndex: i))
        }
        routeOverlays = overlays
        for o in overlays { mapView.addOverlay(o, level: .aboveLabels) }
        mapView.addAnnotations(markers)
    }

    /// The route split into runs of similar grade: blue descents, gray flat, red climbs.
    private func gradientLines(_ p: ElevationProfileData, _ geo: RouteGeometry) -> [([CLLocationCoordinate2D], NSColor)] {
        func bucket(_ g: Double) -> Int { g < -0.08 ? 0 : g < -0.03 ? 1 : g <= 0.03 ? 2 : g <= 0.08 ? 3 : 4 }
        let colors = ["#1D5FB8", "#7FB0E8", "#9A9A9A", "#F0937E", "#C0282D"].map { NSColor(hex: $0)! }
        var out: [([CLLocationCoordinate2D], NSColor)] = []
        var start = 0.0, current = -1
        for (i, d) in p.distances.enumerated() {
            let g = p.grade(at: d) ?? 0
            let b = bucket(g)
            if current == -1 { current = b }
            if b != current || i == p.distances.count - 1 {
                out.append((geo.slice(from: start, to: d), colors[current]))
                start = d
                current = b
            }
        }
        return out.filter { $0.0.count >= 2 }
    }

    func renderer(for overlay: MKOverlay) -> MKOverlayRenderer? {
        guard let l = overlay as? RouteLine else { return nil }
        let r = RouteLineRenderer(polyline: l)
        r.strokeColor = l.color
        r.lineWidth = l.width
        r.lineCap = .round
        r.lineJoin = .round
        r.arrows = l.arrows
        return r
    }

    func view(for annotation: MKAnnotation, in mapView: MKMapView) -> MKAnnotationView? {
        if let m = annotation as? RouteMarker {
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: "route") ?? MarkerView(annotation: m, reuseIdentifier: "route")
            v.annotation = m
            v.image = m.image
            v.displayPriority = .required
            v.collisionMode = .circle
            v.centerOffset = .zero
            v.zPriority = m.kind == .hover ? .max : .defaultSelected
            return v
        }
        if let p = annotation as? PlaceAnnotation {
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: "place") ?? MarkerView(annotation: p, reuseIdentifier: "place")
            v.annotation = p
            v.image = p.image
            v.centerOffset = CGPoint(x: 0, y: -6)
            v.displayPriority = .required
            return v
        }
        return nil
    }

    // MARK: Mouse

    private func screenDistance(_ c: CLLocationCoordinate2D, _ p: NSPoint) -> CGFloat {
        let q = mapView.convert(c, toPointTo: mapView)
        return hypot(q.x - p.x, q.y - p.y)
    }

    func waypointIndex(at p: NSPoint) -> Int? {
        markers.filter { $0.waypointIndex != nil }
            .map { ($0.waypointIndex!, screenDistance($0.coordinate, p)) }
            .filter { $0.1 <= 12 }.min { $0.1 < $1.1 }?.0
    }

    func place(at p: NSPoint) -> PlaceAnnotation? {
        placeAnnotations.map { ($0, screenDistance($0.coordinate, p)) }.filter { $0.1 <= 14 }.min { $0.1 < $1.1 }?.0
    }

    /// Meters along the route under the point, if it's within 8 px of the line.
    func routeDistance(at p: NSPoint) -> Double? {
        guard let geo = geometry, settings.showRoute else { return nil }
        let perPixel = mapView.visibleMapRect.width / mapView.bounds.width
        let hit = geo.project(mapPoint(p))
        return hit.offTrack / perPixel <= 8 ? hit.distance : nil
    }

    private func mapPoint(_ p: NSPoint) -> MKMapPoint { MKMapPoint(mapView.convert(p, toCoordinateFrom: mapView)) }

    /// A click while planning: drop a pin, remove a point (⌥), open a saved place, or add a point.
    func handleClick(at p: NSPoint, option: Bool) {
        let c = mapView.convert(p, toCoordinateFrom: mapView)
        if pickMode == .dropPin {
            pickMode = .none
            addPlace(at: c)
            panel.refresh()
            return
        }
        if option, let i = waypointIndex(at: p) { return removeWaypoint(i) }
        if let pin = place(at: p), pickMode == .none { return showPlaceMenu(pin, at: p) }
        let w = Waypoint(c)
        switch pickMode {
        case .start: setStart(w)
        case .destination: setDestination(w)
        case .stop: addStop(w)
        case .dropPin: break
        case .none:
            if showingWorkout { setStart(w) } else { appendPoint(w) }
        }
        pickMode = .none
        panel.refresh()
    }

    /// Clicking a saved place: use it in the route, or edit it.
    func showPlaceMenu(_ pin: PlaceAnnotation, at p: NSPoint) {
        let l = pin.location
        let menu = NSMenu()
        func item(_ title: String, _ action: @escaping () -> Void) {
            let i = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
            let a = MenuAction(action)
            i.target = a
            i.representedObject = a
            menu.addItem(i)
        }
        let header = NSMenuItem(title: l.name + (l.address.map { " — \($0)" } ?? ""), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if isActive {
            item("Start Here") { [weak self] in self?.setStart(self!.waypoint(for: l)) }
            item("Add as Stop") { [weak self] in self?.addStop(self!.waypoint(for: l)) }
            item(routeType == .outAndBack ? "Turn Around Here" : "Go Here (Destination)") { [weak self] in self?.setDestination(self!.waypoint(for: l)) }
            menu.addItem(.separator())
        }
        item("Edit Place…") { [weak self] in self?.editPlace(l.id) }
        item("Delete Place") { [weak self] in self?.places.delete(l.id) }
        menu.popUp(positioning: nil, at: p, in: mapView)
    }

    /// Right-click on the map.
    func contextMenu(at p: NSPoint) -> NSMenu {
        let c = mapView.convert(p, toCoordinateFrom: mapView)
        let menu = NSMenu()
        func item(_ title: String, _ action: @escaping () -> Void) {
            let i = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
            let a = MenuAction(action)
            i.target = a
            i.representedObject = a
            menu.addItem(i)
        }
        if !isActive { item("Plan a Route From Here") { [weak self] in self?.vc.toggleRoutePlanner(nil); self?.setStart(Waypoint(c)) } }
        else {
            item("Start Here") { [weak self] in self?.setStart(Waypoint(c)) }
            item("Add Stop Here") { [weak self] in self?.addStop(Waypoint(c)) }
            item(routeType == .outAndBack ? "Turn Around Here" : "Go Here (Destination)") { [weak self] in self?.setDestination(Waypoint(c)) }
            item("Generate Loop From Here") { [weak self] in
                guard let self else { return }
                settings.routeType = .loop
                waypoints = [Waypoint(c)]
                generate()
            }
            if let i = waypointIndex(at: p) { item("Remove This Point") { [weak self] in self?.removeWaypoint(i) } }
        }
        menu.addItem(.separator())
        item("Save Place Here…") { [weak self] in self?.addPlace(at: c) }
        return menu
    }

    /// Drags that start on a waypoint, a pin or the route line (to add a stop there).
    func canBeginDrag(at p: NSPoint) -> Bool {
        if waypointIndex(at: p) != nil { return true }
        if place(at: p) != nil { return true }
        return !showingWorkout && routeDistance(at: p) != nil
    }

    func handleDrag(_ gesture: NSPanGestureRecognizer) {
        let location = gesture.location(in: mapView)
        let c = mapView.convert(location, toCoordinateFrom: mapView)
        switch gesture.state {
        case .began:
            let moved = gesture.translation(in: mapView)
            let start = NSPoint(x: location.x - moved.x, y: location.y - moved.y)
            if let i = waypointIndex(at: start), let m = markers.first(where: { $0.waypointIndex == i }) {
                drag = .waypoint(i, m)
            } else if let pin = place(at: start) {
                drag = .place(pin.location.id, pin)
            } else if let d = routeDistance(at: start), let c0 = current {
                // Which leg: the first waypoint distance past this point.
                let leg = c0.route.waypointDistances.firstIndex { $0 >= d } ?? waypoints.count
                let m = RouteMarker(c, kind: .stop(leg), waypointIndex: nil)
                mapView.addAnnotation(m)
                markers.append(m)
                drag = .insert(max(1, min(leg, waypoints.count)), m)
            } else { return }
            fallthrough
        case .changed:
            switch drag {
            case let .waypoint(i, m):
                m.coordinate = c
                var neighbors: [CLLocationCoordinate2D] = []
                if i > 0 { neighbors.append(waypoints[i - 1].coordinate) } else if routeType == .loop, waypoints.count > 1 { neighbors.append(waypoints.last!.coordinate) }
                neighbors.append(c)
                if i + 1 < waypoints.count { neighbors.append(waypoints[i + 1].coordinate) } else if routeType == .loop && i > 0 { neighbors.append(waypoints[0].coordinate) }
                vc.showDragPreview(neighbors)
            case let .insert(leg, m):
                m.coordinate = c
                var neighbors = [waypoints[leg - 1].coordinate, c]
                if leg < waypoints.count { neighbors.append(waypoints[leg].coordinate) } else if routeType == .loop { neighbors.append(waypoints[0].coordinate) }
                vc.showDragPreview(neighbors)
            case let .place(_, pin):
                pin.coordinate = c
            case nil: break
            }
        case .ended:
            vc.showDragPreview([])
            let d = drag
            drag = nil
            switch d {
            case let .waypoint(i, _): moveWaypoint(i, to: c)
            case let .insert(leg, _): insertWaypoint(Waypoint(c), at: leg)
            case let .place(id, _): places.move(id, to: c); lookUpAddress(id)
            case nil: break
            }
        default:
            vc.showDragPreview([])
            drag = nil
            drawRoute()
            syncPlaces()
        }
    }

    // MARK: Hover

    func mouseMoved(_ p: NSPoint?) {
        guard isActive, drag == nil, let p, let d = routeDistance(at: p), let geo = geometry else {
            if hoverShown && !profileHovering { hideHover() }
            return
        }
        showHover(geo.coordinate(at: d))
        profileView.setHighlight(d)
    }

    private var profileHovering = false

    private func profileHovered(_ d: Double?) {
        profileHovering = d != nil
        guard let d, let geo = geometry else { return hideHover() }
        showHover(geo.coordinate(at: d))
    }

    private func showHover(_ c: CLLocationCoordinate2D) {
        hover.coordinate = c
        if !hoverShown { mapView.addAnnotation(hover); hoverShown = true }
    }

    private func hideHover() {
        if hoverShown { mapView.removeAnnotation(hover); hoverShown = false }
        if !profileHovering { profileView.setHighlight(nil) }
    }

    /// The current hover marker spot, for tests.
    var hoverCoordinate: CLLocationCoordinate2D? { hoverShown ? hover.coordinate : nil }

    func cancel() {
        if pickMode != .none { pickMode = .none; panel.refresh() }
    }
}

/// Lets a closure be an NSMenuItem action.
final class MenuAction: NSObject {
    let block: () -> Void
    init(_ block: @escaping () -> Void) { self.block = block }
    @objc func run() { block() }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
