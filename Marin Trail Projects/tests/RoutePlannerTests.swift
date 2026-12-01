// Route planner checks: the routing graph's connection rules (on a small synthetic network), then the
// planner driven through the real app with the real trail and road data. Compiled only with -D SELFTEST.
import AppKit
import MapKit

extension SelfTest {
    /// Runs steps in order; each calls `next` when done (possibly after waiting).
    func steps(_ list: [(@escaping () -> Void) -> Void], then done: @escaping () -> Void) {
        guard let first = list.first else { return done() }
        first { [self] in steps(Array(list.dropFirst()), then: done) }
    }

    /// Polls until `cond` holds (or the timeout passes), then continues.
    func waitFor(_ what: String, timeout: Double = 20, _ cond: @escaping () -> Bool, then: @escaping () -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        func poll() {
            if cond() { return then() }
            if Date() > deadline { check(false, "timed out waiting for \(what)"); return then() }
            after(0.1, poll)
        }
        poll()
    }

    func meters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        MKMapPoint(a).distance(to: MKMapPoint(b))
    }

    func testRoutePlanner() {
        testGraphRules()
        testParser()
        let p = vc.planner!
        let store = vc.store
        /// Trails without the climbing numbers the store fills in on its own in the background.
        func snapshot() -> [Trail] { store.trails.map { var t = $0.trail; t.up = nil; t.down = nil; return t } }
        let trailsBefore = snapshot()
        let revisionBefore = store.revision
        if !vc.editMode { vc.toggleEditMode(nil) }
        vc.toggleRoutePlanner(nil)
        check(p.isActive && !vc.editMode, "Route Planner turns on and turns edit mode off")
        check(!p.panel.isHidden && !p.profilePanel.isHidden, "planner sidebar and elevation profile are shown")
        p.updatePrefs { $0 = RoutePreferences() }
        p.setActivity(.bike)
        p.setRouteType(.pointToPoint)
        p.clear()

        // Two points in Mill Valley, ~1.3 km apart.
        let a = CLLocationCoordinate2D(latitude: 37.9060, longitude: -122.5450)
        let b = CLLocationCoordinate2D(latitude: 37.8985, longitude: -122.5345)
        var rect = MKPolyline(coordinates: [a, b], count: 2).boundingMapRect
        rect = rect.insetBy(dx: -rect.width * 0.8, dy: -rect.height * 0.8)
        var firstDistance = 0.0
        steps([
            { next in self.vc.mapView.setVisibleMapRect(rect, animated: false); self.after(0.5, next) },
            { next in self.waitFor("routing network", timeout: 60, { p.engine.isReady }, then: next) },
            { next in
                self.click(self.screenPoint(a))
                self.after(0.4) {
                    self.click(self.screenPoint(b))
                    self.waitFor("first route", { p.current != nil && !p.isBusy }, then: next)
                }
            },
            { next in
                self.check(p.waypoints.count == 2, "two map clicks make a start and a destination (\(p.waypoints.count))")
                guard let c = p.current else { self.check(false, "a route is planned"); return next() }
                let straight = self.meters(a, b)
                firstDistance = c.stats.distance
                self.check(c.stats.distance >= straight, "route follows the network, not a straight line (\(Int(c.stats.distance)) m ≥ \(Int(straight)) m)")
                let coords = c.route.coordinates
                self.check(self.meters(coords.first!, a) < 400 && self.meters(coords.last!, b) < 400, "route starts and ends at the clicked points")
                self.check(abs(c.route.length - RouteGeometry(c.route).length) < 2, "statistics use the route geometry (segments add up to the track length)")
                self.check(c.route.segments.allSatisfy { [.confirmed, .assumed].contains($0.access.level) },
                           "bike route uses only bike-legal lines")
                self.checkElevation(c, pointToPoint: true)
                self.check(store.revision == revisionBefore, "clicking the map while planning doesn't touch the trails")
                next()
            },
            { next in
                // Hover sync: map → profile, and profile → map.
                guard let geo = p.geometry else { return next() }
                let mid = geo.coordinate(at: geo.length / 2)
                p.mouseMoved(self.screenPoint(mid))
                self.check(p.hoverCoordinate.map { self.meters($0, mid) < 30 } ?? false
                           && p.profileView.highlightedDistance.map { abs($0 - geo.length / 2) < 60 } ?? false,
                           "hovering the route marks the same spot on the elevation profile")
                p.profileView.onHover?(geo.length / 4)
                self.check(p.hoverCoordinate.map { self.meters($0, geo.coordinate(at: geo.length / 4)) < 1 } ?? false,
                           "hovering the profile moves the marker along the route")
                p.profileView.onHover?(nil)
                p.mouseMoved(nil)
                next()
            },
            { next in
                // Drag the destination 70 px.
                let from = self.screenPoint(p.waypoints[1].coordinate)
                self.dragEvents(from: from, to: NSPoint(x: from.x + 70, y: from.y - 40))
                self.after(0.8) { self.waitFor("route after drag", { !p.isBusy }, then: next) }
            },
            { next in
                self.check(p.waypoints.count == 2 && self.meters(p.waypoints[1].coordinate, b) > 30,
                           "dragging a waypoint moves it")
                self.check(p.current.map { abs($0.stats.distance - firstDistance) > 1 } ?? false,
                           "the route recalculates after a drag")
                // Drag the route line itself: inserts a stop.
                guard let geo = p.geometry else { return next() }
                let on = self.screenPoint(geo.coordinate(at: geo.length * 0.45))
                self.dragEvents(from: on, to: NSPoint(x: on.x - 50, y: on.y + 50))
                self.after(0.8) { self.waitFor("route after insert", { !p.isBusy }, then: next) }
            },
            { next in
                self.check(p.waypoints.count == 3, "dragging the route line inserts a stop (\(p.waypoints.count) points)")
                let middle = p.waypoints[1].id
                p.moveWaypoint(1, by: 1)
                self.check(p.waypoints[2].id == middle, "waypoints can be reordered")
                p.moveWaypoint(2, by: -1)
                self.waitFor("route after reorder", { !p.isBusy }) {
                    let pt = self.screenPoint(p.waypoints[1].coordinate)
                    self.post(.leftMouseDown, pt, flags: .option); self.post(.leftMouseUp, pt, flags: .option)
                    self.after(0.6) { self.waitFor("route after delete", { !p.isBusy }, then: next) }
                }
            },
            { next in
                self.check(p.waypoints.count == 2, "⌥-click removes a waypoint")
                p.undo()
                self.check(p.waypoints.count == 3, "⌘Z restores the removed waypoint")
                self.waitFor("route after undo", { !p.isBusy }, then: next)
            },
            { next in
                // Running uses pedestrian access: the same points may use hiking-only trails.
                p.setActivity(.run)
                self.waitFor("run route", { !p.isBusy && p.current != nil }) {
                    self.check(p.current?.route.segments.allSatisfy { ![.prohibited, .closed].contains($0.access.level) } ?? false,
                               "run route uses only lines open on foot")
                    p.setActivity(.bike)
                    self.waitFor("bike route again", { !p.isBusy }, then: next)
                }
            },
            { next in self.testLoopsAndOutAndBack(next) },
            { next in self.testWorkouts(next) },
            { next in self.testPlacesAndLibrary(next) },
            { next in
                // For the planner snapshot: a generated ride with its statistics and profile.
                guard !(ProcessInfo.processInfo.environment["MARINTRAIL_PLANNER_SNAPSHOT"] ?? "").isEmpty else { return next() }
                p.setActivity(.bike)
                p.setRouteType(.loop)
                p.updatePrefs { $0.targetDistance = 16_000; $0.targetGain = 400 }
                p.updateDisplay { $0.highlightClimbs = true }
                p.generate()
                self.waitFor("snapshot route", timeout: 30, { !p.isBusy }, then: next)
            },
        ]) { [self] in
            // MARINTRAIL_PLANNER_SNAPSHOT=/tmp/x.png: picture of the planner (map tiles may be blank).
            if let path = ProcessInfo.processInfo.environment["MARINTRAIL_PLANNER_SNAPSHOT"], !path.isEmpty {
                p.panel.selectTab(.plan)
                p.zoomToRoute(animated: false)
                // Give MapKit time to draw tiles and the route overlay.
                return after(4) { [self] in
                    let v = window.contentView!
                    if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                    finishPlannerTests(trailsBefore, snapshot)
                }
            }
            finishPlannerTests(trailsBefore, snapshot)
        }
    }

    func finishPlannerTests(_ trailsBefore: [Trail], _ snapshot: () -> [Trail]) {
        let p = vc.planner!
        let store = vc.store
        do {
            vc.toggleRoutePlanner(nil)
            check(!p.isActive, "Route Planner turns off")
            // The only trail change in the planner tests is the deliberate one in testPlacesAndLibrary (undone).
            check(snapshot() == trailsBefore, "planning routes never changed a trail")
            let now = snapshot()
            if now != trailsBefore {
                print("DIAG counts \(now.count) vs \(trailsBefore.count)")
                for (x, y) in zip(now, trailsBefore) where x != y {
                    print("DIAG \(x.id) vs \(y.id): up \(String(describing: x.up))/\(String(describing: y.up)) closed \(String(describing: x.closed))/\(String(describing: y.closed)) edited \(String(describing: x.edited))/\(String(describing: y.edited)) pts \(x.pts == y.pts)")
                    break
                }
            }
            finish()
        }
    }

    func checkElevation(_ c: RouteCandidate, pointToPoint: Bool) {
        let prof = c.profile
        guard prof.isUsable, let gain = c.stats.gain, let loss = c.stats.loss else {
            return check(false, "elevation profile is available")
        }
        let raw = zip(prof.rawHeights, prof.rawHeights.dropFirst()).reduce(0) { $0 + max(0, $1.1 - $1.0) }
        check(gain <= raw + 0.01, "elevation smoothing never adds climbing (\(Int(gain)) m ≤ raw \(Int(raw)) m)")
        if pointToPoint {
            let net = prof.heights.last! - prof.heights.first!
            check(abs((gain - loss) - net) < 3, "climbing minus descent equals the net elevation change")
        }
        check((c.stats.minElevation ?? 0) <= (c.stats.maxElevation ?? 0) && prof.distances.last! >= c.stats.distance - 1,
              "profile covers the whole route")
    }

    // MARK: Graph rules (synthetic network)

    func testGraphRules() {
        func trail(_ id: Int, _ pts: [(Double, Double)], legal: Bool = true, cat: TrailCategory = .fireRoad,
                   _ edit: (inout Trail) -> Void = { _ in }) -> Trail {
            var t = Trail(id: id, name: "T\(id)", cat: cat, legal: legal, diff: cat == .singletrack ? .easy : nil, diffSrc: nil,
                          grade: nil, surface: nil, len: 0, up: nil, down: nil, pts: [], edited: nil)
            t.coordinates = pts.map { CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1) }
            edit(&t)
            return t
        }
        let lat0 = 38.0
        let n = 1 / 110_540.0           // degrees of latitude per meter
        let set = [
            trail(1, [(lat0, -122.600), (lat0, -122.595), (lat0, -122.590)]),                      // A
            trail(2, [(lat0 - 0.003, -122.592), (lat0 + 0.003, -122.592)]) { $0.bridge = true },   // B: bridge over A, no shared vertex
            trail(3, [(lat0, -122.595), (lat0 + 0.004, -122.595)]),                                // C: meets A mid-segment
            trail(-4, [(lat0 + 2.2 * n, -122.5935), (lat0 + 0.002, -122.5935)]) { $0.edited = true }, // D: your trail, 2.2 m from A
            trail(5, [(lat0 - 5.5 * n, -122.598), (lat0 - 0.002, -122.598)]),                      // E: stops 5.5 m short of A
            trail(6, [(lat0 - 20 * n, -122.5965), (lat0 - 0.002, -122.5965)]),                     // F: 20 m short
            trail(7, [(lat0 + 0.004, -122.595), (lat0 + 0.006, -122.595)], legal: false, cat: .singletrack) { $0.bike = "no" }, // H: hiking only
            trail(8, [(lat0, -122.590), (lat0 + 0.003, -122.587)]) { $0.onewayBike = 1 },           // O: one way for bikes
        ]
        let g = RoutingGraph.build(trails: set, roads: [], revision: 0)
        let bike = CostModel.make(.bike, RoutePreferences()), run = CostModel.make(.run, RoutePreferences())
        /// An anchor at one end of a synthetic trail.
        func end(_ g: RoutingGraph, _ id: Int, last: Bool) -> Anchor? {
            let target = last ? set.first { $0.id == id }!.coordinates.last! : set.first { $0.id == id }!.coordinates.first!
            for i in g.edges.indices where g.ways[Int(g.edges[i].way)].ref == WayRef(kind: .trail, id: id) {
                let ed = g.edges[i]
                if RoutingGraph.key(ed.coords.first!) == RoutingGraph.key(target) { return Anchor(edge: Int32(i), offset: 0, coordinate: target, snapDistance: 0) }
                if RoutingGraph.key(ed.coords.last!) == RoutingGraph.key(target) { return Anchor(edge: Int32(i), offset: ed.length, coordinate: target, snapDistance: 0) }
            }
            return nil
        }
        func at(_ id: Int, end last: Bool) -> Anchor? { end(g, id, last: last) }
        let aWest = at(1, end: false)!
        func length(_ p: [PathPiece]?) -> Double { p?.reduce(0) { $0 + $1.length } ?? -1 }
        let toC = g.route(from: aWest, to: at(3, end: true)!, model: bike)
        check(toC != nil && abs(length(toC) - (meters(set[0].coordinates[0], set[0].coordinates[1]) + meters(set[2].coordinates[0], set[2].coordinates[1]))) < 2,
              "graph: trails meeting mid-segment are connected there")
        check(g.route(from: aWest, to: at(2, end: true)!, model: run) == nil, "graph: a bridge crossing a trail isn't connected to it")
        check(g.route(from: aWest, to: at(-4, end: true)!, model: bike) != nil, "graph: your new trail ending within 3 m of a trail connects to it")
        let viaLink = g.route(from: at(5, end: true)!, to: aWest, model: bike)
        let linkLength = viaLink?.filter { g.way(of: $0.edge).kind == .connector }.reduce(0) { $0 + $1.length } ?? 0
        check(viaLink != nil && abs(linkLength - 5.5) < 1, "graph: a trail stopping 5.5 m short gets a short labeled link (\(String(format: "%.1f", linkLength)) m)")
        check(g.route(from: at(6, end: true)!, to: aWest, model: run) == nil, "graph: a 20 m gap is never bridged")
        check(g.edges.filter { g.ways[Int($0.way)].kind == .connector }.allSatisfy { $0.length <= 8.5 }, "graph: links are never longer than 8 m")
        let hTop = at(7, end: true)!
        check(g.route(from: aWest, to: hTop, model: bike) == nil && g.route(from: aWest, to: hTop, model: run) != nil,
              "graph: bike routes skip hiking-only trails; runs may use them")
        let oEnd = at(8, end: true)!
        check(g.route(from: aWest, to: oEnd, model: bike) != nil && g.route(from: oEnd, to: aWest, model: bike) == nil
              && g.route(from: oEnd, to: aWest, model: run) != nil, "graph: one-way for bikes is respected (runs unaffected)")
        var closedSet = set
        closedSet[2].closed = true
        let g2 = RoutingGraph.build(trails: closedSet, roads: [], revision: 1)
        check(g2.route(from: end(g2, 1, last: false)!, to: end(g2, 7, last: true)!, model: run) == nil,
              "graph: a trail you mark closed isn't used by any route")
        check(set[1].bikeAccess.level == .assumed && set[6].bikeAccess.level == .prohibited,
              "access: fire road without a tag is 'assumed open'; bicycle=no is hiking only")
        var user = set[6]; user.legal = true; user.legalSrc = "user"
        check(user.bikeAccess.level == .confirmed && user.bikeAccess.byUser, "access: access you set is marked as yours, not OSM's")
    }

    // MARK: Parser

    func testParser() {
        let i = RuleBasedInterpreter()
        func q(_ s: String, _ a: Activity = .bike) -> RouteRequest { i.interpret(s, activity: a, prefs: RoutePreferences(), units: .imperial) }
        let r1 = q("Create a 15-mile mountain bike loop starting at Home with around 2,000 feet of climbing.")
        check(r1.activity == .bike && r1.routeType == .loop && r1.startPlace == "home"
              && abs((r1.prefs.targetDistance ?? 0) - 15 * 1609.344) < 1 && abs((r1.prefs.targetGain ?? 0) - 609.6) < 1,
              "parser: 15-mile loop from Home with ~2,000 ft")
        let r2 = q("Give me a flowy intermediate ride with minimal pavement.")
        check(r2.prefs.bikeStyle == .flow && r2.prefs.preferredDifficulty == .intermediate && r2.prefs.maxPavementPct == 10,
              "parser: flowy intermediate ride, minimal pavement")
        let r3 = q("Create a 45-minute recovery run with minimal elevation.")
        check(r3.activity == .run && r3.prefs.runStyle == .recovery && r3.prefs.targetDuration == 2700 && r3.prefs.maxGradientPct != nil,
              "parser: 45-minute recovery run, minimal elevation")
        let r4 = q("Find an approximately 800-meter loop for running intervals.")
        check(r4.activity == .run && r4.routeType == .loop && r4.prefs.targetDistance == 800 && r4.prefs.minDistance == 680,
              "parser: ~800 m loop for intervals")
        let r5 = q("Plan a hill-repeat workout with a two-mile warm-up and cooldown.")
        check(r5.workout?.kind == .hills && abs((r5.workout?.warmup ?? 0) - 3218.7) < 1 && abs((r5.workout?.cooldown ?? 0) - 3218.7) < 1,
              "parser: hill repeats with 2-mile warm-up and cool-down")
        let r6 = q("6x800m intervals with 400m recovery", .run)
        check(r6.workout?.kind == .intervals && r6.workout?.reps == 6 && r6.workout?.intervalDistance == 800
              && r6.workout?.recoveryDistance == 400 && r6.prefs.targetDistance == nil, "parser: 6×800 m with 400 m recovery")
        let r7 = q("ride from Fairfax to Mill Valley")
        check(r7.routeType == .pointToPoint && r7.startPlace == "fairfax" && r7.endPlace == "mill valley", "parser: from A to B")
        check(q("Plan a long-distance cross-country ride.").prefs.bikeStyle == .longDistance, "parser: long-distance ride")
        check(q("Find a 10-mile trail running loop.").prefs.runStyle == .trail, "parser: 10-mile trail running loop")
    }

    // MARK: Loops and out & back

    func testLoopsAndOutAndBack(_ done: @escaping () -> Void) {
        let p = vc.planner!
        p.setRouteType(.loop)
        p.updatePrefs { $0.targetDistance = 10_000; $0.avoidRepeats = true }
        p.generate()
        waitFor("loops", timeout: 30, { !p.isBusy }) { [self] in
            check(!p.candidates.isEmpty && p.candidates.count <= 3, "generate loop gives 1–3 options (\(p.candidates.count))")
            for c in p.candidates {
                let coords = c.route.coordinates
                check(meters(coords.first!, coords.last!) < 1, "\(c.title) ends where it starts")
                check(abs(c.stats.distance - 10_000) < 3000, "\(c.title) is near the 10 km target (\(Int(c.stats.distance)) m)")
                check(c.stats.repeatedLength < c.stats.distance * 0.2, "\(c.title) mostly avoids repeating trails")
                check(!c.explanation.isEmpty, "\(c.title) explains how it fits")
            }
            if p.candidates.count > 1 {
                p.selectCandidate(1)
                check(p.selected == 1 && p.waypoints == p.candidates[1].waypoints, "picking an option shows it")
            }
            recalculateMeetsTarget {
            p.setRouteType(.outAndBack)
            p.updatePrefs { $0.turnaroundDistance = 2000 }
            p.waypointsKeepingStart()
            p.generate()
            waitFor("out and back", timeout: 30, { !p.isBusy }) { [self] in
                guard let c = p.current else { check(false, "out & back planned"); return done() }
                let coords = c.route.coordinates
                check(abs(c.stats.distance - 4000) < 50, "out & back turns around at 2 km (\(Int(c.stats.distance)) m)")
                check(zip(coords, coords.reversed()).allSatisfy { meters($0, $1) < 1 }, "out & back returns the same way")
                done()
            }
            }
        }
    }

    /// Recalculate with a target distance re-plans the route to fit it (loop, then point to point).
    func recalculateMeetsTarget(_ done: @escaping () -> Void) {
        let p = vc.planner!
        p.updatePrefs { $0.targetDistance = 6000 }
        let before = p.current?.stats.distance ?? 0
        p.recalculateToPreferences()
        waitFor("loop re-planned to target", timeout: 30, { !p.isBusy }) { [self] in
            let d = p.current?.stats.distance ?? 0
            check(abs(d - 6000) < 1800 && abs(d - before) > 500,
                  "Recalculate re-plans a loop to a new target distance (\(Int(before)) → \(Int(d)) m, target 6000)")
            check(p.canUndo, "⌘Z can bring back the points from before re-planning")
            // Point to point: a target longer than the direct route stretches it.
            p.setRouteType(.pointToPoint)
            waitFor("direct route", timeout: 30, { !p.isBusy }) { [self] in
                let direct = p.current?.stats.distance ?? 0
                p.updatePrefs { $0.targetDistance = direct * 2 }
                p.recalculateToPreferences()
                waitFor("stretched route", timeout: 30, { !p.isBusy }) { [self] in
                    let d = p.current?.stats.distance ?? 0
                    check(d >= direct * 1.6, "Recalculate lengthens a point-to-point route toward its target (\(Int(direct)) → \(Int(d)) m, target \(Int(direct * 2)))")
                    p.updatePrefs { $0.targetDistance = nil }
                    p.setRouteType(.loop)
                    waitFor("loop again", timeout: 30, { !p.isBusy }, then: done)
                }
            }
        }
    }

    // MARK: Workouts

    func testWorkouts(_ done: @escaping () -> Void) {
        let p = vc.planner!
        var w = WorkoutPlan(kind: .intervals)
        w.reps = 6; w.intervalDistance = 800; w.recoveryDistance = 400; w.warmup = 1609; w.cooldown = 1609; w.gradient = .any
        p.updateWorkout { $0 = w }
        p.buildWorkout()
        waitFor("intervals", timeout: 30, { !p.isBusy }) { [self] in
            guard let c = p.current else { check(false, "interval workout built (\(p.status))"); return done() }
            let work = c.route.sections.filter { $0.role == .work }
            check(work.count == 6 && work.allSatisfy { abs($0.end - $0.start - 800) < 2 }, "intervals: six 800 m work sections")
            check(c.route.sections.filter { $0.role == .recovery }.count == 5, "intervals: recoveries between reps")
            check(c.stats.distance >= 6 * 800 + 5 * 400, "intervals: total distance counts every rep (\(Int(c.stats.distance)) m)")
            check(p.showingWorkout && p.activity == .run, "workouts plan runs")
            var h = WorkoutPlan(kind: .hills)
            h.reps = 5; h.hillLength = 200; h.hillGrade = 6; h.warmup = 1000; h.cooldown = 1000
            p.updateWorkout { $0 = h }
            p.buildWorkout()
            waitFor("hills", timeout: 30, { !p.isBusy }) { [self] in
                guard let c = p.current else { check(false, "hill workout built (\(p.status))"); return done() }
                let ups = c.route.sections.filter { $0.role == .work }
                check(ups.count == 5, "hills: five repeats up the hill")
                check(c.stats.distance >= 5 * 400 && (c.stats.gain ?? 0) >= 5 * 200 * 0.02,
                      "hills: distance and climbing include every repeat (\(Int(c.stats.gain ?? 0)) m up)")
                check(c.route.repeats.first?.count == 5, "hills: repetition marker on the map")
                var cu = WorkoutPlan(kind: .custom)
                cu.blocks = [WorkoutBlock(kind: .warmup, distance: 1000), WorkoutBlock(kind: .tempo, distance: 2000),
                             WorkoutBlock(kind: .work, distance: 400), WorkoutBlock(kind: .recovery, duration: 60),
                             WorkoutBlock(kind: .repeatBlock, count: 3, span: 2), WorkoutBlock(kind: .cooldown, distance: 1000)]
                check(cu.expandedBlocks().count == 9 && cu.expandedBlocks().filter { $0.role == .work }.count == 3,
                      "custom: repeat blocks expand (3 work intervals)")
                p.updateWorkout { $0 = cu }
                p.buildWorkout()
                waitFor("custom workout", timeout: 30, { !p.isBusy }) { [self] in
                    check(p.current?.route.sections.count == 9, "custom: every block is a colored section on the route")
                    done()
                }
            }
        }
    }

    // MARK: Places, saved routes, GPX, persistence

    func testPlacesAndLibrary(_ done: @escaping () -> Void) {
        let p = vc.planner!
        let store = vc.store
        // Places.
        let spot = CLLocationCoordinate2D(latitude: 37.9061, longitude: -122.5449)
        let home = p.addPlace(at: spot, name: "Home", category: .home, edit: false)
        p.places.update(home.id) { $0.name = "My Home"; $0.notes = "front door"; $0.favorite = true; $0.color = "#112233" }
        p.places.move(home.id, to: CLLocationCoordinate2D(latitude: 37.9062, longitude: -122.5448))
        let reloaded = LocationStore()
        let back = reloaded.location(home.id)
        check(back?.name == "My Home" && back?.favorite == true && back?.color == "#112233" && back?.lat == 37.9062,
              "saved places persist (rename, move, color, favorite)")
        check(reloaded.match("home")?.id == home.id, "a place can be found by its category (“home”)")
        check(FileManager.default.fileExists(atPath: PlannerFiles.url(LocationStore.fileName).path), "places are saved to locations.json")
        let extra = p.addPlace(at: spot, name: "Water", category: .water, edit: false)
        p.places.delete(extra.id)
        check(LocationStore().location(extra.id) == nil, "deleting a place removes it")

        // Saved routes.
        guard let c = p.current else { check(false, "route to save"); return done() }
        let saved = p.saveCurrent(name: "Test Loop", notes: "selftest", collection: "Hill Repeats", asNew: true)!
        let lib = RouteStore()
        let again = lib.route(saved.id)
        check(again != nil && again!.route == c.route && again!.collection == "Hill Repeats" && again!.workout != nil,
              "saved route persists with geometry, collection and workout")
        check(lib.search("test").contains { $0.id == saved.id } && lib.search("", collection: "Hill Repeats").count == 1
              && lib.search("nothing-matches").isEmpty, "saved routes can be searched and filtered")
        let dup = p.routes.duplicate(saved.id)!
        check(dup.id != saved.id && dup.route == saved.route, "duplicate copies a route")
        let rev = p.routes.reversedCopy(saved.id)!
        check(meters(rev.route.coordinates.first!, saved.route.coordinates.last!) < 0.1 && rev.gain == saved.loss
              && abs(rev.route.length - saved.route.length) < 0.01, "reverse swaps direction, climbing and descent")
        p.routes.update(saved.id) { $0.name = "Renamed"; $0.favorite = true }
        check(RouteStore().route(saved.id)?.name == "Renamed" && RouteStore().search("", favoritesOnly: true).count == 1,
              "rename and favorite persist")
        p.routes.delete(dup.id)
        p.routes.delete(rev.id)
        check(RouteStore().routes.count == 1, "deleting saved routes")

        // GPX.
        let gpxURL = PlannerFiles.directory.appendingPathComponent("test.gpx")
        do {
            try p.exportGPX(to: gpxURL, name: "Test & <Loop>")
            let text = try String(contentsOf: gpxURL)
            check(text.components(separatedBy: "<trkpt").count - 1 == c.route.coordinates.count && text.contains("<ele>")
                  && text.contains("Test &amp; &lt;Loop&gt;"), "GPX export has every track point with elevation")
        } catch { check(false, "GPX export: \(error)") }

        // Trail data changes are noticed.
        let used = c.route.segments.first { $0.way.kind == .trail }!.way.id
        check(RouteStore.status(RouteStore().route(saved.id)!, trails: store) == .current, "a fresh saved route is current")
        store.modify([used]) { $0.closed = true }
        let status = RouteStore.status(RouteStore().route(saved.id)!, trails: store)
        if case let .changed(_, access, _) = status { check(!access.isEmpty, "saved route flags a trail whose access changed") }
        else { check(false, "saved route flags a trail whose access changed") }
        _ = store.undo()

        // Opening a saved route shows its stored geometry.
        p.open(saved.id)
        check(p.current?.route == saved.route && p.openRouteID == saved.id, "opening a saved route shows its saved geometry")
        // Revert All Trail Edits leaves routes and places alone.
        let routesData = try? Data(contentsOf: PlannerFiles.url(RouteStore.fileName))
        _ = TrailStore().revertAll()
        let routesAfter = try? Data(contentsOf: PlannerFiles.url(RouteStore.fileName))
        check(routesAfter != nil && routesAfter == routesData
              && LocationStore().location(home.id) != nil, "reverting trail edits doesn't touch saved routes or places")
        check(FileManager.default.fileExists(atPath: PlannerFiles.url(RouteStore.settingsName).path), "planner preferences are saved")
        waitFor("measuring opened route", { !p.isBusy }) { [self] in
            p.setStart(p.waypoint(for: p.places.location(home.id)!))
            check(p.waypoints.first?.locationID == home.id, "a saved place can be used as the start")
            done()
        }
    }
}

extension RoutePlannerController {
    /// Tests: keep only the start.
    func waypointsKeepingStart() {
        guard let s = waypoints.first else { return }
        setStart(s)
        if waypoints.count > 1 { while waypoints.count > 1 { removeWaypoint(waypoints.count - 1) } }
    }
}
