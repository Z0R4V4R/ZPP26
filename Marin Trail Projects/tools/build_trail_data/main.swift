// Builds Resources/trails.json for Marin Trail Project.
//
// 1. Pulls every path / footway / bridleway / track / cycleway in Marin County from
//    OpenStreetMap (Overpass API).
// 2. Classifies each way: singletrack, fire road, paved bike path, or paved walkway,
//    and whether bikes are legal on it.
// 3. Assigns singletrack difficulty from mtb:scale tags when present, otherwise estimates
//    it from trail grade using AWS Terrarium elevation tiles.
// 4. Computes climbing and descent for every trail from the same tiles.
// 5. Keeps the raw access/one-way tags the route planner needs, and writes Resources/roads.json
//    (streets, for routing between addresses and trailheads).
//
// Run with: ./tools/update_data.sh

import CoreGraphics
import Foundation
import ImageIO

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let cacheDir = root.appendingPathComponent("data/cache")
let outputURL = root.appendingPathComponent("Resources/trails.json")
try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

// MARK: - Networking

func fetch(_ request: URLRequest) throws -> Data {
    var result: Result<Data, Error>!
    let sem = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error { result = .failure(error) }
        else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            result = .failure(NSError(domain: "http", code: http.statusCode,
                                      userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) for \(request.url!)"]))
        } else { result = .success(data ?? Data()) }
        sem.signal()
    }.resume()
    sem.wait()
    return try result.get()
}

// MARK: - Overpass

struct OSMWay: Decodable {
    let id: Int
    let tags: [String: String]?
    let geometry: [LatLon]?
}
struct OverpassResponse: Decodable { let elements: [OSMWay] }

let overpassQuery = """
[out:json][timeout:300];
area["name"="Marin County"]["boundary"="administrative"]["admin_level"="6"]->.marin;
way(area.marin)["highway"~"^(path|footway|bridleway|track|cycleway)$"];
out tags geom;
"""

/// Streets and residential land, used to spot city trails (short shortcuts through neighborhoods).
let townQuery = """
[out:json][timeout:300];
area["name"="Marin County"]["boundary"="administrative"]["admin_level"="6"]->.marin;
(
  way(area.marin)["highway"~"^(residential|living_street|unclassified|tertiary|secondary|primary)$"];
  way(area.marin)["landuse"="residential"];
);
out tags geom;
"""

