// The route planner's network: every trail (including your edits and new trails) and every street,
// split into edges at the points where lines share a vertex. Built on the routing queue from a
// snapshot of the trails, so planning a route never touches TrailStore.
//
// Connections follow the data, never geometry alone:
// - Lines connect only where they share an OSM vertex (rounded to 5 decimals, ~1 m). A trail that
//   crosses a road on a bridge, or passes over a tunnel, shares no vertex, so it isn't connected.
// - Your edited and new trails are attached where their points sit within 3 m of another line
//   (edit mode snaps clicks onto trails by projection, which doesn't create a shared vertex).
// - A trail end that touches nothing, within 8 m of another line (not a bridge or tunnel), gets a
//   short "unmapped link" edge: OSM often stops a trail a few meters short of the road it meets.
//   Routes list these links, and nothing longer is ever bridged.
import Foundation
import MapKit

// MARK: - Streets

struct Road: Codable {
    let id: Int
    let name: String?
    let hw: String
    let surface: String?
    let bike: String?
    let foot: String?
    let oneway: Int?
    let onewayBike: Int?
    let bridge: Bool?
    let pts: [Double]

    var coordinates: [CLLocationCoordinate2D] {
        stride(from: 0, to: pts.count - 1, by: 2).map { CLLocationCoordinate2D(latitude: pts[$0], longitude: pts[$0 + 1]) }
    }

    /// Streets bundled with the app (Resources/roads.json, written by tools/update_data.sh).
    static func loadBundled() -> [Road] {
        struct File: Codable { let roads: [Road] }
        guard let url = Bundle.main.url(forResource: "roads", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        return file.roads
    }
}

// MARK: - Graph pieces

/// What the router knows about one trail, street or link.
struct WayInfo {
    let ref: WayRef
    let name: String?
    let kind: EdgeKind
    let surface: SurfaceClass
    let difficulty: Difficulty?
    let difficultySource: String?
    let bike: AccessInfo
    let foot: AccessInfo
    /// 0 = both ways, 1 = only in drawing order, -1 = only against it.
    let onewayBike: Int
    let onewayFoot: Int
    let bridge: Bool
    /// Streets: 0 = neighborhood, 1 = tertiary, 2 = secondary / primary.
    let roadClass: Int

    init(trail t: Trail) {
        ref = WayRef(kind: .trail, id: t.id)
        name = t.name
        kind = EdgeKind(t.cat)
        let paved = t.surface.map { pavedSurfaces.contains($0) } ?? false
        switch t.cat {
        case .singletrack: surface = paved ? .paved : .dirt
        case .fireRoad: surface = paved ? .paved : .gravel
        case .pavedBike, .walkway: surface = t.surface == nil || paved ? .paved : .gravel
        case .city: surface = paved ? .paved : .dirt
        }
        difficulty = t.cat == .singletrack ? (t.diff ?? .intermediate) : nil
        difficultySource = t.cat == .singletrack ? t.diffSrc : nil
        bike = t.bikeAccess
        foot = t.footAccess
        let general = t.oneway ?? 0
        onewayBike = t.onewayBike.map { $0 == 0 ? 0 : $0 } ?? general
        onewayFoot = general
        bridge = t.bridge == true
        roadClass = 0
    }

    init(road r: Road) {
        ref = WayRef(kind: .road, id: r.id)
        name = r.name
        kind = .road
        surface = r.surface.map { pavedSurfaces.contains($0) ? .paved : .gravel } ?? .paved
        difficulty = nil
        difficultySource = nil
        let bikeNo = r.bike.map { ["no", "use_sidepath", "private"].contains($0) } ?? false
        let footNo = r.foot.map { ["no", "use_sidepath", "private"].contains($0) } ?? false
        bike = bikeNo ? AccessInfo(level: .prohibited, byUser: false, reason: "OSM bicycle=\(r.bike!)")
            : AccessInfo(level: .confirmed, byUser: false, reason: "Public road")
        foot = footNo ? AccessInfo(level: .prohibited, byUser: false, reason: "OSM foot=\(r.foot!)")
            : AccessInfo(level: .confirmed, byUser: false, reason: "Public road")
        onewayBike = r.onewayBike == 0 ? 0 : (r.onewayBike ?? r.oneway ?? 0)
        onewayFoot = 0   // one-way streets don't restrict pedestrians
        bridge = r.bridge == true
        roadClass = ["primary", "secondary"].contains(r.hw) ? 2 : r.hw == "tertiary" ? 1 : 0
    }

    /// A short link from a trail end onto the line it nearly touches. Takes the trail's access.
    init(connectorFrom w: WayInfo, id: Int) {
        ref = WayRef(kind: .connector, id: id)
        name = nil
        kind = .connector
        surface = w.surface
        difficulty = nil
        difficultySource = nil
        bike = w.bike
        foot = w.foot
        onewayBike = 0
        onewayFoot = 0
        bridge = false
        roadClass = 0
    }

    func access(_ a: Activity) -> AccessInfo { a == .bike ? bike : foot }
}

struct GraphEdge {
    let a: Int32
    let b: Int32
    let way: Int32
    let coords: [CLLocationCoordinate2D]
    let cum: [Double]
    var length: Double { cum[cum.count - 1] }
    /// Elevation every ~20 m from a to b (empty when tiles are missing).
    var heights: [Float] = []
    var up: Float = 0
    var down: Float = 0
    /// Steepest sustained (60 m) grade when climbing a→b, and when climbing b→a.
    var maxClimbForward: Float = 0
    var maxClimbBackward: Float = 0
    /// Average change in grade between consecutive 20 m steps: a rough "bumpiness" for flow estimates.
    var roughness: Float = 0

