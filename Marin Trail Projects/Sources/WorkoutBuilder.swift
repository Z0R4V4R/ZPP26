// Running workouts: distance intervals, hill repeats and custom block workouts, laid onto real routes.
// Repeats are expanded into the track, so distance and climbing include every rep.
import Foundation
import MapKit

enum WorkoutKind: String, Codable, CaseIterable {
    case intervals, hills, custom
    var label: String { self == .intervals ? "Distance intervals" : self == .hills ? "Hill repeats" : "Custom" }
}

enum IntervalVenue: String, Codable, CaseIterable {
    case auto, lap, continuous
    var label: String {
        switch self {
        case .auto: "Best available"
        case .lap: "Repeat a loop"
        case .continuous: "One continuous route"
        }
    }
}

enum GradientPreference: String, Codable, CaseIterable {
    case flat, gentle, any
    var label: String { self == .flat ? "Flat (≤2%)" : self == .gentle ? "Gentle (≤4%)" : "Any" }
    var maxGrade: Double? { self == .flat ? 0.02 : self == .gentle ? 0.04 : nil }
}

enum HillRecovery: String, Codable, CaseIterable {
    case jogDown, walkDown
    var label: String { self == .jogDown ? "Jog back down" : "Walk back down" }
}

struct WorkoutBlock: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case warmup, work, recovery, tempo, cooldown, repeatBlock
        var label: String {
            switch self {
            case .warmup: "Warm-up"
            case .work: "Work interval"
            case .recovery: "Recovery"
            case .tempo: "Tempo"
            case .cooldown: "Cool-down"
            case .repeatBlock: "Repeat"
            }
        }
        var role: WorkoutRole? {
            switch self {
            case .warmup: .warmup
            case .work: .work
            case .recovery: .recovery
            case .tempo: .tempo
            case .cooldown: .cooldown
            case .repeatBlock: nil
            }
        }
        /// Default pace (min/km) used to turn a time into a distance. Only for laying out the route.
        var paceMinPerKm: Double {
            switch self {
            case .work: 4.75
            case .tempo: 5.25
            default: 6.5
            }
        }
    }
    var kind: Kind
    var distance: Double?
    var duration: Double?
    /// Repeat: how many times in total, and how many blocks before it are repeated.
    var count = 2
    var span = 2
}

struct WorkoutPlan: Codable, Equatable {
    var kind: WorkoutKind
    // Distance intervals
    var intervalDistance = 800.0
    var reps = 6
    var recoveryDistance: Double? = 400
    var recoveryTime: Double?
    var warmup = 1609.344
    var cooldown = 1609.344
    var gradient = GradientPreference.flat
    var surface = SurfacePreference.any
    var venue = IntervalVenue.auto
    // Hill repeats
    var hillLength = 200.0
    var hillGrade = 6.0          // percent
    var hillRecovery = HillRecovery.jogDown
    // Custom
    var blocks: [WorkoutBlock] = [
        WorkoutBlock(kind: .warmup, distance: 1600),
        WorkoutBlock(kind: .work, distance: 1000),
        WorkoutBlock(kind: .recovery, duration: 120),
        WorkoutBlock(kind: .repeatBlock, count: 4, span: 2),
        WorkoutBlock(kind: .cooldown, distance: 1600),
    ]

    init(kind: WorkoutKind) {
        self.kind = kind
        if kind == .hills { reps = 6; warmup = 2000; cooldown = 2000 }
    }

    /// The custom workout as a flat list of sections (repeats expanded). Times become distances at
    /// default paces; `timed` marks those so the route can say so.
    func expandedBlocks() -> [(role: WorkoutRole, distance: Double, label: String, timed: Bool)] {
        var expansions: [[(WorkoutRole, Double, String, Bool)]] = []
        var workCount = 0
        for (i, b) in blocks.enumerated() {
            if b.kind == .repeatBlock {
                let from = max(0, i - b.span)
                let src = expansions[from..<i].flatMap { $0 }
                var extra: [(WorkoutRole, Double, String, Bool)] = []
                for _ in 0..<max(0, b.count - 1) {
                    for item in src {
                        var it = item
                        if it.0 == .work { workCount += 1; it.2 = "Rep \(workCount)" }
                        extra.append(it)
                    }
                }
                expansions.append(extra)
                continue
            }
            let role = b.kind.role!
            let timed = b.distance == nil && b.duration != nil
            let d = b.distance ?? (b.duration ?? 0) / 60 / b.kind.paceMinPerKm * 1000
            var label = role.label
            if role == .work { workCount += 1; label = "Rep \(workCount)" }
            expansions.append([(role, d, label, timed)])
        }
        return expansions.flatMap { $0 }.map { (role: $0.0, distance: $0.1, label: $0.2, timed: $0.3) }
    }

