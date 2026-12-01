// Route planner data model: activities, preferences, access rules, planned routes, statistics,
// unit formatting and the planner's JSON files. Nothing here touches the trail network itself.
import AppKit
import MapKit

// MARK: - Activities, route types, styles

enum Activity: String, Codable, CaseIterable {
    case bike, run
    var label: String { self == .bike ? "Mountain Bike" : "Run" }
}

enum RouteType: String, Codable, CaseIterable {
    case pointToPoint, loop, outAndBack
    var label: String {
        switch self {
        case .pointToPoint: "Point to point"
        case .loop: "Loop"
        case .outAndBack: "Out & back"
        }
    }
}

enum BikeStyle: String, Codable, CaseIterable {
    case crossCountry, flow, enduro, longDistance, technical, climbing, descending, fireRoad, gravel, mixed, easy
    var label: String {
        switch self {
        case .crossCountry: "Cross-country"
        case .flow: "Flow"
        case .enduro: "Enduro-style (climb fire roads, descend trails)"
        case .longDistance: "Long distance"
        case .technical: "Technical singletrack"
        case .climbing: "Climbing-focused"
        case .descending: "Descending-focused"
        case .fireRoad: "Fire road"
        case .gravel: "Gravel"
        case .mixed: "Mixed terrain"
        case .easy: "Easy recreational"
        }
    }
    /// Used when you don't give a distance or duration.
    var defaultDistance: Double {
        switch self {
        case .longDistance: 56_000
        case .gravel: 40_000
        case .easy: 13_000
        case .technical: 16_000
        case .flow, .descending: 19_000
        default: 24_000
        }
    }
}

enum RunStyle: String, Codable, CaseIterable {
    case trail, road, mixed, easy, recovery, long, tempo, intervals, hills, crossCountry, flat, climbing
    var label: String {
        switch self {
        case .trail: "Trail run"
        case .road: "Road run"
        case .mixed: "Mixed surface"
        case .easy: "Easy run"
        case .recovery: "Recovery run"
        case .long: "Long run"
        case .tempo: "Tempo route"
        case .intervals: "Interval workout"
        case .hills: "Hill-repeat workout"
        case .crossCountry: "Cross-country course"
        case .flat: "Flat route"
        case .climbing: "Climbing-focused"
        }
    }
    var defaultDistance: Double {
        switch self {
        case .recovery: 5_000
        case .easy: 6_500
        case .long: 19_000
        case .trail, .mixed, .climbing: 10_000
        default: 8_000
        }
    }
}

enum SurfacePreference: String, Codable, CaseIterable {
    case any, dirt, gravel, paved
    var label: String {
        switch self {
        case .any: "Any surface"
        case .dirt: "Dirt (singletrack)"
        case .gravel: "Gravel / fire road"
        case .paved: "Paved"
        }
    }
}

enum SpeedLevel: String, Codable, CaseIterable {
    case relaxed, moderate, fast
    var factor: Double { self == .relaxed ? 0.8 : self == .fast ? 1.2 : 1 }
    var label: String { rawValue.capitalized }
}

/// Everything you can ask of a route. Distances and elevations are meters, durations seconds.
/// Nil means "no preference".
struct RoutePreferences: Codable, Equatable {
    var bikeStyle = BikeStyle.crossCountry
    var runStyle = RunStyle.trail
    var targetDistance: Double?
    var minDistance: Double?
    var maxDistance: Double?
    var targetGain: Double?
    var minGain: Double?
    var maxGain: Double?
    var targetDuration: Double?
    var maxDifficulty: Difficulty?
    var preferredDifficulty: Difficulty?
    var surface = SurfacePreference.any
    var minSingletrackPct: Double?
    var minFireRoadPct: Double?
    var maxPavementPct: Double?
    var maxGradientPct: Double?
    var avoidRepeats = true
    /// Bikes: only trails whose bike access is confirmed (not just assumed open).
    var confirmedAccessOnly = false
    /// Runs: allow informal (unofficial) trails.
    var allowInformal = false
    /// Out & back without a destination: where to turn around, measured from the start.
    var turnaroundDistance: Double?
    var speed = SpeedLevel.moderate