    func point(at d: Double) -> CLLocationCoordinate2D {
        let d = max(0, min(length, d))
        var lo = 0, hi = cum.count - 1
        while hi - lo > 1 { let mid = (lo + hi) / 2; if cum[mid] <= d { lo = mid } else { hi = mid } }
        let span = cum[hi] - cum[lo]
        let f = span > 0 ? (d - cum[lo]) / span : 0
        return CLLocationCoordinate2D(latitude: coords[lo].latitude + (coords[hi].latitude - coords[lo].latitude) * f,
                                      longitude: coords[lo].longitude + (coords[hi].longitude - coords[lo].longitude) * f)
    }

    /// Points from `from` to `to` meters along the edge (either direction).
    func slice(_ from: Double, _ to: Double) -> [CLLocationCoordinate2D] {
        if from > to { return slice(to, from).reversed() }
        var out = [point(at: from)]
        for i in cum.indices where cum[i] > from + 0.01 && cum[i] < to - 0.01 { out.append(coords[i]) }
        out.append(point(at: to))
        return out
    }

    /// Height at `d` meters along the edge, if known.
    func height(at d: Double) -> Double? {
        guard heights.count >= 2 else { return nil }
        let x = max(0, min(1, d / max(length, 1e-9))) * Double(heights.count - 1)
        let i = min(Int(x), heights.count - 2)
        let f = x - Double(i)
        return Double(heights[i]) * (1 - f) + Double(heights[i + 1]) * f
    }
}

/// A spot on the network: `offset` meters along an edge.
struct Anchor {
    let edge: Int32
    let offset: Double
    let coordinate: CLLocationCoordinate2D
    /// How far the original point was from the network, in meters.
    let snapDistance: Double
}

/// Part of an edge traveled: from `from` to `to` meters along it (from > to = against drawing order).
struct PathPiece: Equatable {
    let edge: Int32
    let from: Double
    let to: Double
    var length: Double { abs(to - from) }
    var forward: Bool { to >= from }
}

struct AccessRules: Equatable {
    var activity: Activity
    var confirmedOnly = false
    var allowInformal = false
}

// MARK: - Graph

final class RoutingGraph {
    private(set) var ways: [WayInfo] = []
    private(set) var edges: [GraphEdge] = []
    private(set) var nodes: [CLLocationCoordinate2D] = []
    private var adjStart: [Int32] = []
    private var adjEdge: [Int32] = []
    private var grid: [Int64: [Int32]] = [:]
    private static let gridCell = 100.0
    let revision: Int
    private(set) var connectorCount = 0
    private(set) var attachedEdits = 0
    private(set) var hasElevation = false

    var nodeCount: Int { nodes.count }

    /// Local meters (equirectangular at Marin's latitude); fine for distances under a few km.
    @inline(__always) static func xy(_ c: CLLocationCoordinate2D) -> (x: Double, y: Double) {
        (c.longitude * 111_320 * 0.7880, c.latitude * 110_540)
    }

    @inline(__always) static func key(_ c: CLLocationCoordinate2D) -> Int64 {
        Int64((c.latitude * 1e5).rounded()) << 32 | Int64(UInt32(bitPattern: Int32((c.longitude * 1e5).rounded())))
    }

    @inline(__always) private static func cellKey(_ ix: Int, _ iy: Int) -> Int64 {
        Int64(iy) << 32 | Int64(UInt32(bitPattern: Int32(ix)))
    }

    private init(revision: Int) { self.revision = revision }

    // MARK: Building

    static func build(trails: [Trail], roads: [Road], revision: Int) -> RoutingGraph {
        let g = RoutingGraph(revision: revision)
        var ways: [WayInfo] = []
        var geoms: [[CLLocationCoordinate2D]] = []
        var userMade: [Bool] = []
        for t in trails {
            let c = t.coordinates
            guard c.count >= 2 else { continue }
            ways.append(WayInfo(trail: t)); geoms.append(c); userMade.append(t.edited == true || t.id < 0)
        }
        for r in roads {
            let c = r.coordinates
            guard c.count >= 2 else { continue }
            ways.append(WayInfo(road: r)); geoms.append(c); userMade.append(false)
        }

        var use: [Int64: Int32] = [:]
        use.reserveCapacity(400_000)
        for geom in geoms { for c in geom { use[key(c), default: 0] += 1 } }

        // Segment index for attaching edits and links (bridges and tunnels are left out).
        let cell = 40.0
        var segGrid: [Int64: [Int64]] = [:]
        for (w, geom) in geoms.enumerated() where !ways[w].bridge {
            for i in 1..<geom.count {
                let a = xy(geom[i - 1]), b = xy(geom[i])
                for ix in Int(floor(min(a.x, b.x) / cell))...Int(floor(max(a.x, b.x) / cell)) {
                    for iy in Int(floor(min(a.y, b.y) / cell))...Int(floor(max(a.y, b.y) / cell)) {
                        segGrid[cellKey(ix, iy), default: []].append(Int64(w) << 24 | Int64(i - 1))
                    }
                }
            }
        }
        func nearest(_ c: CLLocationCoordinate2D, excluding w0: Int, within maxD: Double)
            -> (way: Int, seg: Int, t: Double, point: CLLocationCoordinate2D, dist: Double)? {
            let p = xy(c)
            let cx = Int(floor(p.x / cell)), cy = Int(floor(p.y / cell))
            var best: (Int, Int, Double, Double)?
            for ix in (cx - 1)...(cx + 1) {
                for iy in (cy - 1)...(cy + 1) {
                    for packed in segGrid[cellKey(ix, iy)] ?? [] {
                        let w = Int(packed >> 24), s = Int(packed & 0xFFFFFF)
                        guard w != w0 else { continue }
                        let a = xy(geoms[w][s]), b = xy(geoms[w][s + 1])
                        let dx = b.x - a.x, dy = b.y - a.y
                        let len2 = dx * dx + dy * dy
                        let t = len2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0
                        let d = hypot(a.x + t * dx - p.x, a.y + t * dy - p.y)
                        if d <= maxD && d < (best?.3 ?? .infinity) { best = (w, s, t, d) }
                    }
                }
            }
            guard let (w, s, t, d) = best else { return nil }
            let a = geoms[w][s], b = geoms[w][s + 1]
            return (w, s, t, CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                                     longitude: a.longitude + (b.longitude - a.longitude) * t), d)
        }