    var summary: String {
        switch kind {
        case .intervals:
            let rec = recoveryTime.map { "\(Int($0)) s rest" } ?? recoveryDistance.map { "\(Fmt.distance($0)) recovery" } ?? "no recovery"
            return "\(reps) × \(Fmt.distance(intervalDistance)) with \(rec) · warm-up \(Fmt.distance(warmup)) · cool-down \(Fmt.distance(cooldown))"
        case .hills:
            return "\(reps) × \(Fmt.distance(hillLength)) hill at ~\(Int(hillGrade))% · \(hillRecovery.label.lowercased()) · warm-up \(Fmt.distance(warmup)) · cool-down \(Fmt.distance(cooldown))"
        case .custom:
            let total = expandedBlocks().reduce(0) { $0 + $1.distance }
            return "\(blocks.count) blocks · \(Fmt.distance(total)) in total"
        }
    }
}

extension RouteEngine {
    /// Builds a workout from the job's start. Up to three alternatives for hills and loops.
    func buildWorkout(_ plan: WorkoutPlan, job: PlanJob, _ g: RoutingGraph) throws -> [RouteCandidate] {
        guard let startWP = job.waypoints.first else { throw RouteError.needsPoints("Set a start for the workout first.") }
        var job = job
        job.activity = .run
        job.routeType = .loop
        job.prefs.surface = plan.surface
        if plan.kind != .hills, let mg = plan.gradient.maxGrade { job.prefs.maxGradientPct = mg * 100 }
        var model = job.model
        if plan.kind != .hills && plan.gradient != .any { model.climbPerMeter = max(model.climbPerMeter, 10) }
        let start = try anchors([startWP], g, model.rules)[0]
        switch plan.kind {
        case .intervals: return try intervals(plan, job: job, model: model, start: start, startWP: startWP, g)
        case .hills: return try hills(plan, job: job, model: model, start: start, startWP: startWP, g)
        case .custom: return try custom(plan, job: job, model: model, start: start, startWP: startWP, g)
        }
    }

    // MARK: Continuous workouts (intervals laid along one loop, custom blocks)

    private func continuous(_ items: [(role: WorkoutRole, distance: Double, label: String, timed: Bool)],
                            job: PlanJob, model: CostModel, start: Anchor, startWP: Waypoint, _ g: RoutingGraph,
                            title: String, extraNotes: [String]) throws -> [RouteCandidate] {
        let total = items.reduce(0) { $0 + $1.distance }
        guard total > 50 else { throw RouteError.needsPoints("The workout has no distance. Add distances or times to its blocks.") }
        var prefs = job.prefs
        prefs.targetDistance = total
        let raw = loopCandidates(start, target: total, model: model, prefs: prefs, g: g)
        guard !raw.isEmpty else { throw RouteError.nothingFound("Couldn't find a \(Fmt.distance(total)) loop from the start for this workout.") }
        return pickDistinct(raw, count: 2).enumerated().map { i, c in
            var cand = finish(c.legs, job: job, g: g, waypoints: [startWP], routeType: .loop,
                              title: "\(title) \(["A", "B"][i])", target: total)
            let length = cand.route.length
            var d = 0.0
            var sections: [WorkoutSection] = []
            for (k, it) in items.enumerated() {
                // The last section absorbs any difference between the loop and the plan.
                let end = k == items.count - 1 ? length : min(length, d + it.distance)
                sections.append(WorkoutSection(start: min(d, length), end: end, role: it.role,
                                               label: it.label + (it.timed ? " (time)" : "")))
                d = end
            }
            cand.route.sections = sections
            if abs(length - total) > 50 {
                cand.route.notes.insert("The loop is \(Fmt.distance(length)), so the final section is \(Fmt.distance(sections.last!.end - sections.last!.start)) instead of \(Fmt.distance(items.last!.distance)).", at: 0)
            }
            cand.route.notes = extraNotes + cand.route.notes
            return cand
        }
    }

    // MARK: Intervals