    /// The distance a generated route aims for: your target, else one implied by duration or limits, else the style's default.
    func effectiveTarget(_ activity: Activity) -> Double {
        if let t = targetDistance { return t }
        if let d = targetDuration { return d * RouteAnalyzer.typicalSpeed(activity, speed) }
        switch (minDistance, maxDistance) {
        case let (lo?, hi?): return (lo + hi) / 2
        case let (lo?, nil): return lo * 1.1
        case let (nil, hi?): return hi * 0.85
        default: return activity == .bike ? bikeStyle.defaultDistance : runStyle.defaultDistance
        }
    }
}

// MARK: - Access

/// How sure we are that you may ride (or run) a line.
enum AccessLevel: String, Codable, CaseIterable {
    case confirmed   // explicitly allowed by an OSM tag (or by you)
    case assumed     // no tag, but the map's default treats it as open (fire roads for bikes, trails on foot)
    case uncertain   // no tag and the map's default is "no" (most singletrack for bikes, informal trails on foot)
    case prohibited  // explicitly not allowed (hiking only for bikes)
    case closed      // marked temporarily closed by you

    var label: String {
        switch self {
        case .confirmed: "Confirmed"
        case .assumed: "Assumed open"
        case .uncertain: "Uncertain"
        case .prohibited: "Not allowed"
        case .closed: "Closed"
        }
    }
}

struct AccessInfo: Codable, Equatable {
    var level: AccessLevel
    var byUser: Bool
    var reason: String
}

private let bikeYesTags: Set<String> = ["yes", "designated", "permissive"]
private let noTags: Set<String> = ["no", "private", "dismount", "use_sidepath", "discouraged"]
let pavedSurfaces: Set<String> = ["asphalt", "concrete", "paved", "paving_stones", "concrete:plates",
                                  "concrete:lanes", "sett", "bricks", "metal", "wood", "chipseal"]

extension Trail {
    /// Bike access, with its evidence. Matches the map: solid lines are confirmed or assumed open.
    var bikeAccess: AccessInfo {
        if closed == true { return AccessInfo(level: .closed, byUser: true, reason: "Marked temporarily closed by you") }
        if legalSrc == "user" {
            return legal ? AccessInfo(level: .confirmed, byUser: true, reason: "Bikes allowed (set by you)")
                         : AccessInfo(level: .prohibited, byUser: true, reason: "No bikes (set by you)")
        }
        if let tag = bike {
            if bikeYesTags.contains(tag) {
                return informal == true ? AccessInfo(level: .prohibited, byUser: false, reason: "Informal (unofficial) trail")
                    : AccessInfo(level: .confirmed, byUser: false, reason: "OSM bicycle=\(tag)")
            }
            if noTags.contains(tag) { return AccessInfo(level: .prohibited, byUser: false, reason: "OSM bicycle=\(tag)") }
        }
        if informal == true { return AccessInfo(level: .prohibited, byUser: false, reason: "Informal (unofficial) trail") }
        switch cat {
        case .pavedBike: return AccessInfo(level: .confirmed, byUser: false, reason: "Paved bike path")
        case .fireRoad where legal:
            return AccessInfo(level: .assumed, byUser: false, reason: "Fire road with no bicycle tag — assumed open")
        default:
            return legal ? AccessInfo(level: .assumed, byUser: false, reason: "No clear bicycle tag — assumed open")
                : AccessInfo(level: .uncertain, byUser: false, reason: "No bicycle tag — treated as no bikes")
        }
    }

    /// Access on foot. Trails are open to walkers and runners unless tagged otherwise.
    var footAccess: AccessInfo {
        if closed == true { return AccessInfo(level: .closed, byUser: true, reason: "Marked temporarily closed by you") }
        if let tag = foot {
            if noTags.contains(tag) { return AccessInfo(level: .prohibited, byUser: false, reason: "OSM foot=\(tag)") }
            if bikeYesTags.contains(tag) || tag == "official" {
                return AccessInfo(level: .confirmed, byUser: false, reason: "OSM foot=\(tag)")
            }
        }
        if informal == true { return AccessInfo(level: .uncertain, byUser: false, reason: "Informal (unofficial) trail") }
        return AccessInfo(level: .assumed, byUser: false, reason: "No foot tag — trails are open on foot by default")
    }
}