        var inserts: [Int: [(seg: Int, t: Double, c: CLLocationCoordinate2D)]] = [:]
        var links: [(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, way: Int)] = []
        var attached = Set<Int64>()
        // Your edits: points within 3 m of another line join it there.
        for w in geoms.indices where userMade[w] && !ways[w].bridge {
            for (i, c) in geoms[w].enumerated() where use[key(c)] == 1 {
                guard let hit = nearest(c, excluding: w, within: 3) else { continue }
                let other = geoms[hit.way]
                if hit.t < 1e-6 || hit.t > 1 - 1e-6 {
                    geoms[w][i] = hit.t < 0.5 ? other[hit.seg] : other[hit.seg + 1]   // use the shared vertex itself
                } else {
                    inserts[hit.way, default: []].append((hit.seg, hit.t, c))
                }
                attached.insert(key(geoms[w][i]))
                g.attachedEdits += 1
            }
        }
        // Dangling trail ends within 8 m of another line get a short link.
        for w in geoms.indices where ways[w].ref.kind == .trail && !ways[w].bridge {
            for c in [geoms[w].first!, geoms[w].last!] where use[key(c)] == 1 && !attached.contains(key(c)) {
                guard let hit = nearest(c, excluding: w, within: 8) else { continue }
                if hit.dist < 0.5 {
                    inserts[hit.way, default: []].append((hit.seg, hit.t, c))
                } else {
                    inserts[hit.way, default: []].append((hit.seg, hit.t, hit.point))
                    links.append((c, hit.point, w))
                }
            }
        }
        for (w, list) in inserts {
            let sorted = list.sorted { ($0.seg, $0.t) < ($1.seg, $1.t) }
            var out: [CLLocationCoordinate2D] = []
            var k = 0
            for i in geoms[w].indices {
                out.append(geoms[w][i])
                while k < sorted.count && sorted[k].seg == i { out.append(sorted[k].c); k += 1 }
            }
            geoms[w] = out
        }
        for (n, l) in links.enumerated() {
            ways.append(WayInfo(connectorFrom: ways[l.way], id: -(n + 1)))
            geoms.append([l.from, l.to])
        }
        g.connectorCount = links.count

        // Nodes: shared vertices and line ends.
        use.removeAll(keepingCapacity: true)
        for geom in geoms { for c in geom { use[key(c), default: 0] += 1 } }
        var nodeIndex: [Int64: Int32] = [:]
        var nodes: [CLLocationCoordinate2D] = []
        func node(_ c: CLLocationCoordinate2D) -> Int32 {
            let k = key(c)
            if let n = nodeIndex[k] { return n }
            let n = Int32(nodes.count)
            nodeIndex[k] = n
            nodes.append(c)
            return n
        }
        var edges: [GraphEdge] = []
        for (w, raw) in geoms.enumerated() {
            var geom: [CLLocationCoordinate2D] = []
            for c in raw where geom.last.map({ key($0) != key(c) }) ?? true { geom.append(c) }
            guard geom.count >= 2 else { continue }
            var start = 0
            for i in 1..<geom.count where i == geom.count - 1 || use[key(geom[i])]! >= 2 {
                let part = Array(geom[start...i])
                let pts = part.map(MKMapPoint.init)
                var cum = [0.0]
                for j in 1..<pts.count { cum.append(cum[j - 1] + pts[j - 1].distance(to: pts[j])) }
                if cum.last! > 0 {
                    edges.append(GraphEdge(a: node(part.first!), b: node(part.last!), way: Int32(w), coords: part, cum: cum))
                }
                start = i
            }
        }

        // Adjacency (compressed rows).
        var degree = [Int32](repeating: 0, count: nodes.count + 1)
        for e in edges { degree[Int(e.a)] += 1; if e.b != e.a { degree[Int(e.b)] += 1 } }
        var startIdx = [Int32](repeating: 0, count: nodes.count + 1)
        for i in 0..<nodes.count { startIdx[i + 1] = startIdx[i] + degree[i] }
        var fill = startIdx
        var adj = [Int32](repeating: 0, count: Int(startIdx[nodes.count]))
        for (i, e) in edges.enumerated() {
            adj[Int(fill[Int(e.a)])] = Int32(i); fill[Int(e.a)] += 1
            if e.b != e.a { adj[Int(fill[Int(e.b)])] = Int32(i); fill[Int(e.b)] += 1 }
        }