    private func intervals(_ plan: WorkoutPlan, job: PlanJob, model: CostModel, start: Anchor, startWP: Waypoint,
                           _ g: RoutingGraph) throws -> [RouteCandidate] {
        let recovery = plan.recoveryTime == nil ? (plan.recoveryDistance ?? 0) : 0
        var items: [(role: WorkoutRole, distance: Double, label: String, timed: Bool)] = [(.warmup, plan.warmup, "Warm-up", false)]
        for r in 1...max(1, plan.reps) {
            items.append((.work, plan.intervalDistance, "Rep \(r)", false))
            if r < plan.reps {
                if let t = plan.recoveryTime { items.append((.recovery, 0, "Rest \(Int(t)) s", false)) }
                else if recovery > 0 { items.append((.recovery, recovery, "Recovery", false)) }
            }
        }
        items.append((.cooldown, plan.cooldown, "Cool-down", false))
        let restNote = plan.recoveryTime.map { ["Recoveries are \(Int($0)) s standing or walking rests, so they add no distance."] } ?? []

        if plan.venue != .continuous, let lap = try? lapWorkout(plan, recovery: recovery, job: job, model: model,
                                                                start: start, startWP: startWP, g) {
            var l = lap
            l.route.notes = restNote + l.route.notes
            return [l]
        }
        if plan.venue == .lap {
            throw RouteError.nothingFound("No loop of about \(Fmt.distance(plan.intervalDistance)) was found near the start. Try “One continuous route”.")
        }
        return try continuous(items, job: job, model: model, start: start, startWP: startWP, g, title: "Intervals",
                              extraNotes: restNote + ["Intervals are laid out along one continuous loop (no loop of the interval distance was found nearby)."])
    }

    /// A loop close to the interval distance near the start, run once per rep, with warm-up and
    /// cool-down routes to and from it. Fails if no loop within 20% of the interval distance exists.
    private func lapWorkout(_ plan: WorkoutPlan, recovery: Double, job: PlanJob, model: CostModel, start: Anchor,
                            startWP: Waypoint, _ g: RoutingGraph) throws -> RouteCandidate {
        let I = plan.intervalDistance
        var prefs = job.prefs
        prefs.avoidRepeats = true
        prefs.targetDistance = I
        func bestLap(from a: Anchor) -> RawCandidate? {
            loopCandidates(a, target: I, model: model, prefs: prefs, g: g)
                .filter { $0.metrics.repeated < $0.metrics.length * 0.15 }
                .min { lapScore($0, I) < lapScore($1, I) }
        }
        func lapScore(_ c: RawCandidate, _ I: Double) -> Double {
            abs(c.metrics.length - I) / I * 3 + (c.metrics.gain + c.metrics.loss) / max(c.metrics.length, 1) * 20
        }
        var lap: (RawCandidate, Anchor)? = bestLap(from: start).map { ($0, start) }
        if lap.map({ abs($0.0.metrics.length - I) / I > 0.2 }) ?? true {
            // Look for laps around where the warm-up would end.
            let tree = g.tree(from: start, model: model, maxLength: max(plan.warmup, 800) * 1.1)
            let origin = RoutingGraph.xy(start.coordinate)
            var bySector: [Int: Int32] = [:]
            for n in 0..<Int32(g.nodeCount) where tree.length[Int(n)] < .infinity && tree.length[Int(n)] > max(plan.warmup, 800) * 0.5
                && g.degree(n) >= 3 {
                let p = RoutingGraph.xy(g.nodes[Int(n)])
                let sector = Int(((atan2(p.x - origin.x, p.y - origin.y) + .pi) / (2 * .pi) * 6).rounded(.down)) % 6
                if bySector[sector] == nil || tree.length[Int(n)] > tree.length[Int(bySector[sector]!)] { bySector[sector] = n }
            }
            for (_, n) in bySector {
                guard let a = g.anchor(atNode: n), let c = bestLap(from: a) else { continue }
                if lap == nil || lapScore(c, I) < lapScore(lap!.0, I) { lap = (c, a) }
            }
        }
        guard let (best, lapStart) = lap, abs(best.metrics.length - I) / I <= 0.2 else {
            throw RouteError.nothingFound("No lap found")
        }
        let lapPieces = best.legs.flatMap { $0 }
        let L = best.metrics.length
        let D = Double(plan.reps) * I + Double(max(0, plan.reps - 1)) * recovery
        var repeated: [PathPiece] = []
        var left = D
        while left > 0.5 {
            if left >= L { repeated += lapPieces; left -= L } else { repeated += prefix(lapPieces, length: left); left = 0 }
        }
        guard let warm = stretch(from: start, to: lapStart, target: plan.warmup, model: model, g: g),
              let end = g.anchor(on: repeated, at: D),
              let cool = stretch(from: end, to: start, target: plan.cooldown, model: model, g: g,
                                 avoid: Set(warm.map(\.edge))) else {
            throw RouteError.noPath("Couldn't connect the start to the lap.")
        }
        var cand = finish([warm, repeated, cool], job: job, g: g, waypoints: [startWP], routeType: .loop,
                          title: "Intervals on a \(Fmt.distance(L)) loop", target: nil)
        let W = warm.reduce(0) { $0 + $1.length }
        var sections = [WorkoutSection(start: 0, end: W, role: .warmup, label: "Warm-up")]
        var d = W
        for r in 1...max(1, plan.reps) {
            sections.append(WorkoutSection(start: d, end: d + I, role: .work, label: "Rep \(r)"))
            d += I
            if r < plan.reps {
                if let t = plan.recoveryTime { sections.append(WorkoutSection(start: d, end: d, role: .recovery, label: "Rest \(Int(t)) s")) }
                else if recovery > 0 { sections.append(WorkoutSection(start: d, end: d + recovery, role: .recovery, label: "Recovery")); d += recovery }
            }
        }
        sections.append(WorkoutSection(start: d, end: cand.route.length, role: .cooldown, label: "Cool-down"))
        cand.route.sections = sections
        let mid = g.anchor(on: lapPieces, at: L / 2)!.coordinate
        let laps = Int(ceil(D / L - 0.01))
        cand.route.repeats = [RepeatMarker(lat: mid.latitude, lon: mid.longitude, count: laps,
                                           label: "×\(laps) laps")]
        cand.route.notes.insert("Each rep is one \(Fmt.distance(L)) lap (target \(Fmt.distance(I))); reps are measured at exactly \(Fmt.distance(I)) along it.", at: 0)
        if abs(W - plan.warmup) > plan.warmup * 0.15 { cand.route.notes.append("Warm-up is \(Fmt.distance(W)) (target \(Fmt.distance(plan.warmup))).") }
        return cand
    }