// MARK: - Route network vocabulary

/// What kind of line a stretch of route is on.
enum EdgeKind: String, Codable, CaseIterable {
    case singletrack, fireRoad, pavedBike, walkway, city, road, connector
    var label: String {
        switch self {
        case .singletrack: "Singletrack"
        case .fireRoad: "Fire road"
        case .pavedBike: "Paved bike path"
        case .walkway: "Paved walkway"
        case .city: "City trail"
        case .road: "Road"
        case .connector: "Short unmapped link"
        }
    }
    init(_ c: TrailCategory) {
        switch c {
        case .singletrack: self = .singletrack
        case .fireRoad: self = .fireRoad
        case .pavedBike: self = .pavedBike
        case .walkway: self = .walkway
        case .city: self = .city
        }
    }
}

enum SurfaceClass: String, Codable, CaseIterable {
    case dirt, gravel, paved
    var label: String { self == .dirt ? "Dirt" : self == .gravel ? "Gravel" : "Paved" }
}

struct WayRef: Codable, Hashable {
    enum Kind: String, Codable { case trail, road, connector }
    var kind: Kind
    var id: Int
}

/// A coordinate you route through.
struct Waypoint: Codable, Equatable {
    var id = UUID()
    var lat: Double
    var lon: Double
    var name: String?
    /// The saved place this came from, if any.
    var locationID: UUID?

    init(_ c: CLLocationCoordinate2D, name: String? = nil, locationID: UUID? = nil) {
        lat = c.latitude; lon = c.longitude; self.name = name; self.locationID = locationID
    }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

// MARK: - Planned routes

/// A stretch of the route on one trail, road or connector. Indices point into the track.
struct RouteSegment: Codable, Equatable {
    var start: Int
    var end: Int
    var length: Double
    var way: WayRef
    var name: String?
    var kind: EdgeKind
    var surface: SurfaceClass
    var difficulty: Difficulty?
    var difficultySource: String?
    var access: AccessInfo
}

enum WorkoutRole: String, Codable, CaseIterable {
    case warmup, work, recovery, tempo, cooldown
    var label: String {
        switch self {
        case .warmup: "Warm-up"
        case .work: "Work"
        case .recovery: "Recovery"
        case .tempo: "Tempo"
        case .cooldown: "Cool-down"
        }
    }
    /// Validated categorical set (CVD ΔE ≥ 10 between neighbors); sections are always labeled too.
    var color: NSColor {
        switch self {
        case .warmup: NSColor(hex: "#257DE0")!
        case .work: NSColor(hex: "#EC4647")!
        case .recovery: NSColor(hex: "#00B894")!
        case .tempo: NSColor(hex: "#F47230")!
        case .cooldown: NSColor(hex: "#6A4CE2")!
        }
    }
}

/// A workout section along the track, in meters from the start (repeats are laid out in full).
struct WorkoutSection: Codable, Equatable {
    var start: Double
    var end: Double
    var role: WorkoutRole
    var label: String
}

/// "×6" on the map where a lap or hill is repeated.
struct RepeatMarker: Codable, Equatable {
    var lat: Double
    var lon: Double
    var count: Int
    var label: String
}

/// A route as traveled: repeats are expanded, so distance and climbing include every lap.
struct PlannedRoute: Codable, Equatable {
    var pts: [Double]                 // flattened lat, lon
    var segments: [RouteSegment]
    var waypointDistances: [Double]   // meters along the track for each waypoint
    var sections: [WorkoutSection] = []
    var repeats: [RepeatMarker] = []
    /// How this route meets (or misses) what you asked for. Shown under the route.
    var notes: [String] = []

    var coordinates: [CLLocationCoordinate2D] {
        stride(from: 0, to: pts.count - 1, by: 2).map { CLLocationCoordinate2D(latitude: pts[$0], longitude: pts[$0 + 1]) }
    }
    var length: Double { segments.reduce(0) { $0 + $1.length } }