        // Edge index for snapping waypoints.
        var edgeGrid: [Int64: [Int32]] = [:]
        for (i, e) in edges.enumerated() {
            for j in 1..<e.coords.count {
                let a = xy(e.coords[j - 1]), b = xy(e.coords[j])
                for ix in Int(floor(min(a.x, b.x) / gridCell))...Int(floor(max(a.x, b.x) / gridCell)) {
                    for iy in Int(floor(min(a.y, b.y) / gridCell))...Int(floor(max(a.y, b.y) / gridCell)) {
                        let k = cellKey(ix, iy)
                        if edgeGrid[k]?.last != Int32(i) { edgeGrid[k, default: []].append(Int32(i)) }
                    }
                }
            }
        }
        g.ways = ways
        g.edges = edges
        g.nodes = nodes
        g.adjStart = startIdx
        g.adjEdge = adj
        g.grid = edgeGrid
        return g
    }

    /// Samples every edge's elevation (~20 m) for climbing costs and hill searches. Slow-ish (tiles
    /// may download), so it runs once per graph on the routing queue.
    func fillElevation(_ source: ElevationSource, cached: [Int: [Float]] = [:]) {
        var any = false
        for i in edges.indices {
            let e = edges[i]
            let n = max(2, Int((e.length / 20).rounded()) + 1)
            var hs: [Float] = cached[i] ?? []
            if hs.count != n { hs = []; hs.reserveCapacity(n) }
            for k in 0..<n where hs.count < n {
                let c = e.point(at: e.length * Double(k) / Double(n - 1))
                guard let h = source.elevation(lat: c.latitude, lon: c.longitude) else { hs = []; break }
                hs.append(Float(h))
            }
            guard hs.count >= 2 else { continue }
            any = true
            let (up, down) = RouteAnalyzer.hysteresis(hs.map(Double.init), threshold: 2)
            let step = e.length / Double(n - 1)
            let window = max(1, Int((60 / max(step, 1)).rounded()))
            var climbF = 0.0, climbB = 0.0, rough = 0.0
            if hs.count - 1 <= window {
                let g = Double(hs.last! - hs.first!) / e.length
                climbF = max(0, g); climbB = max(0, -g)
            } else {
                for k in window..<hs.count {
                    let g = Double(hs[k] - hs[k - window]) / (step * Double(window))
                    climbF = max(climbF, g); climbB = max(climbB, -g)
                }
            }
            if hs.count >= 3 {
                for k in 2..<hs.count {
                    rough += abs(Double(hs[k] - 2 * hs[k - 1] + hs[k - 2])) / max(step, 1)
                }
                rough /= Double(hs.count - 2)
            }
            edges[i].heights = hs
            edges[i].up = Float(up)
            edges[i].down = Float(down)
            edges[i].maxClimbForward = Float(climbF)
            edges[i].maxClimbBackward = Float(climbB)
            edges[i].roughness = Float(rough)
        }
        hasElevation = any
    }

    // MARK: Queries

    func way(of e: Int32) -> WayInfo { ways[Int(edges[Int(e)].way)] }

    func edges(at n: Int32) -> ArraySlice<Int32> { adjEdge[Int(adjStart[Int(n)])..<Int(adjStart[Int(n) + 1])] }

    func degree(_ n: Int32) -> Int { Int(adjStart[Int(n) + 1] - adjStart[Int(n)]) }

    /// May this edge be traveled in this direction under these rules?
    func allows(_ e: Int32, forward: Bool, _ r: AccessRules) -> Bool {
        let w = way(of: e)
        switch w.access(r.activity).level {
        case .closed, .prohibited: return false
        case .uncertain: if !(r.activity == .run && r.allowInformal) { return false }
        case .assumed: if r.activity == .bike && r.confirmedOnly { return false }
        case .confirmed: break
        }
        if r.activity == .bike && w.kind == .walkway { return false }
        let ow = r.activity == .bike ? w.onewayBike : w.onewayFoot
        return ow == 0 || (ow == 1) == forward
    }

    /// The nearest point on a line you may use, within `maxDistance` meters.
    func snap(_ c: CLLocationCoordinate2D, rules: AccessRules, maxDistance: Double = 400,
              accept: ((Int32) -> Bool)? = nil) -> Anchor? {
        let p = Self.xy(c)
        let cx = Int(floor(p.x / Self.gridCell)), cy = Int(floor(p.y / Self.gridCell))
        let reach = Int(ceil(maxDistance / Self.gridCell))
        var best: (edge: Int32, seg: Int, t: Double, d: Double)?
        var seen = Set<Int32>()
        for ring in 0...reach {
            for ix in (cx - ring)...(cx + ring) {
                for iy in (cy - ring)...(cy + ring) where max(abs(ix - cx), abs(iy - cy)) == ring {
                    for e in grid[Self.cellKey(ix, iy)] ?? [] where seen.insert(e).inserted {
                        guard allows(e, forward: true, rules) || allows(e, forward: false, rules),
                              accept?(e) ?? true else { continue }
                        let coords = edges[Int(e)].coords
                        for s in 1..<coords.count {
                            let a = Self.xy(coords[s - 1]), b = Self.xy(coords[s])
                            let dx = b.x - a.x, dy = b.y - a.y
                            let len2 = dx * dx + dy * dy
                            let t = len2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0
                            let d = hypot(a.x + t * dx - p.x, a.y + t * dy - p.y)
                            if d < (best?.d ?? .infinity) { best = (e, s - 1, t, d) }
                        }
                    }
                }
            }
            // Anything in a further ring is at least `ring` cells away.
            if let b = best, b.d <= Double(ring) * Self.gridCell { break }
        }
        guard let b = best, b.d <= maxDistance else { return nil }
        let e = edges[Int(b.edge)]
        let segLen = e.cum[b.seg + 1] - e.cum[b.seg]
        let offset = e.cum[b.seg] + segLen * b.t
        return Anchor(edge: b.edge, offset: offset, coordinate: e.point(at: offset), snapDistance: b.d)
    }