/// Runs an Overpass query, caching the response. Re-downloads when missing or with --refresh.
func overpass(_ query: String, cache name: String, what: String) throws -> Data {
    let cache = cacheDir.appendingPathComponent(name)
    if !CommandLine.arguments.contains("--refresh"), let data = try? Data(contentsOf: cache) {
        print("Using cached \(what) (pass --refresh to re-download)")
        return data
    }
    let mirrors = ["https://overpass-api.de/api/interpreter",
                   "https://overpass.kumi.systems/api/interpreter",
                   "https://overpass.private.coffee/api/interpreter"]
    for attempt in 0..<6 {
        let server = mirrors[attempt % mirrors.count]
        print("Downloading \(what) from OpenStreetMap (\(server))…")
        var req = URLRequest(url: URL(string: server)!)
        req.httpMethod = "POST"
        req.timeoutInterval = 360
        req.setValue("marin-trail-builder/1.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = "data=\(query.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)".data(using: .utf8)
        do {
            let data = try fetch(req)
            try data.write(to: cache)
            return data
        } catch {
            print("  \(error.localizedDescription); retrying…")
            sleep(5)
        }
    }
    fatalError("Could not reach any Overpass server")
}

let osmData = try overpass(overpassQuery, cache: "overpass.json", what: "trails")
let ways = try JSONDecoder().decode(OverpassResponse.self, from: osmData).elements
print("\(ways.count) ways from OpenStreetMap")
let townWays = try JSONDecoder().decode(OverpassResponse.self,
                                        from: try overpass(townQuery, cache: "overpass-town.json", what: "streets")).elements

// MARK: - Classification

enum Category: String { case singletrack, fireRoad, pavedBike, walkway, city }

let pavedSurfaces: Set<String> = ["asphalt", "concrete", "paved", "paving_stones", "concrete:plates",
                                  "concrete:lanes", "sett", "bricks", "metal", "wood", "chipseal"]
let bikeYes: Set<String> = ["yes", "designated", "permissive"]
let excludedFootways: Set<String> = ["sidewalk", "crossing", "traffic_island", "access_aisle"]

func classify(_ t: [String: String]) -> (Category, Bool)? {
    let highway = t["highway"] ?? ""
    if let fw = t["footway"], excludedFootways.contains(fw) { return nil }
    if t["indoor"] == "yes" || t["area"] == "yes" { return nil }
    // Private ranch roads, closed trails, etc. are not part of the public trail network.
    if let access = t["access"], ["private", "no"].contains(access),
       !bikeYes.contains(t["bicycle"] ?? ""), !bikeYes.contains(t["foot"] ?? "") { return nil }

    let surface = t["surface"] ?? ""
    let paved = pavedSurfaces.contains(surface)
    let bicycle = t["bicycle"] ?? ""
    let informal = t["informal"] == "yes"

    switch highway {
    case "track":
        return (.fireRoad, !["no", "dismount", "private"].contains(bicycle) && !informal)
    case "cycleway":
        // Unpaved cycleways in Marin are wide gravel multi-use paths, i.e. fire-road-like.
        if !surface.isEmpty && !paved { return (.fireRoad, bicycle != "no") }
        return (.pavedBike, bicycle != "no")
    default: // path, footway, bridleway
        let legal = bikeYes.contains(bicycle) && !informal
        if paved { return legal ? (.pavedBike, true) : (.walkway, false) }
        return (.singletrack, legal)
    }
}

// MARK: - Grade (elevation, distance and resampling live in Sources/Elevation.swift)

struct GradeStats { let avg: Double; let steep: Double }

/// avg = mean absolute grade; steep = 85th percentile grade over ~60 m windows.
func gradeStats(_ pts: [LatLon], elev: ElevationSource) -> GradeStats? {
    let step = 20.0
    let samples = resample(pts, every: step)
    let heights = samples.compactMap { elev.elevation(lat: $0.lat, lon: $0.lon) }
    guard heights.count == samples.count, heights.count >= 2 else { return nil }
    var length = 0.0, change = 0.0
    for i in 1..<samples.count {
        length += distance(samples[i - 1], samples[i])
        change += abs(heights[i] - heights[i - 1])
    }
    guard length > 5 else { return nil }
    let window = 3 // 3 × 20 m = 60 m
    var grades: [Double] = []
    if samples.count > window {
        for i in window..<samples.count {
            var d = 0.0
            for j in (i - window + 1)...i { d += distance(samples[j - 1], samples[j]) }
            grades.append(abs(heights[i] - heights[i - window]) / d)
        }
    } else {
        grades.append(abs(heights.last! - heights.first!) / length)
    }
    grades.sort()
    let steep = grades[min(grades.count - 1, Int(Double(grades.count) * 0.85))]
    return GradeStats(avg: change / length, steep: steep)
}

enum Difficulty: String {
    case easy, intermediate, hard
    var rank: Int { [.easy: 0, .intermediate: 1, .hard: 2][self]! }
}

func ratedDifficulty(_ t: [String: String]) -> Difficulty? {
    if let s = t["mtb:scale:imba"].flatMap({ Int($0.prefix(1)) }) {
        return s <= 1 ? .easy : s == 2 ? .intermediate : .hard
    }
    if let s = t["mtb:scale"].flatMap({ Int($0.prefix(1)) }) {
        return s <= 1 ? .easy : s == 2 ? .intermediate : .hard
    }
    return nil
}

func estimatedDifficulty(_ g: GradeStats) -> Difficulty {
    if g.steep < 0.08 && g.avg < 0.06 { return .easy }
    if g.steep < 0.16 { return .intermediate }
    return .hard
}

// MARK: - City trails
//
// Short paths that cut through neighborhoods between two streets: town shortcuts like Mill Valley's
// Steps, Lanes & Paths, not trail-network riding. OSM's residential land coverage in Marin is patchy,
// so a path also counts if it never strays far from streets and starts on a neighborhood street.

let cityLength = 30.0...600.0      // meters; shorter stubs are usually trailhead connectors
let cityStreetReach = 20.0          // how close each end must be to a street, meters
let cityResidentialShare = 0.5      // fraction of the path inside residential land
let cityMaxStreetGap = 60.0         // or: farthest any point gets from a street, meters
let cityMaxNamedTotal = 1500.0      // a name spread over more than this is a real trail

/// Equirectangular meters at Marin's latitude; plenty for distances under a few km.
func meters(_ p: LatLon) -> (x: Double, y: Double) {
    (p.lon * 111_320 * cos(38.0 * .pi / 180), p.lat * 110_540)
}

final class TownIndex {
    private let cell = 100.0  // meters
    private var streets: [Int64: [(LatLon, LatLon)]] = [:]
    private var localStreets: [Int64: [(LatLon, LatLon)]] = [:]
    private var areas: [(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double, ring: [LatLon])] = []
    private var areaCells: [Int64: [Int]] = [:]
    private static let local: Set<String> = ["residential", "living_street", "unclassified"]

    private func key(_ x: Double, _ y: Double, _ size: Double) -> Int64 {
        Int64((y / size).rounded(.down)) << 32 | Int64(UInt32(bitPattern: Int32((x / size).rounded(.down))))
    }

    init(_ ways: [OSMWay]) {
        for way in ways {
            guard let tags = way.tags, let g = way.geometry, g.count >= 2 else { continue }
            if let highway = tags["highway"] {
                for (a, b) in zip(g, g.dropFirst()) {
                    let ma = meters(a), mb = meters(b)
                    for x in stride(from: min(ma.x, mb.x) - cell, through: max(ma.x, mb.x) + cell, by: cell) {
                        for y in stride(from: min(ma.y, mb.y) - cell, through: max(ma.y, mb.y) + cell, by: cell) {
                            streets[key(x, y, cell), default: []].append((a, b))
                            if Self.local.contains(highway) { localStreets[key(x, y, cell), default: []].append((a, b)) }
                        }
                    }
                }
            } else if tags["landuse"] == "residential", g.count >= 4 {
                let lats = g.map(\.lat), lons = g.map(\.lon)
                let i = areas.count
                areas.append((lats.min()!, lats.max()!, lons.min()!, lons.max()!, g))
                for la in stride(from: lats.min()!, through: lats.max()! + 0.01, by: 0.01) {
                    for lo in stride(from: lons.min()!, through: lons.max()! + 0.01, by: 0.01) {
                        areaCells[key(lo, la, 0.01), default: []].append(i)
                    }
                }
            }
        }
    }

    /// Meters to the nearest street (exact within ~100 m, infinity beyond).
    func streetDistance(_ p: LatLon, local: Bool = false) -> Double {
        let q = meters(p)
        var best = Double.infinity
        for (a, b) in (local ? localStreets : streets)[key(q.x, q.y, cell)] ?? [] {
            let pa = meters(a), pb = meters(b)
            let dx = pb.x - pa.x, dy = pb.y - pa.y
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? max(0, min(1, ((q.x - pa.x) * dx + (q.y - pa.y) * dy) / len2)) : 0
            best = min(best, hypot(pa.x + t * dx - q.x, pa.y + t * dy - q.y))
        }
        return best
    }

    private func isResidential(_ p: LatLon) -> Bool {
        for i in areaCells[key(p.lon, p.lat, 0.01)] ?? [] {
            let a = areas[i]
            guard p.lat >= a.minLat, p.lat <= a.maxLat, p.lon >= a.minLon, p.lon <= a.maxLon else { continue }
            var inside = false
            var j = a.ring.count - 1
            for k in 0..<a.ring.count {
                let pk = a.ring[k], pj = a.ring[j]
                if (pk.lat > p.lat) != (pj.lat > p.lat),
                   p.lon < (pj.lon - pk.lon) * (p.lat - pk.lat) / (pj.lat - pk.lat) + pk.lon { inside.toggle() }
                j = k
            }
            if inside { return true }
        }
        return false
    }

    /// `namedTotal` is the combined length of every segment sharing this one's name.
    func isCityTrail(_ geom: [LatLon], length: Double, name: String?, namedTotal: Double) -> Bool {
        // Mill Valley's official Steps, Lanes & Paths are tagged "SLP <number>".
        if let name, name.contains("SLP"), length <= 1000 { return true }
        guard cityLength.contains(length), namedTotal <= cityMaxNamedTotal,
              streetDistance(geom.first!) <= cityStreetReach,
              streetDistance(geom.last!) <= cityStreetReach else { return false }
        let samples = resample(geom, every: 15)
        if Double(samples.filter(isResidential).count) >= Double(samples.count) * cityResidentialShare { return true }
        let soundsLikeTrail = name.map { $0.contains("Trail") || $0.contains("Road") } ?? false
        return !soundsLikeTrail
            && min(streetDistance(geom.first!, local: true), streetDistance(geom.last!, local: true)) <= cityStreetReach
            && samples.allSatisfy { streetDistance($0) <= cityMaxStreetGap }
    }
}

// MARK: - Build

struct OutTrail: Encodable {
    let id: Int
    let name: String?
    let cat: String
    let legal: Bool
    let diff: String?
    let diffSrc: String?   // "rated" or "grade"
    let grade: Double?     // steep-section grade, percent
    let surface: String?
    let len: Int           // meters
    let up: Int?           // meters climbed, in the order pts are drawn
    let down: Int?         // meters descended
    let pts: [Double]      // flattened lat, lon pairs
    // Raw OSM evidence for the route planner's access rules (omitted when the tag is absent).
    let bike: String?      // bicycle=*
    let foot: String?      // foot=*
    let informal: Bool?    // informal=yes
    let oneway: Int?       // 1 = only in drawing direction, -1 = only against it
    let onewayBike: Int?   // oneway:bicycle (0 = bikes exempt from oneway)
    let bridge: Bool?      // bridge or tunnel: never snapped to lines it crosses
}

/// The OSM tags the route planner needs, kept per segment.
struct RouteTags {
    var bike: String?, foot: String?, informal = false
    var oneway: Int?, onewayBike: Int?, bridge = false

    init(_ t: [String: String]) {
        bike = t["bicycle"]; foot = t["foot"]; informal = t["informal"] == "yes"
        oneway = Self.direction(t["oneway"]); onewayBike = Self.direction(t["oneway:bicycle"])
        bridge = (t["bridge"].map { $0 != "no" } ?? false) || (t["tunnel"].map { $0 != "no" } ?? false)
    }

    static func direction(_ v: String?) -> Int? {
        switch v {
        case "yes", "1", "true": 1
        case "-1", "reverse": -1
        case "no", "0", "false": 0
        default: nil
        }
    }
}

/// A classified way, before tidying and difficulty.
struct Segment {
    var id: Int
    var name: String?
    var cat: Category
    var legal: Bool
    var rated: Difficulty?
    var surface: String?
    var geom: [LatLon]
    var tags: RouteTags
    var length: Double { zip(geom, geom.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) } }
}