    init(coordinates: [CLLocationCoordinate2D], segments: [RouteSegment], waypointDistances: [Double]) {
        pts = coordinates.flatMap { [$0.latitude, $0.longitude] }
        self.segments = segments
        self.waypointDistances = waypointDistances
    }

    /// The same route ridden the other way.
    func reversed() -> PlannedRoute {
        let n = pts.count / 2
        let total = length
        var r = PlannedRoute(coordinates: coordinates.reversed(),
                             segments: segments.reversed().map { s in
                                 var s = s
                                 (s.start, s.end) = (n - 1 - s.end, n - 1 - s.start)
                                 return s
                             },
                             waypointDistances: waypointDistances.reversed().map { total - $0 })
        r.sections = sections.reversed().map { WorkoutSection(start: total - $0.end, end: total - $0.start, role: $0.role, label: $0.label) }
        r.repeats = repeats
        r.notes = notes
        return r
    }
}

/// Track geometry prepared for drawing, hover and distance lookups.
final class RouteGeometry {
    let coordinates: [CLLocationCoordinate2D]
    let mapPoints: [MKMapPoint]
    let cumulative: [Double]   // meters from the start at each point

    init(_ route: PlannedRoute) {
        coordinates = route.coordinates
        mapPoints = coordinates.map(MKMapPoint.init)
        var c: [Double] = [0]
        c.reserveCapacity(mapPoints.count)
        for i in 1..<max(1, mapPoints.count) { c.append(c[i - 1] + mapPoints[i - 1].distance(to: mapPoints[i])) }
        cumulative = c
    }

    var length: Double { cumulative.last ?? 0 }

    /// The point `d` meters along the track.
    func coordinate(at d: Double) -> CLLocationCoordinate2D {
        guard coordinates.count > 1 else { return coordinates.first ?? CLLocationCoordinate2D() }
        let d = max(0, min(length, d))
        var lo = 0, hi = cumulative.count - 1
        while hi - lo > 1 { let mid = (lo + hi) / 2; if cumulative[mid] <= d { lo = mid } else { hi = mid } }
        let span = cumulative[hi] - cumulative[lo]
        let f = span > 0 ? (d - cumulative[lo]) / span : 0
        let a = mapPoints[lo], b = mapPoints[hi]
        return MKMapPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f).coordinate
    }

    /// Meters along the track of the point nearest `p`, and how far `p` is from it (map points).
    func project(_ p: MKMapPoint) -> (distance: Double, offTrack: Double) {
        guard mapPoints.count > 1 else { return (0, .infinity) }
        let hit = TrailStore.project(p, onto: mapPoints)
        let along = cumulative[hit.segment] + mapPoints[hit.segment].distance(to: hit.point)
        return (along, hit.distance)
    }

    /// The coordinates between two distances along the track.
    func slice(from a: Double, to b: Double) -> [CLLocationCoordinate2D] {
        guard b > a else { return [] }
        var out = [coordinate(at: a)]
        for (i, c) in cumulative.enumerated() where c > a && c < b { out.append(coordinates[i]) }
        out.append(coordinate(at: b))
        return out
    }
}

// MARK: - Statistics

struct ClimbSpan: Codable, Equatable {
    var start: Double, end: Double   // meters along the track
    var change: Double               // meters gained (climb) or lost (descent)
    var grade: Double                // average, as a fraction (negative for descents)
}

/// Heights along the track every ~20 m, smoothed against tile noise.
struct ElevationProfileData {
    var distances: [Double] = []
    var heights: [Double] = []       // smoothed
    var rawHeights: [Double] = []
    /// Fraction of samples with real elevation data. Below 0.6 the profile isn't shown.
    var coverage: Double = 0
    var climbs: [ClimbSpan] = []
    var descents: [ClimbSpan] = []

    var isUsable: Bool { coverage >= 0.6 && heights.count >= 2 }

    func height(at d: Double) -> Double? {
        guard isUsable else { return nil }
        guard let i = distances.firstIndex(where: { $0 >= d }) else { return heights.last }
        if i == 0 { return heights[0] }
        let f = (d - distances[i - 1]) / max(1e-9, distances[i] - distances[i - 1])
        return heights[i - 1] + (heights[i] - heights[i - 1]) * f
    }

