// Route generation on a background queue: point-to-point and manual loops through your waypoints,
// automatic loops and out-and-backs, and stretching a route to a target distance. Every route is
// built from real edges of the routing graph; the only straight lines are the ≤8 m "unmapped links"
// the graph itself creates (see RoutingGraph.swift), and routes say when they use one.
import Foundation
import MapKit

enum RouteError: LocalizedError {
    case offNetwork(String, Double)
    case noPath(String)
    case needsPoints(String)
    case nothingFound(String)

    var errorDescription: String? {
        switch self {
        case let .offNetwork(what, d):
            "\(what) is \(Fmt.distance(d)) from the nearest trail or road you can use. Move it closer to one."
        case let .noPath(s), let .needsPoints(s), let .nothingFound(s): s
        }
    }
}

/// What to plan.
struct PlanJob {
    var activity: Activity
    var routeType: RouteType
    var waypoints: [Waypoint]
    var prefs: RoutePreferences
    var units: Units
    var model: CostModel { CostModel.make(activity, prefs) }
}

/// One finished route option, with everything the panel shows about it.
struct RouteCandidate {
    var route: PlannedRoute
    var stats: RouteStats
    var profile: ElevationProfileData
    /// Waypoints that reproduce this route when recalculated (generated vias included).
    var waypoints: [Waypoint]
    var routeType: RouteType
    var title: String
    var explanation: String
}

final class RouteEngine {
    static let shared = RouteEngine()
    let queue = DispatchQueue(label: "route-planner", qos: .userInitiated)

    // Queue-only state.
    private var graph: RoutingGraph?
    private var roads: [Road]?
    private lazy var elevation = ElevationSource(cacheDir: TrailStore.cacheURL)
    private var heightCache: [EdgeKey: [Float]] = [:]

    // Main-thread state.
    private var submittedRevision = -1
    /// Main thread: called once the graph for the latest trails is ready.
    var onGraphReady: (() -> Void)?
    private(set) var isReady = false

    private struct EdgeKey: Hashable { let a: Int64, b: Int64, n: Int, len: Int }

    /// Main thread: makes sure routing uses these trails. Rebuilds in the background when they changed
    /// (after a trail edit); jobs queued afterwards see the new network.
    func update(trails store: TrailStore) {
        guard store.revision != submittedRevision else { return }
        submittedRevision = store.revision
        isReady = false
        let trails = store.trails.map(\.trail), revision = store.revision
        queue.async { [self] in
            if roads == nil { roads = Road.loadBundled() }
            let g = RoutingGraph.build(trails: trails, roads: roads ?? [], revision: revision)
            fillElevation(g)
            graph = g
            DispatchQueue.main.async { [self] in
                if submittedRevision == revision { isReady = true; onGraphReady?() }
            }
        }
    }

    /// Edge heights are cached by shape, so rebuilding after a trail edit only samples new edges.
    private func fillElevation(_ g: RoutingGraph) {
        func key(_ e: GraphEdge) -> EdgeKey {
            EdgeKey(a: RoutingGraph.key(e.coords.first!), b: RoutingGraph.key(e.coords.last!), n: e.coords.count,
                    len: Int(e.length * 10))
        }
        var known: [Int: [Float]] = [:]
        for (i, e) in g.edges.enumerated() { if let h = heightCache[key(e)] { known[i] = h } }
        g.fillElevation(elevation, cached: known)
        for e in g.edges where !e.heights.isEmpty { heightCache[key(e)] = e.heights }
    }