    /// An anchor exactly at a node (any edge touching it).
    func anchor(atNode n: Int32) -> Anchor? {
        guard let e = edges(at: n).first else { return nil }
        let edge = edges[Int(e)]
        return Anchor(edge: e, offset: edge.a == n ? 0 : edge.length, coordinate: nodes[Int(n)], snapDistance: 0)
    }

    /// An anchor `d` meters along a path (for splitting routes and workouts).
    func anchor(on pieces: [PathPiece], at d: Double) -> Anchor? {
        var left = d
        for p in pieces {
            if left <= p.length {
                let off = p.forward ? p.from + left : p.from - left
                return Anchor(edge: p.edge, offset: off, coordinate: edges[Int(p.edge)].point(at: off), snapDistance: 0)
            }
            left -= p.length
        }
        guard let last = pieces.last else { return nil }
        return Anchor(edge: last.edge, offset: last.to, coordinate: edges[Int(last.edge)].point(at: last.to), snapDistance: 0)
    }

    // MARK: Search

    /// Cheapest path between two anchors (A*). Nil if they aren't connected under the model's rules.
    func route(from s: Anchor, to t: Anchor, model: CostModel) -> [PathPiece]? {
        let n = nodes.count, goal = n
        var g = [Double](repeating: .infinity, count: n + 1)
        var prev = [Int32](repeating: -1, count: n + 1)
        var goalVia: Int32 = -1
        var heap = MinHeap()
        let target = Self.xy(t.coordinate)
        let floor = model.floor
        func h(_ u: Int) -> Double {
            if u == goal { return 0 }
            let p = Self.xy(nodes[u])
            return hypot(p.x - target.x, p.y - target.y) * floor
        }
        let se = edges[Int(s.edge)], te = edges[Int(t.edge)]
        func seed(_ v: Int32, _ c: Double) {
            if c < g[Int(v)] { g[Int(v)] = c; prev[Int(v)] = -2; heap.push(c + h(Int(v)), Int32(v)) }
        }
        if let c = model.cost(self, s.edge, forward: false) { seed(se.a, c * s.offset / se.length) }
        if let c = model.cost(self, s.edge, forward: true) { seed(se.b, c * (se.length - s.offset) / se.length) }
        if s.edge == t.edge, let c = model.cost(self, s.edge, forward: t.offset >= s.offset) {
            g[goal] = c * abs(t.offset - s.offset) / se.length
            goalVia = -2
            heap.push(g[goal], Int32(goal))
        }
        while let (f, u32) = heap.pop() {
            let u = Int(u32)
            if u == goal { break }
            if f > g[u] + h(u) + 1e-6 { continue }
            if u32 == te.a, let c = model.cost(self, t.edge, forward: true) {
                let cand = g[u] + c * t.offset / te.length
                if cand < g[goal] { g[goal] = cand; goalVia = u32; heap.push(cand, Int32(goal)) }
            }
            if u32 == te.b, let c = model.cost(self, t.edge, forward: false) {
                let cand = g[u] + c * (te.length - t.offset) / te.length
                if cand < g[goal] { g[goal] = cand; goalVia = u32; heap.push(cand, Int32(goal)) }
            }
            for e in edges(at: u32) {
                let ed = edges[Int(e)]
                guard ed.a != ed.b else { continue }
                let forward = ed.a == u32
                let v = forward ? ed.b : ed.a
                guard let c = model.cost(self, e, forward: forward) else { continue }
                let ng = g[u] + c
                if ng < g[Int(v)] { g[Int(v)] = ng; prev[Int(v)] = e; heap.push(ng + h(Int(v)), v) }
            }
        }
        guard g[goal] < .infinity else { return nil }
        if goalVia == -2 { return [PathPiece(edge: s.edge, from: s.offset, to: t.offset)] }
        var pieces = [PathPiece(edge: t.edge, from: goalVia == te.a ? 0 : te.length, to: t.offset)]
        var u = goalVia
        while prev[Int(u)] != -2 {
            let e = prev[Int(u)], ed = edges[Int(e)]
            let other = ed.a == u ? ed.b : ed.a
            pieces.append(PathPiece(edge: e, from: other == ed.a ? 0 : ed.length, to: u == ed.a ? 0 : ed.length))
            u = other
        }
        pieces.append(PathPiece(edge: s.edge, from: s.offset, to: u == se.a ? 0 : se.length))
        return pieces.reversed().filter { $0.length > 0.01 }
    }

    /// Shortest-cost tree from an anchor, out to `maxLength` meters of travel. With `toward`, it
    /// holds paths *to* the anchor instead (directions reversed), for routing back to a point.
    struct Tree {
        var cost: [Double]
        var length: [Double]
        var prev: [Int32]      // edge used to reach the node; -2 = straight from the anchor; -1 = unreached
        let anchor: Anchor
        let toward: Bool
    }