    /// Grade over ±40 m around `d`, as a fraction.
    func grade(at d: Double) -> Double? {
        guard let a = height(at: max(0, d - 40)), let b = height(at: min(distances.last!, d + 40)) else { return nil }
        let span = min(distances.last!, d + 40) - max(0, d - 40)
        return span > 0 ? (b - a) / span : nil
    }
}

struct RouteStats {
    var distance: Double = 0
    var gain: Double?
    var loss: Double?
    var minElevation: Double?
    var maxElevation: Double?
    var averageGrade: Double?           // (gain + loss) / distance
    var maxSustainedGrade: Double?      // steepest 200 m stretch, signed
    var movingTime: Double = 0
    var byKind: [EdgeKind: Double] = [:]
    var bySurface: [SurfaceClass: Double] = [:]
    var byDifficulty: [String: Double] = [:]   // "Easy", …, "Unrated" — singletrack only
    var byAccess: [AccessLevel: Double] = [:]
    var userAccessLength: Double = 0
    var trailNames: [String] = []
    var roadNames: [String] = []
    var repeatedLength: Double = 0

    func share(_ meters: Double) -> Double { distance > 0 ? meters / distance * 100 : 0 }
    var pavementPct: Double { share((bySurface[.paved] ?? 0)) }
    var singletrackPct: Double { share(byKind[.singletrack] ?? 0) }
    var fireRoadPct: Double { share(byKind[.fireRoad] ?? 0) }
}

enum RouteAnalyzer {
    /// Typical moving speed in m/s, for turning a duration into a distance.
    static func typicalSpeed(_ activity: Activity, _ speed: SpeedLevel) -> Double {
        (activity == .bike ? 11.0 / 3.6 : 1000.0 / (6.5 * 60)) * speed.factor
    }

    /// Flat-ground speed in m/s on a kind of line.
    static func flatSpeed(_ activity: Activity, _ kind: EdgeKind, _ diff: Difficulty?, _ speed: SpeedLevel) -> Double {
        let kmh: Double
        if activity == .bike {
            switch kind {
            case .road: kmh = 22
            case .pavedBike: kmh = 18
            case .fireRoad: kmh = 14
            case .city, .walkway, .connector: kmh = 11
            case .singletrack: kmh = diff == .easy ? 13 : diff == .hard ? 8 : 11
            }
        } else {
            let minPerKm: Double
            switch kind {
            case .road, .pavedBike: minPerKm = 5.75
            case .walkway: minPerKm = 6
            case .city, .fireRoad, .connector: minPerKm = 6.25
            case .singletrack: minPerKm = diff == .hard ? 7.75 : 6.75
            }
            kmh = 60 / minPerKm
        }
        return kmh / 3.6 * speed.factor
    }