    /// Runs `work` on the routing queue with the current graph; `completion` runs on the main thread.
    func run<T>(_ work: @escaping (RouteEngine, RoutingGraph) throws -> T,
                completion: @escaping (Result<T, Error>) -> Void) {
        queue.async { [self] in
            let result: Result<T, Error>
            if let g = graph { result = Result { try work(self, g) } }
            else { result = .failure(RouteError.nothingFound("The route network isn't loaded yet.")) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Queue only: the graph, for tests.
    var currentGraph: RoutingGraph? { graph }

    /// Queue only: statistics and elevation profile from the route's own geometry.
    func analyze(_ route: PlannedRoute, _ activity: Activity, _ speed: SpeedLevel) -> (RouteStats, ElevationProfileData) {
        RouteAnalyzer.analyze(route, activity: activity, speed: speed, elevation: elevation)
    }

    // MARK: - Snapping

    func anchors(_ wps: [Waypoint], _ g: RoutingGraph, _ rules: AccessRules) throws -> [Anchor] {
        try wps.enumerated().map { i, w in
            guard let a = g.snap(w.coordinate, rules: rules, maxDistance: 400) else {
                let any = g.snap(w.coordinate, rules: rules, maxDistance: 5000)
                throw RouteError.offNetwork(Self.label(i, of: wps.count, w), any?.snapDistance ?? 5000)
            }
            return a
        }
    }

    static func label(_ i: Int, of n: Int, _ w: Waypoint) -> String {
        let base = i == 0 ? "The start" : i == n - 1 && n > 1 ? "The destination" : "Stop \(i)"
        return w.name.map { "\(base) (\($0))" } ?? base
    }

    // MARK: - Manual routes (through your waypoints)

    /// Point to point, a loop back to the start, or out to the last waypoint and back.
    /// Loops apply the same repeat penalty as generated loops, so recalculating a generated loop reproduces it.
    func planManual(_ job: PlanJob, _ g: RoutingGraph) throws -> RouteCandidate {
        let wps = job.waypoints
        switch job.routeType {
        case .pointToPoint where wps.count < 2:
            throw RouteError.needsPoints("Add a destination: click the map or search for a place.")
        case .loop where wps.count < 2:
            throw RouteError.needsPoints("Add a stop to loop through, or use Generate Loop.")
        case .outAndBack where wps.count < 2:
            throw RouteError.needsPoints("Add a turnaround point, or set a turnaround distance and use Generate.")
        default: break
        }
        var model = job.model
        let anchors = try anchors(wps, g, model.rules)
        var stops = anchors
        if job.routeType == .loop { stops.append(anchors[0]) }
        var legs: [[PathPiece]] = []
        for i in 1..<stops.count {
            guard let leg = g.route(from: stops[i - 1], to: stops[i], model: model) else {
                let from = Self.label(i - 1, of: wps.count, wps[i - 1])
                let to = i < wps.count ? Self.label(i, of: wps.count, wps[i]).lowercased() : "back to the start"
                throw RouteError.noPath("No connected route from \(from.lowercased()) to \(to) on lines you can \(job.activity == .bike ? "ride" : "run")"
                                        + (job.activity == .bike ? " (bike access rules apply)." : "."))
            }
            legs.append(leg)
            if job.routeType == .loop { penalize(&model, leg, job.prefs) }
        }
        if job.routeType == .outAndBack {
            let out = legs
            legs = out + out.reversed().map(RoutingGraph.reverse)
        }
        var c = finish(legs, job: job, g: g, waypoints: wps, routeType: job.routeType, title: "Your route")
        c.route.notes += snapNotes(anchors, wps)
        if job.routeType == .outAndBack {
            c.route.waypointDistances = Array(c.route.waypointDistances.prefix(wps.count))
        }
        return c
    }

    private func penalize(_ model: inout CostModel, _ pieces: [PathPiece], _ prefs: RoutePreferences) {
        for p in pieces { model.penalty[p.edge] = prefs.avoidRepeats ? 6 : 1.5 }
    }

    private func snapNotes(_ anchors: [Anchor], _ wps: [Waypoint]) -> [String] {
        anchors.enumerated().compactMap { i, a in
            a.snapDistance > 60 ? "\(Self.label(i, of: wps.count, wps[i])) is \(Fmt.distance(a.snapDistance)) off the network; the route starts from the nearest usable line." : nil
        }
    }

    // MARK: - Generated routes

    /// Up to three loops from the start that best fit the preferences.
    func generateLoops(_ job: PlanJob, _ g: RoutingGraph, target: Double? = nil, count: Int = 3) throws -> [RouteCandidate] {
        guard let startWP = job.waypoints.first else { throw RouteError.needsPoints("Set a start first.") }
        let model = job.model
        let start = try anchors([startWP], g, model.rules)[0]
        let target = target ?? job.prefs.effectiveTarget(job.activity)
        let raw = loopCandidates(start, target: target, model: model, prefs: job.prefs, g: g)
        guard !raw.isEmpty else {
            throw RouteError.nothingFound("Couldn't find a loop of about \(Fmt.distance(target)) from the start on lines you can \(job.activity == .bike ? "ride" : "run"). Try a different start or distance.")
        }
        return pickDistinct(raw, count: count).enumerated().map { i, c in
            var cand = finish(c.legs, job: job, g: g, waypoints: [startWP] + c.vias.map { Waypoint($0.coordinate, name: nil) },
                              routeType: .loop, title: "Loop \(["A", "B", "C"][min(i, 2)])", target: target)
            cand.route.notes += snapNotes([start], [startWP])
            return cand
        }
    }

    struct RawCandidate {
        var legs: [[PathPiece]]
        var vias: [Anchor]
        var metrics: PathMetrics
        var score: Double
        var bearing: Double
        var radius: Double
        var viaCount: Int
    }

    /// Loops are built as start → A → B → start (or start → A → start), with A and B placed around a
    /// circle sized for the target, in 12 directions. Edges already used cost more, so the way back
    /// differs from the way out. The best few are re-sized toward the target and tried again.
    func loopCandidates(_ start: Anchor, target: Double, model: CostModel, prefs: RoutePreferences,
                        g: RoutingGraph) -> [RawCandidate] {
        let tree = g.tree(from: start, model: model, maxLength: target * 0.75)
        let reachable = (0..<Int32(g.nodeCount)).filter { tree.length[Int($0)] < .infinity }
        guard reachable.count > 3 else { return [] }
        let origin = RoutingGraph.xy(start.coordinate)

        func via(_ bearing: Double, _ r: Double) -> Anchor? {
            let tx = origin.x + r * sin(bearing), ty = origin.y + r * cos(bearing)
            var best: (Int32, Double)?
            for n in reachable where tree.length[Int(n)] <= target * 0.6 {
                let p = RoutingGraph.xy(g.nodes[Int(n)])
                let d = hypot(p.x - tx, p.y - ty)
                if d < (best?.1 ?? .infinity) { best = (n, d) }
            }
            guard let (n, d) = best, d <= max(r * 0.6, 150) else { return nil }
            return g.anchor(atNode: n)
        }

        func attempt(_ bearing: Double, _ r: Double, vias count: Int) -> RawCandidate? {
            let spread = 0.6
            let points = count == 1 ? [via(bearing, r)] : [via(bearing - spread, r), via(bearing + spread, r)]
            let vias = points.compactMap { $0 }
            guard vias.count == count else { return nil }
            var m = model
            var legs: [[PathPiece]] = []
            let stops = [start] + vias + [start]
            for i in 1..<stops.count {
                guard let leg = g.route(from: stops[i - 1], to: stops[i], model: m), !leg.isEmpty else { return nil }
                legs.append(leg)
                penalize(&m, leg, prefs)
            }
            let metrics = g.metrics(legs.flatMap { $0 }, model: model)
            guard metrics.length > target * 0.25 else { return nil }
            return RawCandidate(legs: legs, vias: vias, metrics: metrics,
                                score: score(metrics, target: target, prefs: prefs, model: model),
                                bearing: bearing, radius: r, viaCount: count)
        }

        var found: [RawCandidate] = []
        for k in 0..<12 {
            let b = Double(k) * .pi / 6
            if let c = attempt(b, target / 4.4, vias: 2) { found.append(c) }
            if let c = attempt(b, target / 3.4, vias: 1) { found.append(c) }
        }
        // Re-size the best ones toward the target.
        for _ in 0..<2 {
            let best = found.sorted { $0.score < $1.score }.prefix(5)
            for c in best {
                let ratio = max(0.5, min(2, target / max(c.metrics.length, 1)))
                guard abs(ratio - 1) > 0.05, let n = attempt(c.bearing, c.radius * ratio, vias: c.viaCount) else { continue }
                found.append(n)
            }
        }
        return found
    }

    /// The best candidates that aren't near-copies of each other (under 70% shared edges).
    func pickDistinct(_ all: [RawCandidate], count: Int) -> [RawCandidate] {
        var picked: [RawCandidate] = []
        for c in all.sorted(by: { $0.score < $1.score }) {
            let distinct = picked.allSatisfy { p in
                let shared = Double(c.metrics.edges.intersection(p.metrics.edges).count)
                return shared / Double(max(1, min(c.metrics.edges.count, p.metrics.edges.count))) < 0.7
            }
            if distinct { picked.append(c) }
            if picked.count == count { break }
        }
        return picked
    }

    /// Lower is better. Distance matters most, then climbing, repeats, terrain mix and limits.
    func score(_ m: PathMetrics, target: Double, prefs: RoutePreferences, model: CostModel) -> Double {
        guard m.length > 0 else { return .infinity }
        var s = abs(m.length - target) / target * 3
        if let lo = prefs.minDistance, m.length < lo { s += (lo - m.length) / lo * 6 }
        if let hi = prefs.maxDistance, m.length > hi { s += (m.length - hi) / hi * 6 }
        if let t = prefs.targetGain { s += abs(m.gain - t) / max(t, 100) * 2 }
        if let lo = prefs.minGain, m.gain < lo { s += (lo - m.gain) / max(lo, 50) * 3 }
        if let hi = prefs.maxGain, m.gain > hi { s += (m.gain - hi) / max(hi, 50) * 3 }
        s += m.repeated / m.length * (prefs.avoidRepeats ? 4 : 0.5)
        if let v = prefs.minSingletrackPct, m.singletrackPct < v { s += (v - m.singletrackPct) / 100 * 3 }
        if let v = prefs.minFireRoadPct, m.fireRoadPct < v { s += (v - m.fireRoadPct) / 100 * 3 }
        if let v = prefs.maxPavementPct, m.pavedPct > v { s += (m.pavedPct - v) / 100 * 3 }
        s += m.tooHard / m.length * 10 + m.tooSteep / m.length * 3
        switch prefs.surface {
        case .any: break
        case .dirt: s += (1 - (m.bySurface[.dirt] ?? 0) / m.length)
        case .gravel: s += (1 - (m.bySurface[.gravel] ?? 0) / m.length)
        case .paved: s += (1 - (m.bySurface[.paved] ?? 0) / m.length)
        }
        if model.flow > 0 { s += min(m.roughLength / m.length / 0.03, 2) * 0.5 }
        if model.technical > 0 { s += (1 - m.ratedSingletrack / m.length) * 0.5 }
        if model.rules.activity == .bike { s += m.unconfirmed / m.length * 0.2 }
        return s
    }

    /// Out to a turnaround point at half the target distance (or your turnaround distance), and back.
    func generateOutAndBack(_ job: PlanJob, _ g: RoutingGraph, count: Int = 3) throws -> [RouteCandidate] {
        guard let startWP = job.waypoints.first else { throw RouteError.needsPoints("Set a start first.") }
        let model = job.model
        let start = try anchors([startWP], g, model.rules)[0]
        let half = job.prefs.turnaroundDistance ?? job.prefs.effectiveTarget(job.activity) / 2
        let tree = g.tree(from: start, model: model, maxLength: half * 1.6)
        let origin = RoutingGraph.xy(start.coordinate)
        // The best-fitting reachable node in each of 12 directions, at least 85% of the way out.
        var bySector: [Int: (Int32, Double)] = [:]
        for n in 0..<Int32(g.nodeCount) where tree.length[Int(n)] >= half * 0.85 && tree.length[Int(n)] < .infinity {
            let p = RoutingGraph.xy(g.nodes[Int(n)])
            let sector = Int(((atan2(p.x - origin.x, p.y - origin.y) + .pi) / (2 * .pi) * 12).rounded(.down)) % 12
            let fit = tree.cost[Int(n)] / tree.length[Int(n)]
            if fit < (bySector[sector]?.1 ?? .infinity) { bySector[sector] = (n, fit) }
        }
        var raw: [RawCandidate] = []
        for (_, (n, _)) in bySector {
            guard var out = g.path(in: tree, node: n) else { continue }
            out = prefix(out, length: half)
            let full = out + RoutingGraph.reverse(out)
            let m = g.metrics(full, model: model)
            var prefsNoRepeat = job.prefs
            prefsNoRepeat.avoidRepeats = false   // an out & back repeats by design
            raw.append(RawCandidate(legs: [out, RoutingGraph.reverse(out)], vias: [], metrics: m,
                                    score: score(m, target: half * 2, prefs: prefsNoRepeat, model: model),
                                    bearing: 0, radius: 0, viaCount: 0))
        }
        guard !raw.isEmpty else {
            throw RouteError.nothingFound("Couldn't reach \(Fmt.distance(half)) from the start on lines you can use. Try a shorter turnaround.")
        }
        return pickDistinct(raw, count: count).enumerated().map { i, c in
            let turn = g.anchor(on: c.legs[0], at: c.metrics.length / 2)!
            var cand = finish(c.legs, job: job, g: g, waypoints: [startWP, Waypoint(turn.coordinate, name: "Turnaround")],
                              routeType: .outAndBack, title: "Out & back \(["A", "B", "C"][min(i, 2)])", target: half * 2)
            cand.route.waypointDistances = [0, c.metrics.length / 2]
            return cand
        }
    }

    /// The first `length` meters of a path.
    func prefix(_ pieces: [PathPiece], length: Double) -> [PathPiece] {
        var out: [PathPiece] = [], left = length
        for p in pieces {
            if p.length >= left {
                out.append(PathPiece(edge: p.edge, from: p.from, to: p.forward ? p.from + left : p.from - left))
                return out
            }
            out.append(p)
            left -= p.length
        }
        return out
    }

    /// A path from a to b about `target` long: direct if that's long enough, else through the detour point
    /// that best fits the target with the least retracing. Used for warm-ups, cool-downs and long A→B routes.
    func stretch(from a: Anchor, to b: Anchor, target: Double, model: CostModel, g: RoutingGraph,
                 avoid: Set<Int32> = []) -> [PathPiece]? {
        var m = model
        for e in avoid { m.penalty[e] = 4 }
        let direct = g.route(from: a, to: b, model: m)
        let directLength = direct.map { $0.reduce(0) { $0 + $1.length } } ?? .infinity
        if let direct, directLength >= target * 0.9 { return direct }
        let ta = g.tree(from: a, model: m, maxLength: target)
        let tb = g.tree(from: b, model: m, maxLength: target, toward: true)
        var options: [(Int32, Double)] = []
        for n in 0..<Int32(g.nodeCount) {
            let total = ta.length[Int(n)] + tb.length[Int(n)]
            guard total < .infinity, total >= target * 0.8, total <= target * 1.2 else { continue }
            options.append((n, abs(total - target) / target + (ta.cost[Int(n)] + tb.cost[Int(n)]) / total * 0.05))
        }
        var best: ([PathPiece], Double)?
        for (n, base) in options.sorted(by: { $0.1 < $1.1 }).prefix(60) {
            guard let p1 = g.path(in: ta, node: n), let p2 = g.path(in: tb, node: n) else { continue }
            let path = p1 + p2
            let met = g.metrics(path, model: m)
            let s = base * 2 + met.repeated / max(met.length, 1) * 3
            if s < (best?.1 ?? .infinity) { best = (path, s) }
        }
        return best?.0 ?? direct
    }

    /// A→B, stretched to the target distance when you asked for a longer route than the direct one.
    func generatePointToPoint(_ job: PlanJob, _ g: RoutingGraph) throws -> [RouteCandidate] {
        guard job.waypoints.count >= 2 else { throw RouteError.needsPoints("Set a start and a destination.") }
        let model = job.model
        let ends = try anchors([job.waypoints.first!, job.waypoints.last!], g, model.rules)
        let target = job.prefs.effectiveTarget(job.activity)
        guard let path = stretch(from: ends[0], to: ends[1], target: target, model: model, g: g) else {
            throw RouteError.noPath("No connected route between the start and the destination on lines you can use.")
        }
        // Keep the detour point as a waypoint so recalculating reproduces the route.
        let m = g.metrics(path, model: model)
        var wps = [job.waypoints.first!, job.waypoints.last!]
        if m.length > target * 0.9, let mid = g.anchor(on: path, at: m.length / 2) {
            wps.insert(Waypoint(mid.coordinate), at: 1)
        }
        let legs = wps.count == 3 ? [prefix(path, length: m.length / 2), suffix(path, from: m.length / 2)] : [path]
        return [finish(legs, job: job, g: g, waypoints: wps, routeType: .pointToPoint, title: "Route", target: target)]
    }

    func suffix(_ pieces: [PathPiece], from d: Double) -> [PathPiece] {
        var out: [PathPiece] = [], skip = d
        for p in pieces {
            if skip >= p.length { skip -= p.length; continue }
            if skip > 0 {
                out.append(PathPiece(edge: p.edge, from: p.forward ? p.from + skip : p.from - skip, to: p.to))
                skip = 0
            } else { out.append(p) }
        }
        return out
    }

    // MARK: - Finishing

    /// Builds the track, measures it from elevation data and explains how it fits the request.
    func finish(_ legs: [[PathPiece]], job: PlanJob, g: RoutingGraph, waypoints: [Waypoint], routeType: RouteType,
                title: String, target: Double? = nil) -> RouteCandidate {
        var route = g.assemble(legs, activity: job.activity)
        let (stats, profile) = analyze(route, job.activity, job.prefs.speed)
        let (summary, notes) = explain(stats, profile: profile, job: job, target: target, routeType: routeType)
        route.notes = notes
        return RouteCandidate(route: route, stats: stats, profile: profile, waypoints: waypoints,
                              routeType: routeType, title: title, explanation: summary)
    }

    /// A one-line summary plus notes on what was and wasn't met. Built from measured statistics only.
    func explain(_ s: RouteStats, profile: ElevationProfileData, job: PlanJob, target: Double?, routeType: RouteType)
        -> (String, [String]) {
        let p = job.prefs, u = job.units
        var parts: [String] = []
        var notes: [String] = []
        if let t = target {
            parts.append("\(Fmt.distance(s.distance, units: u)) (target \(Fmt.distance(t, units: u)))")
            let dev = (s.distance - t) / t
            if abs(dev) > 0.1 {
                notes.append("Distance is \(Int(abs(dev * 100).rounded()))% \(dev < 0 ? "short of" : "over") the \(Fmt.distance(t, units: u)) target — the closest fit found"
                             + (p.avoidRepeats && routeType == .loop ? " without repeating trails." : "."))
            }
        } else {
            parts.append(Fmt.distance(s.distance, units: u))
        }
        if let gain = s.gain {
            parts.append("\(Fmt.elevation(gain, units: u)) climbing" + (p.targetGain.map { " (target \(Fmt.elevation($0, units: u)))" } ?? ""))
            if let t = p.targetGain, abs(gain - t) > max(t * 0.2, 30) {
                notes.append("Climbing is \(Fmt.elevation(gain, units: u)), not the \(Fmt.elevation(t, units: u)) you asked for — the network near the start doesn't offer a closer match at this distance.")
            }
            if let hi = p.maxGain, gain > hi { notes.append("Climbs \(Fmt.elevation(gain - hi, units: u)) more than your maximum.") }
            if let lo = p.minGain, gain < lo { notes.append("Climbs \(Fmt.elevation(lo - gain, units: u)) less than your minimum.") }
        } else {
            notes.append("Elevation data isn't available for this area, so climbing can't be measured.")
        }
        if let lo = p.minDistance, s.distance < lo { notes.append("Shorter than your \(Fmt.distance(lo, units: u)) minimum.") }
        if let hi = p.maxDistance, s.distance > hi { notes.append("Longer than your \(Fmt.distance(hi, units: u)) maximum.") }
        parts.append("\(Fmt.percent(s.singletrackPct)) singletrack")
        if s.fireRoadPct >= 5 { parts.append("\(Fmt.percent(s.fireRoadPct)) fire road") }
        parts.append("\(Fmt.percent(s.pavementPct)) paved")
        if let v = p.minSingletrackPct, s.singletrackPct < v - 2 { notes.append("Only \(Fmt.percent(s.singletrackPct)) singletrack (you wanted at least \(Fmt.percent(v))).") }
        if let v = p.minFireRoadPct, s.fireRoadPct < v - 2 { notes.append("Only \(Fmt.percent(s.fireRoadPct)) fire road (you wanted at least \(Fmt.percent(v))).") }
        if let v = p.maxPavementPct, s.pavementPct > v + 2 { notes.append("\(Fmt.percent(s.pavementPct)) paved, above your \(Fmt.percent(v)) limit — paved links are needed to connect these trails.") }
        if routeType != .outAndBack && job.routeType != .outAndBack {
            parts.append(s.repeatedLength < 50 ? "no repeated trail" : "\(Fmt.distance(s.repeatedLength, units: u)) repeated")
        }
        if let maxD = p.maxDifficulty {
            let over = s.byDifficulty.filter { k, _ in
                Difficulty.allCases.first { $0.label == k }.map { $0.rank > maxD.rank } ?? false
            }.values.reduce(0, +)
            if over > 10 { notes.append("Includes \(Fmt.distance(over, units: u)) of trail rated harder than \(maxD.label.lowercased()) — no way around it was found.") }
        }
        if let mg = p.maxGradientPct, let sustained = s.maxSustainedGrade, abs(sustained) * 100 > mg + 0.5 {
            notes.append("Steepest 200 m stretch is \(Fmt.grade(abs(sustained))), above your \(Int(mg))% limit.")
        }
        if let d = p.targetDuration, abs(s.movingTime - d) > d * 0.15 {
            notes.append("Estimated moving time is \(Fmt.duration(s.movingTime)) (you asked for about \(Fmt.duration(d))). Times are estimates for a \(p.speed.label.lowercased()) pace.")
        }
        if job.activity == .bike && p.bikeStyle == .flow {
            notes.append("Flow is estimated from how smoothly the grade changes (elevation data only). It isn't verified by riders.")
        }
        if job.activity == .bike && p.bikeStyle == .technical {
            let rated = s.byDifficulty["Hard"] ?? 0
            notes.append("Technical difficulty only counts OSM mtb:scale ratings, not steepness. \(Fmt.distance(rated, units: u)) of this route is singletrack rated hard.")
        }
        let assumed = s.byAccess[.assumed] ?? 0
        if job.activity == .bike && assumed > 50 {
            notes.append("\(Fmt.distance(assumed, units: u)) is on lines with no bicycle tag that the map assumes are open (mostly fire roads).")
        }
        if s.userAccessLength > 10 {
            notes.append("\(Fmt.distance(s.userAccessLength, units: u)) uses access you set yourself in edit mode, not OSM data.")
        }
        let links = s.byKind[.connector] ?? 0
        if links > 0 {
            notes.append("Includes \(Fmt.distance(links, units: u)) of short unmapped links (≤8 m each) where an OSM trail stops just short of the line it meets.")
        }
        return (parts.joined(separator: " · "), notes)
    }
}