let elevation = ElevationSource(cacheDir: cacheDir)
let town = TownIndex(townWays)
var namedLength: [String: Double] = [:]
for way in ways {
    guard let name = way.tags?["name"], let g = way.geometry, g.count >= 2 else { continue }
    for j in 1..<g.count { namedLength[name, default: 0] += distance(g[j - 1], g[j]) }
}

var segments: [Segment] = []
for way in ways {
    guard let tags = way.tags, let geom = way.geometry, geom.count >= 2,
          let (osmCat, legal) = classify(tags) else { continue }
    var seg = Segment(id: way.id, name: tags["name"], cat: osmCat, legal: legal,
                      rated: ratedDifficulty(tags), surface: tags["surface"], geom: geom, tags: RouteTags(tags))
    if seg.cat == .singletrack || seg.cat == .walkway,
       town.isCityTrail(geom, length: seg.length, name: seg.name, namedTotal: seg.name.map { namedLength[$0] ?? 0 } ?? 0) {
        seg.cat = .city
    }
    segments.append(seg)
}
print("\(segments.count) trail segments classified")

// MARK: - Tidy
//
// OSM splits one trail into many ways (at every junction and tag change), leaves short unnamed gaps
// inside named trails, and has tiny dead-end stubs. Segments the user has edited or deleted
// (data/edits.json, read only here) are never touched, so their ids keep meaning the same thing.