    /// Samples the track's elevation every ~20 m (using the same tiles and 2 m hysteresis as trail climbing,
    /// after a 100 m moving average) and works out every statistic. Run on the routing queue.
    static func analyze(_ route: PlannedRoute, activity: Activity, speed: SpeedLevel,
                        elevation: ElevationSource) -> (RouteStats, ElevationProfileData) {
        let geo = RouteGeometry(route)
        var stats = RouteStats()
        stats.distance = geo.length
        var profile = ElevationProfileData()

        // Samples every 20 m (and at the very end).
        let step = 20.0
        var ds = Array(stride(from: 0, to: geo.length, by: step))
        if geo.length > 0 { ds.append(geo.length) }
        var raw: [Double?] = ds.map { d in
            let c = geo.coordinate(at: d)
            return elevation.elevation(lat: c.latitude, lon: c.longitude)
        }
        let known = raw.compactMap { $0 }.count
        profile.coverage = ds.isEmpty ? 0 : Double(known) / Double(ds.count)
        if profile.coverage >= 0.6 && ds.count >= 2 {
            // Fill short gaps by interpolation so the profile is continuous.
            var last: Int?
            for i in raw.indices where raw[i] != nil {
                if let l = last, i - l > 1 {
                    for j in (l + 1)..<i {
                        let f = (ds[j] - ds[l]) / (ds[i] - ds[l])
                        raw[j] = raw[l]! + (raw[i]! - raw[l]!) * f
                    }
                }
                last = i
            }
            if let first = raw.firstIndex(where: { $0 != nil }) { for j in 0..<first { raw[j] = raw[first] } }
            if let lastKnown = raw.lastIndex(where: { $0 != nil }) { for j in lastKnown..<raw.count { raw[j] = raw[lastKnown] } }
            let h = raw.map { $0! }
            let smooth = movingAverage(h, radius: 2)
            profile.distances = ds
            profile.rawHeights = h
            profile.heights = smooth
            let (up, down) = hysteresis(smooth, threshold: 2)
            stats.gain = up
            stats.loss = down
            stats.minElevation = smooth.min()
            stats.maxElevation = smooth.max()
            stats.averageGrade = geo.length > 0 ? (up + down) / geo.length : nil
            stats.maxSustainedGrade = maxSustained(ds, smooth, window: 200)
            (profile.climbs, profile.descents) = climbsAndDescents(ds, smooth)
        }

        // Breakdowns and time from the segments.
        var time = 0.0
        var seenTrail = Set<String>(), seenRoad = Set<String>()
        var wayUse: [WayRef: Double] = [:]
        for s in route.segments {
            stats.byKind[s.kind, default: 0] += s.length
            stats.bySurface[s.surface, default: 0] += s.length
            if s.kind == .singletrack { stats.byDifficulty[s.difficulty?.label ?? "Unrated", default: 0] += s.length }
            stats.byAccess[s.access.level, default: 0] += s.length
            if s.access.byUser { stats.userAccessLength += s.length }
            if let n = s.name {
                if s.kind == .road { if seenRoad.insert(n).inserted { stats.roadNames.append(n) } }
                else if seenTrail.insert(n).inserted { stats.trailNames.append(n) }
            }
            time += s.length / flatSpeed(activity, s.kind, s.difficulty, speed)
            wayUse[s.way, default: 0] += s.length
        }
        if route.sections.isEmpty {
            // Repeats only count against loops that weren't meant to repeat (workouts repeat on purpose).
            stats.repeatedLength = repeatedLength(route)
        }
        // Climbing: bikes ~700 m of vertical per hour on top of flat time; runners ~6 s per meter.
        if let g = stats.gain {
            time += activity == .bike ? g / 700 * 3600 / speed.factor : g * 6 / speed.factor
            if activity == .run, let l = stats.loss { time += l * 1.0 / speed.factor }
        }
        stats.movingTime = time
        return (stats, profile)
    }

    /// Meters of track that retrace earlier parts of the route (out & backs count fully).
    static func repeatedLength(_ route: PlannedRoute) -> Double {
        let coords = route.coordinates
        guard coords.count > 1 else { return 0 }
        struct Key: Hashable { let a: Int64, b: Int64 }
        func k(_ c: CLLocationCoordinate2D) -> Int64 {
            Int64((c.latitude * 1e5).rounded()) << 32 | Int64(UInt32(bitPattern: Int32((c.longitude * 1e5).rounded())))
        }
        var seen = Set<Key>(), repeated = 0.0
        for i in 1..<coords.count {
            let a = k(coords[i - 1]), b = k(coords[i])
            if a == b { continue }
            let key = Key(a: min(a, b), b: max(a, b))
            if !seen.insert(key).inserted {
                repeated += MKMapPoint(coords[i - 1]).distance(to: MKMapPoint(coords[i]))
            }
        }
        return repeated
    }

    static func movingAverage(_ v: [Double], radius: Int) -> [Double] {
        guard v.count > 2 * radius else { return v }
        return v.indices.map { i in
            let lo = max(0, i - radius), hi = min(v.count - 1, i + radius)
            return v[lo...hi].reduce(0, +) / Double(hi - lo + 1)
        }
    }

    /// Climbing and descent, ignoring wiggles smaller than `threshold` meters.
    static func hysteresis(_ h: [Double], threshold: Double) -> (Double, Double) {
        guard var ref = h.first else { return (0, 0) }
        var up = 0.0, down = 0.0
        for x in h.dropFirst() {
            if x - ref >= threshold { up += x - ref; ref = x } else if ref - x >= threshold { down += ref - x; ref = x }
        }
        let rest = h.last! - ref
        if rest > 0 { up += rest } else { down -= rest }
        return (up, down)
    }