    // MARK: Hills

    private struct Hill { var pieces: [PathPiece]; var length: Double; var grade: Double; var spread: Double; var score: Double }

    private func hills(_ plan: WorkoutPlan, job: PlanJob, model: CostModel, start: Anchor, startWP: Waypoint,
                       _ g: RoutingGraph) throws -> [RouteCandidate] {
        guard g.hasElevation else { throw RouteError.nothingFound("Hill repeats need elevation data, which isn't available right now.") }
        let reach = max(plan.warmup, 1500) * 1.3
        var search = model
        search.climbPerMeter = 0
        let tree = g.tree(from: start, model: search, maxLength: reach)
        let target = plan.hillGrade / 100
        var found: [Hill] = []
        for u in 0..<Int32(g.nodeCount) where tree.length[Int(u)] < .infinity {
            for e in g.edges(at: u) {
                guard let hill = climb(from: u, first: e, length: plan.hillLength, grade: target, rules: model.rules, g) else { continue }
                var h = hill
                h.score = abs(h.grade - target) / target + h.spread / target * 0.6 + tree.length[Int(u)] / reach * 0.4
                found.append(h)
            }
        }
        // Distinct hills: no shared edges.
        var picked: [Hill] = []
        for h in found.sorted(by: { $0.score < $1.score }) {
            let edges = Set(h.pieces.map(\.edge))
            if picked.allSatisfy({ Set($0.pieces.map(\.edge)).isDisjoint(with: edges) }) { picked.append(h) }
            if picked.count == 3 { break }
        }
        guard !picked.isEmpty else {
            throw RouteError.nothingFound("No climb of about \(Fmt.distance(plan.hillLength)) at \(Int(plan.hillGrade))% was found within \(Fmt.distance(reach)) of the start.")
        }
        return try picked.enumerated().map { i, hill in
            let bottom = g.anchor(on: hill.pieces, at: 0)!
            guard let warm = stretch(from: start, to: bottom, target: plan.warmup, model: model, g: g),
                  let cool = stretch(from: bottom, to: start, target: plan.cooldown, model: model, g: g,
                                     avoid: Set(warm.map(\.edge))) else {
                throw RouteError.noPath("Couldn't connect the start to the hill.")
            }
            var legs = [warm]
            for _ in 0..<max(1, plan.reps) { legs.append(hill.pieces); legs.append(RoutingGraph.reverse(hill.pieces)) }
            legs.append(cool)
            var cand = finish(legs, job: job, g: g, waypoints: [startWP], routeType: .loop,
                              title: "Hill \(["A", "B", "C"][i]): \(Fmt.distance(hill.length)) at \(Fmt.grade(hill.grade))", target: nil)
            let W = warm.reduce(0) { $0 + $1.length }
            var sections = [WorkoutSection(start: 0, end: W, role: .warmup, label: "Warm-up")]
            var d = W
            for r in 1...max(1, plan.reps) {
                sections.append(WorkoutSection(start: d, end: d + hill.length, role: .work, label: "Hill \(r) up"))
                d += hill.length
                sections.append(WorkoutSection(start: d, end: d + hill.length, role: .recovery,
                                               label: plan.hillRecovery == .jogDown ? "Jog down" : "Walk down"))
                d += hill.length
            }
            sections.append(WorkoutSection(start: d, end: cand.route.length, role: .cooldown, label: "Cool-down"))
            cand.route.sections = sections
            let mid = g.anchor(on: hill.pieces, at: hill.length / 2)!.coordinate
            cand.route.repeats = [RepeatMarker(lat: mid.latitude, lon: mid.longitude, count: plan.reps, label: "×\(plan.reps) hill")]
            let name = hill.pieces.compactMap { g.way(of: $0.edge).name }.first
            cand.route.notes.insert("Hill\(name.map { " on \($0)" } ?? ""): \(Fmt.distance(hill.length)) averaging \(Fmt.grade(hill.grade)) (grade varies ±\(Fmt.grade(hill.spread)) along it).", at: 0)
            return cand
        }
    }