let protectedIDs: Set<Int> = {
    struct Edits: Decodable { struct T: Decodable { let id: Int }; let changed: [T]; let deleted: [Int] }
    guard let data = try? Data(contentsOf: root.appendingPathComponent("data/edits.json")),
          let edits = try? JSONDecoder().decode(Edits.self, from: data) else { return [] }
    return Set(edits.changed.map(\.id) + edits.deleted)
}()
print("Leaving \(protectedIDs.count) user-edited segments untouched")

func nodeKey(_ p: LatLon) -> Int64 { Int64((p.lat * 1e6).rounded()) << 32 | Int64(UInt32(bitPattern: Int32((p.lon * 1e6).rounded()))) }

/// Segment indices with an end at each node.
func endIndex(_ segs: [Segment]) -> [Int64: [Int]] {
    var index: [Int64: [Int]] = [:]
    for (i, s) in segs.enumerated() {
        index[nodeKey(s.geom.first!), default: []].append(i)
        index[nodeKey(s.geom.last!), default: []].append(i)
    }
    return index
}

/// Joins pieces that share endpoints into one line, walking from one end. Pieces that don't chain
/// cleanly (possible after OSM changes) are appended in order, flipped to start at the nearer end.
func chain(_ pieces: [[LatLon]]) -> [LatLon] {
    var remaining = pieces
    var line = remaining.removeFirst()
    // Start from a piece end that no other piece touches, so the walk covers the whole chain.
    let touched = Set(pieces.dropFirst().flatMap { [nodeKey($0.first!), nodeKey($0.last!)] })
    if touched.contains(nodeKey(line.first!)) && !touched.contains(nodeKey(line.last!)) { line.reverse() }
    while !remaining.isEmpty {
        let end = nodeKey(line.last!), start = nodeKey(line.first!)
        if let i = remaining.firstIndex(where: { nodeKey($0.first!) == end }) { line += remaining.remove(at: i).dropFirst() }
        else if let i = remaining.firstIndex(where: { nodeKey($0.last!) == end }) { line += remaining.remove(at: i).reversed().dropFirst() }
        else if let i = remaining.firstIndex(where: { nodeKey($0.last!) == start }) { line = remaining.remove(at: i) + line.dropFirst() }
        else if let i = remaining.firstIndex(where: { nodeKey($0.first!) == start }) { line = remaining.remove(at: i).reversed() + line.dropFirst() }
        else {
            let g = remaining.removeFirst()
            line += distance(line.last!, g.first!) <= distance(line.last!, g.last!) ? g : g.reversed()
        }
    }
    return line
}