    func tree(from s: Anchor, model: CostModel, maxLength: Double, toward: Bool = false) -> Tree {
        let n = nodes.count
        var cost = [Double](repeating: .infinity, count: n)
        var length = [Double](repeating: .infinity, count: n)
        var prev = [Int32](repeating: -1, count: n)
        var heap = MinHeap()
        let se = edges[Int(s.edge)]
        // Leaving the anchor toward a = traveling backward (reversed for a "toward" tree).
        if let c = model.cost(self, s.edge, forward: toward) {
            cost[Int(se.a)] = c * s.offset / se.length; length[Int(se.a)] = s.offset; prev[Int(se.a)] = -2
            heap.push(cost[Int(se.a)], se.a)
        }
        if let c = model.cost(self, s.edge, forward: !toward), c * (se.length - s.offset) / se.length < cost[Int(se.b)] {
            cost[Int(se.b)] = c * (se.length - s.offset) / se.length; length[Int(se.b)] = se.length - s.offset; prev[Int(se.b)] = -2
            heap.push(cost[Int(se.b)], se.b)
        }
        while let (c0, u) = heap.pop() {
            if c0 > cost[Int(u)] + 1e-9 { continue }
            for e in edges(at: u) {
                let ed = edges[Int(e)]
                guard ed.a != ed.b else { continue }
                let forward = ed.a == u
                let v = forward ? ed.b : ed.a
                guard let c = model.cost(self, e, forward: toward ? !forward : forward) else { continue }
                let nl = length[Int(u)] + ed.length
                guard nl <= maxLength else { continue }
                let nc = cost[Int(u)] + c
                if nc < cost[Int(v)] { cost[Int(v)] = nc; length[Int(v)] = nl; prev[Int(v)] = e; heap.push(nc, v) }
            }
        }
        return Tree(cost: cost, length: length, prev: prev, anchor: s, toward: toward)
    }

    /// The path in a tree between its anchor and `node`, in travel order.
    func path(in tree: Tree, node: Int32) -> [PathPiece]? {
        guard tree.prev[Int(node)] != -1 else { return nil }
        var pieces: [PathPiece] = []   // anchor → node
        var u = node
        while tree.prev[Int(u)] != -2 {
            let e = tree.prev[Int(u)], ed = edges[Int(e)]
            let other = ed.a == u ? ed.b : ed.a
            pieces.append(PathPiece(edge: e, from: other == ed.a ? 0 : ed.length, to: u == ed.a ? 0 : ed.length))
            u = other
        }
        let se = edges[Int(tree.anchor.edge)]
        pieces.append(PathPiece(edge: tree.anchor.edge, from: tree.anchor.offset, to: u == se.a ? 0 : se.length))
        pieces.reverse()
        if tree.toward { pieces = Self.reverse(pieces) }
        return pieces.filter { $0.length > 0.01 }
    }

    static func reverse(_ pieces: [PathPiece]) -> [PathPiece] {
        pieces.reversed().map { PathPiece(edge: $0.edge, from: $0.to, to: $0.from) }
    }

    // MARK: Assembling routes

    /// Turns legs of path pieces into a track with per-trail segments. Waypoint distances mark leg ends.
    func assemble(_ legs: [[PathPiece]], activity: Activity) -> PlannedRoute {
        var coords: [CLLocationCoordinate2D] = []
        var segments: [RouteSegment] = []
        var waypointDistances: [Double] = [0]
        var total = 0.0
        for leg in legs {
            for p in leg {
                let e = edges[Int(p.edge)]
                let w = ways[Int(e.way)]
                var part = e.slice(p.from, p.to)
                if let last = coords.last, let first = part.first, Self.key(last) == Self.key(first) { part.removeFirst() }
                let startIndex = max(0, coords.count - 1)
                coords += part
                total += p.length
                if var s = segments.last, s.way == w.ref {
                    s.end = coords.count - 1
                    s.length += p.length
                    segments[segments.count - 1] = s
                } else {
                    segments.append(RouteSegment(start: startIndex, end: coords.count - 1, length: p.length, way: w.ref,
                                                 name: w.name, kind: w.kind, surface: w.surface, difficulty: w.difficulty,
                                                 difficultySource: w.difficultySource, access: w.access(activity)))
                }
            }
            waypointDistances.append(total)
        }
        if coords.count == 1 { coords.append(coords[0]) }
        return PlannedRoute(coordinates: coords, segments: segments, waypointDistances: waypointDistances)
    }

    /// Quick route measurements from the graph (for comparing candidates), without resampling elevation.
    func metrics(_ pieces: [PathPiece], model: CostModel) -> PathMetrics {
        var m = PathMetrics()
        var used: [Int32: Double] = [:]
        for p in pieces {
            let e = edges[Int(p.edge)], w = ways[Int(e.way)]
            let len = p.length
            m.length += len
            m.byKind[w.kind, default: 0] += len
            m.bySurface[w.surface, default: 0] += len
            let frac = len / e.length
            m.gain += Double(p.forward ? e.up : e.down) * frac
            m.loss += Double(p.forward ? e.down : e.up) * frac
            if let d = w.difficulty, let max = model.maxDifficulty, d.rank > max.rank { m.tooHard += len }
            if let mg = model.maxGrade, Double(p.forward ? e.maxClimbForward : e.maxClimbBackward) > mg { m.tooSteep += len }
            if w.access(model.rules.activity).level != .confirmed { m.unconfirmed += len }
            if w.kind == .singletrack && w.difficultySource == "rated" { m.ratedSingletrack += len }
            m.roughLength += Double(e.roughness) * len
            let before = used[p.edge, default: 0]
            if before > 0 { m.repeated += min(len, before) }
            used[p.edge] = before + len
        }
        m.edges = Set(used.keys)
        return m
    }
}