    /// Follows the network uphill from node `u` along `first`, at each junction taking the line whose
    /// grade is closest to the target, until `length` meters. Nil if it stops climbing or is too short.
    private func climb(from u: Int32, first: Int32, length: Double, grade: Double, rules: AccessRules,
                       _ g: RoutingGraph) -> Hill? {
        var pieces: [PathPiece] = []
        var node = u, edge = first, total = 0.0
        var used = Set<Int32>()
        while total < length {
            let ed = g.edges[Int(edge)]
            guard ed.a != ed.b, !used.contains(edge), ed.heights.count >= 2,
                  g.allows(edge, forward: true, rules), g.allows(edge, forward: false, rules) else { break }
            let forward = ed.a == node
            let rise = Double(ed.heights.last! - ed.heights.first!) * (forward ? 1 : -1)
            guard rise / ed.length > 0.01 else { break }
            used.insert(edge)
            let take = min(ed.length, length - total)
            let from = forward ? 0 : ed.length
            pieces.append(PathPiece(edge: edge, from: from, to: forward ? take : ed.length - take))
            total += take
            node = forward ? ed.b : ed.a
            guard total < length else { break }
            // Next: the uphill line with grade closest to the target.
            var next: (Int32, Double)?
            for e in g.edges(at: node) where !used.contains(e) {
                let n = g.edges[Int(e)]
                guard n.heights.count >= 2 else { continue }
                let fw = n.a == node
                let gr = Double(n.heights.last! - n.heights.first!) * (fw ? 1 : -1) / n.length
                guard gr > 0.01 else { continue }
                if abs(gr - grade) < abs((next?.1 ?? .infinity) - grade) { next = (e, gr) }
            }
            guard let (e, _) = next else { break }
            edge = e
        }
        guard total >= length * 0.85 else { return nil }
        // Grade from the edge heights every ~20 m.
        var hs: [Double] = []
        var d = 0.0
        while d <= total {
            var left = d
            for p in pieces {
                if left <= p.length + 1e-6 {
                    let off = p.forward ? p.from + left : p.from - left
                    if let h = g.edges[Int(p.edge)].height(at: off) { hs.append(h) }
                    break
                }
                left -= p.length
            }
            d += 20
        }
        guard hs.count >= 3 else { return nil }
        let avg = (hs.last! - hs.first!) / (Double(hs.count - 1) * 20)
        let steps = zip(hs, hs.dropFirst()).map { ($1 - $0) / 20 }
        let mean = steps.reduce(0, +) / Double(steps.count)
        let spread = (steps.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(steps.count)).squareRoot()
        guard avg > 0.015 else { return nil }
        return Hill(pieces: pieces, length: total, grade: avg, spread: spread, score: 0)
    }

    // MARK: Custom

    private func custom(_ plan: WorkoutPlan, job: PlanJob, model: CostModel, start: Anchor, startWP: Waypoint,
                        _ g: RoutingGraph) throws -> [RouteCandidate] {
        let items = plan.expandedBlocks()
        let timed = items.contains { $0.timed }
        let note = timed ? ["Timed blocks are laid out at default paces (work 4:45/km, tempo 5:15/km, easy 6:30/km); your actual distance depends on your pace."] : []
        return try continuous(items, job: job, model: model, start: start, startWP: startWP, g, title: "Workout", extraNotes: note)
    }
}