/// Combines segments into one under `id`, keeping the first name and surface and the hardest rating.
func combine(_ members: [Segment], id: Int) -> Segment {
    var seg = members[0]
    seg.id = id
    seg.name = members.compactMap(\.name).first
    seg.geom = chain(members.map(\.geom))
    seg.rated = members.compactMap(\.rated).max { $0.rank < $1.rank }
    seg.surface = members.compactMap(\.surface).first
    // Bridge only if every piece is; one-way only if every piece agrees after chaining (pieces may be flipped).
    seg.tags.bridge = members.allSatisfy(\.tags.bridge)
    /// The member's direction tag relative to the chained line (nil = tag absent, 0 = explicitly two-way).
    func direction(_ m: Segment, _ v: Int?) -> Int? {
        guard let v, v != 0 else { return v }
        guard let i = seg.geom.firstIndex(where: { nodeKey($0) == nodeKey(m.geom[0]) }),
              i + 1 < seg.geom.count, nodeKey(seg.geom[i + 1]) == nodeKey(m.geom[1]) else { return -v }
        return v
    }
    let ow = Set(members.map { direction($0, $0.tags.oneway) })
    let owb = Set(members.map { direction($0, $0.tags.onewayBike) })
    seg.tags.oneway = ow.count == 1 ? ow.first! : nil
    seg.tags.onewayBike = owb.count == 1 ? owb.first! : nil
    return seg
}

// Every join ever made, as merged id → OSM way ids. Replaying these first keeps merged ids stable,
// so an edit to a joined trail (stored under the merged id) never brings its old pieces back.
let mergesURL = root.appendingPathComponent("data/merges.json")
var mergeParts = (try? JSONDecoder().decode([String: [Int]].self, from: Data(contentsOf: mergesURL)))
    .map { Dictionary(uniqueKeysWithValues: $0.compactMap { k, v in Int(k).map { ($0, v) } }) } ?? [:]