    /// Steepest average grade over any stretch of at least `window` meters (signed: negative = descent).
    static func maxSustained(_ d: [Double], _ h: [Double], window: Double) -> Double? {
        guard d.count >= 2 else { return nil }
        if d.last! < window { return (h.last! - h.first!) / max(1, d.last!) }
        var best = 0.0, j = 0
        for i in d.indices {
            while j < d.count && d[j] - d[i] < window { j += 1 }
            guard j < d.count else { break }
            let g = (h[j] - h[i]) / (d[j] - d[i])
            if abs(g) > abs(best) { best = g }
        }
        return best
    }

    /// Significant climbs and descents: at least 25 m of change at an average of 3% or more,
    /// found between turning points that ignore bumps under 10 m.
    static func climbsAndDescents(_ d: [Double], _ h: [Double]) -> ([ClimbSpan], [ClimbSpan]) {
        guard h.count >= 2 else { return ([], []) }
        var turns = [0]
        var dir = 0, ext = 0
        for i in 1..<h.count {
            if dir >= 0 && h[i] > h[ext] { ext = i; if dir == 0 && h[i] - h[turns.last!] >= 10 { dir = 1 } }
            if dir <= 0 && h[i] < h[ext] { ext = i; if dir == 0 && h[turns.last!] - h[i] >= 10 { dir = -1 } }
            if dir == 1 && h[ext] - h[i] >= 10 { turns.append(ext); dir = -1; ext = i }
            else if dir == -1 && h[i] - h[ext] >= 10 { turns.append(ext); dir = 1; ext = i }
        }
        if ext != turns.last! { turns.append(ext) }
        if turns.last! != h.count - 1 { turns.append(h.count - 1) }
        var climbs: [ClimbSpan] = [], descents: [ClimbSpan] = []
        for (a, b) in zip(turns, turns.dropFirst()) where d[b] > d[a] {
            let change = h[b] - h[a], len = d[b] - d[a]
            let span = ClimbSpan(start: d[a], end: d[b], change: abs(change), grade: change / len)
            if abs(change) >= 25 && abs(change) / len >= 0.03 {
                if change > 0 { climbs.append(span) } else { descents.append(span) }
            }
        }
        return (climbs, descents)
    }
}

// MARK: - Units and formatting

enum Units: String, Codable, CaseIterable {
    case imperial, metric
    var label: String { self == .imperial ? "mi / ft" : "km / m" }
}

enum Fmt {
    /// Set by the route planner from your saved preference. Read on the main thread.
    static var units = Units.imperial

    static func distance(_ m: Double, units: Units = Fmt.units) -> String {
        if units == .metric {
            return m < 1000 ? "\(Int(m.rounded())) m" : String(format: m < 10_000 ? "%.2f km" : "%.1f km", m / 1000)
        }
        let mi = m / 1609.344
        return mi < 0.1 ? "\(Int((m * 3.28084).rounded())) ft" : String(format: mi < 10 ? "%.2f mi" : "%.1f mi", mi)
    }

    static func elevation(_ m: Double, units: Units = Fmt.units) -> String {
        units == .metric ? "\(grouped(Int(m.rounded()))) m" : "\(grouped(Int((m * 3.28084).rounded()))) ft"
    }

    static func duration(_ s: Double) -> String {
        let min = Int((s / 60).rounded())
        return min < 60 ? "\(min) min" : "\(min / 60) h \(min % 60) min"
    }

    static func percent(_ v: Double) -> String { "\(Int(v.rounded()))%" }
    static func grade(_ g: Double) -> String { String(format: "%.1f%%", g * 100) }