struct PathMetrics {
    var length = 0.0, gain = 0.0, loss = 0.0
    var byKind: [EdgeKind: Double] = [:]
    var bySurface: [SurfaceClass: Double] = [:]
    var tooHard = 0.0, tooSteep = 0.0, unconfirmed = 0.0, repeated = 0.0
    var ratedSingletrack = 0.0
    var roughLength = 0.0
    var edges = Set<Int32>()

    func pct(_ v: Double) -> Double { length > 0 ? v / length * 100 : 0 }
    var pavedPct: Double { pct(bySurface[.paved] ?? 0) }
    var singletrackPct: Double { pct(byKind[.singletrack] ?? 0) }
    var fireRoadPct: Double { pct(byKind[.fireRoad] ?? 0) }
}

extension Difficulty {
    var rank: Int { self == .easy ? 0 : self == .intermediate ? 1 : 2 }
}

// MARK: - Costs

/// How much each meter of each kind of line "costs" for an activity and set of preferences.
/// Costs are always positive (Dijkstra/A* need that); preferences make lines cheaper or dearer.
struct CostModel {
    var rules: AccessRules
    var kind: [EdgeKind: Double] = [:]
    /// Extra multiplier on secondary/primary roads (tertiary gets half of it).
    var majorRoad = 1.6
    /// Extra cost, in meters, per meter climbed.
    var climbPerMeter = 3.0
    var uphill: [EdgeKind: Double] = [:]
    var downhill: [EdgeKind: Double] = [:]
    var surface = SurfacePreference.any
    var maxDifficulty: Difficulty?
    var preferredDifficulty: Difficulty?
    var maxGrade: Double?
    var avoidPavement = 1.0
    /// 0…1: how strongly smooth (low-bumpiness) singletrack is preferred. An estimate from elevation only.
    var flow = 0.0
    /// 0…1: preference for singletrack rated hard by OSM mtb:scale (never inferred from steepness).
    var technical = 0.0
    var assumedAccess = 1.05
    /// Extra multipliers for edges already used (loop building).
    var penalty: [Int32: Double] = [:]

    /// The smallest possible cost per meter, for an A* heuristic that never overestimates.
    var floor: Double {
        let kmin = min(1, kind.values.min() ?? 1)
        let dirMin = min(1, uphill.values.min() ?? 1, downhill.values.min() ?? 1)
        return kmin * dirMin * 0.85 * (1 - 0.3 * flow) * (1 - 0.35 * technical) * 0.95
    }

    func cost(_ g: RoutingGraph, _ e: Int32, forward: Bool) -> Double? {
        guard g.allows(e, forward: forward, rules) else { return nil }
        let ed = g.edges[Int(e)]
        let w = g.ways[Int(ed.way)]
        var m = kind[w.kind] ?? 1
        if w.kind == .road { m *= w.roadClass == 2 ? majorRoad : w.roadClass == 1 ? (1 + majorRoad) / 2 : 1 }
        if w.surface == .paved { m *= avoidPavement }
        switch surface {
        case .any: break
        case .dirt: m *= w.surface == .dirt ? 0.85 : 1.3
        case .gravel: m *= w.surface == .gravel ? 0.85 : 1.3
        case .paved: m *= w.surface == .paved ? 0.85 : 1.4
        }
        if let d = w.difficulty {
            if let max = maxDifficulty, d.rank > max.rank { m *= 20 }
            if let p = preferredDifficulty, d != p { m *= 1.35 }
            if technical > 0 { m *= (w.difficultySource == "rated" && d == .hard) ? 1 - 0.35 * technical : 1 }
            if flow > 0 && ed.heights.count >= 3 {
                // Smooth = small grade changes between 20 m steps. Bumpy terrain costs more.
                let bump = min(Double(ed.roughness) / 0.03, 2)
                m *= 1 - 0.3 * flow + 0.4 * flow * bump
            }
        }
        let climb = Double(forward ? ed.up : ed.down), descent = Double(forward ? ed.down : ed.up)
        let avg = (climb - descent) / ed.length
        if avg > 0.03 { m *= uphill[w.kind] ?? 1 } else if avg < -0.03 { m *= downhill[w.kind] ?? 1 }
        if let mg = maxGrade, Double(forward ? ed.maxClimbForward : ed.maxClimbBackward) > mg { m *= 6 }
        if w.access(rules.activity).level == .assumed { m *= assumedAccess }
        if let p = penalty[e] { m *= p }
        return ed.length * m + climb * climbPerMeter
    }