do {
    let indexByID = Dictionary(segments.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
    var absorbed = Set<Int>(), replaced: [Int: Segment] = [:]
    for (id, parts) in mergeParts.sorted(by: { $0.key < $1.key }) {
        let present = parts.compactMap { indexByID[$0] }.filter { !absorbed.contains($0) }
        guard !present.isEmpty else { mergeParts[id] = nil; continue }
        replaced[present[0]] = combine(present.map { segments[$0] }, id: id)
        absorbed.formUnion(present.dropFirst())
    }
    segments = segments.indices.compactMap { absorbed.contains($0) ? nil : replaced[$0] ?? segments[$0] }
    print("Replayed \(mergeParts.count) recorded joins")
}

// 1. Fill gaps: a short unnamed piece with the same named trail at both ends takes that name.
var renamed = 0
for _ in 0..<3 {
    let ends = endIndex(segments)
    var changed = false
    for i in segments.indices where segments[i].name == nil && !protectedIDs.contains(segments[i].id) && segments[i].length <= 300 {
        func names(_ p: LatLon) -> Set<String> {
            Set((ends[nodeKey(p)] ?? []).filter { $0 != i && segments[$0].cat == segments[i].cat }.compactMap { segments[$0].name })
        }
        let shared = names(segments[i].geom.first!).intersection(names(segments[i].geom.last!))
        if shared.count == 1 { segments[i].name = shared.first; renamed += 1; changed = true }
    }
    if !changed { break }
}

// 2. Join: pieces of the same trail (same name, type and bike access) that meet end to end become one.
//    Unnamed pieces join only where nothing else meets them.
var parent = Array(segments.indices)
func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
for (_, members) in endIndex(segments) {
    let groups = Dictionary(grouping: members) { "\(segments[$0].name ?? "")|\(segments[$0].cat)|\(segments[$0].legal)" }
    for (_, g) in groups where g.count == 2 && g[0] != g[1] {
        let (a, b) = (g[0], g[1])
        guard !protectedIDs.contains(segments[a].id), !protectedIDs.contains(segments[b].id),
              segments[a].name != nil || members.count == 2,
              root(a) != root(b) else { continue }  // never close a loop
        parent[root(a)] = root(b)
    }
}
var joinedAway = 0
do {
    var absorbed = Set<Int>(), replaced: [Int: Segment] = [:]
    for (_, members) in Dictionary(grouping: segments.indices, by: root) where members.count > 1 {
        let ids = members.map { segments[$0].id }
        let parts = ids.flatMap { mergeParts.removeValue(forKey: $0) ?? [$0] }
        let id = parts.min()!
        mergeParts[id] = parts.sorted()
        let first = members.min()!
        replaced[first] = combine(members.map { segments[$0] }, id: id)
        absorbed.formUnion(members.filter { $0 != first })
        joinedAway += members.count - 1
    }
    segments = segments.indices.compactMap { absorbed.contains($0) ? nil : replaced[$0] ?? segments[$0] }
}
let mergesOut = JSONEncoder()
mergesOut.outputFormatting = [.sortedKeys]
try mergesOut.encode(Dictionary(uniqueKeysWithValues: mergeParts.map { (String($0.key), $0.value) })).write(to: mergesURL)

// 3. Remove tiny unnamed dead-end stubs: an end touches no other trail and no street
//    (a short path from a street is a trailhead access, so it stays).
var vertexUse: [Int64: Int] = [:]
for s in segments { for k in Set(s.geom.map(nodeKey)) { vertexUse[k, default: 0] += 1 } }
let beforeStubs = segments.count
segments.removeAll { s in
    s.name == nil && !protectedIDs.contains(s.id) && s.length < 25
        && [s.geom.first!, s.geom.last!].contains { vertexUse[nodeKey($0)] == 1 && town.streetDistance($0) > 10 }
}
print("Tidy: named \(renamed) gaps, joined away \(joinedAway) more split pieces, removed \(beforeStubs - segments.count) stubs")

// MARK: - Difficulty and output

var out: [OutTrail] = []
var counts: [String: Int] = [:]
for (i, seg) in segments.enumerated() {
    var diff: Difficulty? = nil, src: String? = nil, grade: Double? = nil
    if seg.cat == .singletrack {
        if let r = seg.rated { diff = r; src = "rated" }
        if let g = gradeStats(seg.geom, elev: elevation) {
            grade = (g.steep * 1000).rounded() / 10
            if diff == nil { diff = estimatedDifficulty(g); src = "grade" }
        }
        if diff == nil { diff = .intermediate; src = "default" }
    }
    let round5 = { (v: Double) in (v * 100_000).rounded() / 100_000 }
    let geom = seg.geom.map { LatLon(lat: round5($0.lat), lon: round5($0.lon)) }
    let change = elevationChange(geom, elev: elevation)
    out.append(OutTrail(
        id: seg.id, name: seg.name, cat: seg.cat.rawValue, legal: seg.legal,
        diff: diff?.rawValue, diffSrc: src, grade: grade, surface: seg.surface,
        len: Int(seg.length.rounded()), up: change.map { Int($0.up.rounded()) }, down: change.map { Int($0.down.rounded()) },
        pts: geom.flatMap { [$0.lat, $0.lon] },
        bike: seg.tags.bike, foot: seg.tags.foot, informal: seg.tags.informal ? true : nil,
        oneway: seg.tags.oneway == 0 ? nil : seg.tags.oneway, onewayBike: seg.tags.onewayBike,
        bridge: seg.tags.bridge ? true : nil))
    counts["\(seg.cat.rawValue)\(seg.cat == .singletrack ? (seg.legal ? "-bike-" : "-nobike-") + (diff?.rawValue ?? "") : "")", default: 0] += 1
    if i % 2000 == 0 { print("  processed \(i)/\(segments.count)…") }
}

struct Output: Encodable {
    let generated: String
    let source: String
    let trails: [OutTrail]
}
let encoder = JSONEncoder()
let output = Output(generated: ISO8601DateFormatter().string(from: Date()),
                    source: "© OpenStreetMap contributors (ODbL). Elevation: AWS Terrain Tiles.",
                    trails: out)
try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try encoder.encode(output).write(to: outputURL)
print("Wrote \(out.count) trails to \(outputURL.path)")
for (k, v) in counts.sorted(by: { $0.key < $1.key }) { print("  \(k): \(v)") }

// MARK: - Roads (route planner connections between addresses and trailheads)
//
// Streets from the town query above. They aren't drawn (Apple Maps shows them); the route planner
// uses them to connect addresses, saved places and trailheads.

struct OutRoad: Encodable {
    let id: Int
    let name: String?
    let hw: String         // residential, tertiary, …
    let surface: String?
    let bike: String?
    let foot: String?
    let oneway: Int?
    let onewayBike: Int?
    let bridge: Bool?
    let pts: [Double]
}
var roads: [OutRoad] = []
for way in townWays {
    guard let t = way.tags, let hw = t["highway"], let g = way.geometry, g.count >= 2 else { continue }
    if let access = t["access"], ["private", "no"].contains(access),
       !bikeYes.contains(t["bicycle"] ?? ""), !bikeYes.contains(t["foot"] ?? "") { continue }
    let tags = RouteTags(t)
    let round5 = { (v: Double) in (v * 100_000).rounded() / 100_000 }
    roads.append(OutRoad(id: way.id, name: t["name"], hw: hw, surface: t["surface"], bike: tags.bike, foot: tags.foot,
                         oneway: tags.oneway == 0 ? nil : tags.oneway, onewayBike: tags.onewayBike,
                         bridge: tags.bridge ? true : nil, pts: g.flatMap { [round5($0.lat), round5($0.lon)] }))
}
struct RoadOutput: Encodable { let generated: String; let source: String; let roads: [OutRoad] }
let roadsURL = outputURL.deletingLastPathComponent().appendingPathComponent("roads.json")
try encoder.encode(RoadOutput(generated: ISO8601DateFormatter().string(from: Date()),
                              source: "© OpenStreetMap contributors (ODbL)", roads: roads)).write(to: roadsURL)
print("Wrote \(roads.count) roads to \(roadsURL.path)")