    static func grouped(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    static var distanceUnit: String { units == .metric ? "km" : "mi" }
    static var elevationUnit: String { units == .metric ? "m" : "ft" }

    /// Parses a distance typed into a field. Bare numbers use the display unit (mi or km);
    /// "800 m", "5k", "2 mi", "3000 ft" work too. Empty → nil.
    static func parseDistance(_ s: String, units: Units = Fmt.units) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: "")
        guard !t.isEmpty else { return nil }
        let number = t.prefix { "0123456789.".contains($0) }
        guard let v = Double(number) else { return nil }
        let unit = t.dropFirst(number.count).trimmingCharacters(in: .whitespaces)
        switch unit {
        case "m", "meter", "meters", "metre", "metres": return v
        case "km", "k", "kilometer", "kilometers": return v * 1000
        case "mi", "mile", "miles": return v * 1609.344
        case "ft", "feet", "foot": return v * 0.3048
        case "": return units == .metric ? v * 1000 : v * 1609.344
        default: return nil
        }
    }

    /// Parses an elevation: bare numbers use ft or m.
    static func parseElevation(_ s: String, units: Units = Fmt.units) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: "")
        guard !t.isEmpty else { return nil }
        let number = t.prefix { "0123456789.".contains($0) }
        guard let v = Double(number) else { return nil }
        let unit = t.dropFirst(number.count).trimmingCharacters(in: .whitespaces)
        switch unit {
        case "m", "meters": return v
        case "ft", "feet": return v * 0.3048
        case "": return units == .metric ? v : v * 0.3048
        default: return nil
        }
    }

    /// A distance in the display unit for an editable field ("12.5"), or "" for nil.
    static func distanceField(_ m: Double?) -> String {
        guard let m else { return "" }
        let v = units == .metric ? m / 1000 : m / 1609.344
        return v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v)
    }

    static func elevationField(_ m: Double?) -> String {
        guard let m else { return "" }
        return String(Int((units == .metric ? m : m * 3.28084).rounded()))
    }
}

// MARK: - Planner files

/// Where the route planner keeps routes, places and preferences: next to edits.json in the project's
/// data folder, else Application Support. `MARINTRAIL_DATA_DIR` overrides it (the self-test uses that).
/// These files are never touched by trail-edit undo or Revert All.
enum PlannerFiles {
    static let directory: URL = {
        if let path = ProcessInfo.processInfo.environment["MARINTRAIL_DATA_DIR"] { return URL(fileURLWithPath: path) }
        if let project = Bundle.main.object(forInfoDictionaryKey: "MarinTrailProjectDir") as? String {
            let dataDir = URL(fileURLWithPath: project).appendingPathComponent("data", isDirectory: true)
            if FileManager.default.fileExists(atPath: dataDir.path) { return dataDir }
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Marin Trail Project")
    }()

    static func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    /// Reads a versioned file. If it exists but can't be read (damaged, or from a newer app), it's
    /// moved aside to `<name>-unreadable-<date>.json` so the next save can't destroy it.
    static func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        let u = url(name)
        guard let data = try? Data(contentsOf: u) else { return nil }
        do { return try JSONDecoder.planner.decode(T.self, from: data) } catch {
            NSLog("Marin Trail Project: couldn't read \(u.path): \(error)")
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let aside = u.deletingPathExtension().appendingPathExtension("unreadable-\(stamp).json")
            try? FileManager.default.moveItem(at: u, to: aside)
            return nil
        }
    }

    /// Atomic write (a crash mid-save leaves the old file intact).
    @discardableResult
    static func write<T: Encodable>(_ value: T, _ name: String) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder.planner.encode(value).write(to: url(name), options: .atomic)
            return true
        } catch {
            NSLog("Marin Trail Project: couldn't save \(name): \(error)")
            return false
        }
    }
}

extension JSONEncoder {
    static var planner: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

extension JSONDecoder {
    static var planner: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

/// A stable (cross-launch) hash, for noticing when a trail a saved route uses has changed.
/// Swift's Hasher is randomized per launch, so it can't be used for this.
struct StableHash {
    private(set) var value: UInt64 = 0xcbf29ce484222325
    mutating func add(_ v: UInt64) {
        for i in 0..<8 { value = (value ^ ((v >> (UInt64(i) * 8)) & 0xff)) &* 0x100000001b3 }
    }
    mutating func add(_ d: Double) { add(d.bitPattern) }
    mutating func add(_ s: String?) { for b in (s ?? "∅").utf8 { add(UInt64(b)) } }
    mutating func add(_ b: Bool) { add(UInt64(b ? 1 : 2)) }
}