    /// The cost model for an activity, style and set of preferences.
    static func make(_ activity: Activity, _ p: RoutePreferences) -> CostModel {
        var m = CostModel(rules: AccessRules(activity: activity, confirmedOnly: p.confirmedAccessOnly,
                                             allowInformal: p.allowInformal))
        m.surface = p.surface
        m.maxDifficulty = p.maxDifficulty
        m.preferredDifficulty = p.preferredDifficulty
        m.maxGrade = p.maxGradientPct.map { $0 / 100 }
        if let maxPave = p.maxPavementPct { m.avoidPavement = maxPave <= 10 ? 2.5 : maxPave <= 30 ? 1.6 : 1.1 }
        if p.minSingletrackPct ?? 0 >= 40 { m.kind[.singletrack] = 0.75 }
        if p.minFireRoadPct ?? 0 >= 40 { m.kind[.fireRoad] = 0.75 }
        if activity == .bike {
            m.kind = [.singletrack: 0.9, .fireRoad: 1.0, .pavedBike: 1.2, .city: 1.3, .road: 1.7, .connector: 1.0]
                .merging(m.kind) { _, new in new }
            switch p.bikeStyle {
            case .crossCountry: m.climbPerMeter = 2
            case .flow:
                m.flow = 1; m.kind[.singletrack] = 0.75; m.kind[.fireRoad] = 1.25; m.kind[.road] = 2.2
                m.preferredDifficulty = m.preferredDifficulty ?? .intermediate
            case .enduro:
                m.climbPerMeter = 1.5
                m.uphill = [.fireRoad: 0.8, .road: 0.9, .singletrack: 1.6]
                m.downhill = [.singletrack: 0.6, .fireRoad: 1.3, .road: 1.6]
            case .longDistance: m.climbPerMeter = 2; m.kind[.fireRoad] = 0.9; m.kind[.pavedBike] = 1.0; m.kind[.road] = 1.4
            case .technical: m.technical = 1; m.kind[.singletrack] = 0.75; m.kind[.fireRoad] = 1.5; m.kind[.road] = 2.5
            case .climbing: m.climbPerMeter = 0; m.uphill = [.singletrack: 0.7, .fireRoad: 0.7, .road: 0.8]
            case .descending:
                m.climbPerMeter = 1.5
                m.uphill = [.singletrack: 1.4, .fireRoad: 0.9, .road: 0.9]
                m.downhill = [.singletrack: 0.6, .fireRoad: 1.2]
            case .fireRoad: m.kind[.fireRoad] = 0.7; m.kind[.singletrack] = 1.6
            case .gravel: m.kind[.fireRoad] = 0.75; m.kind[.pavedBike] = 1.1; m.kind[.road] = 1.4; m.kind[.singletrack] = 1.8
            case .mixed: m.kind = [.singletrack: 1, .fireRoad: 1, .pavedBike: 1, .city: 1.1, .road: 1.3, .connector: 1]
            case .easy:
                m.climbPerMeter = 8
                m.maxDifficulty = m.maxDifficulty ?? .intermediate
                m.preferredDifficulty = m.preferredDifficulty ?? .easy
                m.kind[.pavedBike] = 1.0
            }
        } else {
            m.kind = [.singletrack: 0.9, .fireRoad: 0.95, .city: 1.0, .pavedBike: 1.2, .walkway: 1.2, .road: 1.6, .connector: 1.0]
                .merging(m.kind) { _, new in new }
            m.majorRoad = 2.0
            switch p.runStyle {
            case .trail: m.climbPerMeter = 2.5; m.kind[.singletrack] = 0.85; m.kind[.road] = 1.9
            case .road:
                m.kind = [.road: 0.95, .pavedBike: 0.9, .walkway: 0.95, .city: 1.0, .fireRoad: 1.6, .singletrack: 2.0, .connector: 1]
                m.climbPerMeter = 3
            case .mixed: m.kind = [.singletrack: 1, .fireRoad: 1, .city: 1, .pavedBike: 1, .walkway: 1, .road: 1.2, .connector: 1]
            case .easy: m.climbPerMeter = 6
            case .recovery: m.climbPerMeter = 12; m.maxGrade = m.maxGrade ?? 0.06
            case .long: m.climbPerMeter = 2
            case .tempo:
                m.kind[.fireRoad] = 0.85; m.kind[.pavedBike] = 0.85; m.kind[.road] = 1.1; m.kind[.singletrack] = 1.4
                m.climbPerMeter = 6; m.maxGrade = m.maxGrade ?? 0.05
            case .intervals, .flat: m.climbPerMeter = 12
            case .hills, .climbing: m.climbPerMeter = 0; m.uphill = [.singletrack: 0.7, .fireRoad: 0.7, .road: 0.8]
            case .crossCountry: m.climbPerMeter = 3; m.kind[.singletrack] = 0.85; m.kind[.fireRoad] = 0.9
            }
        }
        if p.maxGain != nil && (p.maxGain ?? 0) < 150 { m.climbPerMeter = max(m.climbPerMeter, 10) }
        return m
    }
}

// MARK: - Heap

struct MinHeap {
    private var items: [(Double, Int32)] = []
    mutating func push(_ k: Double, _ v: Int32) {
        items.append((k, v))
        var i = items.count - 1
        while i > 0 {
            let p = (i - 1) / 2
            if items[p].0 <= items[i].0 { break }
            items.swapAt(p, i); i = p
        }
    }
    mutating func pop() -> (Double, Int32)? {
        guard !items.isEmpty else { return nil }
        let top = items[0]
        let last = items.removeLast()
        if !items.isEmpty {
            items[0] = last
            var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1
                var m = i
                if l < items.count && items[l].0 < items[m].0 { m = l }
                if r < items.count && items[r].0 < items[m].0 { m = r }
                if m == i { break }
                items.swapAt(m, i); i = m
            }
        }
        return top
    }
}
