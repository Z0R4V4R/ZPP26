import AppKit
import MapKit

/// Elevation gain for a trail: the climbing when ridden uphill (the larger of the two directions).
struct Climb {
    let gain: Int   // meters

    var summary: String { "Elevation gain: \(Int((Double(gain) * 3.28084 / 10).rounded()) * 10) ft" }
}

enum TrailCategory: String, Codable, CaseIterable {
    case singletrack, fireRoad, pavedBike, walkway, city

    var label: String {
        switch self {
        case .singletrack: "Singletrack"
        case .fireRoad: "Fire road"
        case .pavedBike: "Paved bike path"
        case .walkway: "Paved walkway"
        case .city: "City trail"
        }
    }
}

enum Difficulty: String, Codable, CaseIterable {
    case easy, intermediate, hard

    var label: String {
        switch self {
        case .easy: "Easy"
        case .intermediate: "Intermediate"
        case .hard: "Hard"
        }
    }
}

struct Trail: Codable, Equatable {
    var id: Int
    var name: String?
    var cat: TrailCategory
    var legal: Bool
    var diff: Difficulty?
    var diffSrc: String?   // "rated", "grade", "default", or "user"
    var grade: Double?
    var surface: String?
    var len: Int
    /// Meters climbed and descended, in the order the points are drawn. Nil until computed.
    var up: Int?
    var down: Int?
    var pts: [Double]
    var edited: Bool?
    // Raw OSM access evidence from the data builder (nil = tag absent). The route planner's access
    // rules (RouteModels.swift) read these; `legal` stays the map's yes/no answer.
    var bike: String? = nil        // bicycle=*
    var foot: String? = nil        // foot=*
    var informal: Bool? = nil      // informal=yes (unofficial trail)
    var oneway: Int? = nil         // 1 = only in drawing direction, -1 = only against it
    var onewayBike: Int? = nil     // oneway:bicycle; 0 = bikes exempt
    var bridge: Bool? = nil        // bridge or tunnel
    /// "user" once you've set bike access yourself in edit mode.
    var legalSrc: String? = nil
    /// Marked temporarily closed by you (edit mode). Routes never use closed trails.
    var closed: Bool? = nil

    var coordinates: [CLLocationCoordinate2D] {
        get {
            stride(from: 0, to: pts.count - 1, by: 2).map {
                CLLocationCoordinate2D(latitude: pts[$0], longitude: pts[$0 + 1])
            }
        }
        set {
            let round5 = { (v: Double) in (v * 100_000).rounded() / 100_000 }
            pts = newValue.flatMap { [round5($0.latitude), round5($0.longitude)] }
            let mapPoints = newValue.map(MKMapPoint.init)
            len = Int(zip(mapPoints, mapPoints.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }.rounded())
            // New shape, new climbing: TrailStore recomputes it in the background.
            up = nil
            down = nil
        }
    }

    var style: TrailStyle {
        switch cat {
        case .singletrack: .singletrack(diff ?? .intermediate, bikeLegal: legal)
        case .fireRoad: .fireRoad(bikeLegal: legal)
        case .pavedBike: .pavedBike
        case .walkway: .walkway
        case .city: .city(bikeLegal: legal)
        }
    }

    var isOSM: Bool { id > 0 }
}

/// A trail prepared for rendering and hit-testing.
struct LoadedTrail {
    /// Mutable only so background climbing results can be filled in without rebuilding the polyline.
    fileprivate(set) var trail: Trail
    let polyline: MKPolyline
    let mapPoints: [MKMapPoint]
    let bounds: MKMapRect

    init(_ trail: Trail) {
        self.trail = trail
        var coords = trail.coordinates
        polyline = MKPolyline(coordinates: &coords, count: coords.count)
        mapPoints = coords.map(MKMapPoint.init)
        bounds = polyline.boundingMapRect
    }
}

/// Owns the trail network.
///
/// Edits are stored separately from the downloaded trail data, as a small overlay of changed and
/// deleted segments (`data/edits.json` in the project folder). The overlay is re-applied on every
/// launch, so edits are permanent: they survive rebuilds and `tools/update_data.sh --refresh`.
final class TrailStore {
    private struct File: Codable { var generated: String?; let source: String; let trails: [Trail] }
    private struct EditsFile: Codable {
        var version = 1
        var updated: String
        var changed: [Trail]   // edited OSM segments (positive ids) and segments you created (negative ids)
        var deleted: [Int]     // OSM segments you deleted or joined into another segment
    }

    private(set) var trails: [LoadedTrail] = []
    private var indexByID: [Int: Int] = [:]
    private var base: [Int: Trail] = [:]
    private var baseOrder: [Int] = []
    private(set) var sourceNote = ""
    private(set) var hasUserEdits = false
    /// Bumped whenever the set of trails changes (not for background climbing), so the route planner
    /// knows when its routing graph is out of date.
    private(set) var revision = 0
    private var undoStack: [[Trail]] = []
    private var nextUserID = -1

    var canUndo: Bool { !undoStack.isEmpty }

    /// Where edits live: the project's data folder when the app was built from it, else Application Support.
    static let editsURL: URL = {
        if let path = ProcessInfo.processInfo.environment["MARINTRAIL_EDITS_PATH"] {
            return URL(fileURLWithPath: path)
        }
        if let project = Bundle.main.object(forInfoDictionaryKey: "MarinTrailProjectDir") as? String {
            let dataDir = URL(fileURLWithPath: project).appendingPathComponent("data", isDirectory: true)
            if FileManager.default.fileExists(atPath: dataDir.path) {
                return dataDir.appendingPathComponent("edits.json")
            }
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Marin Trail Project/edits.json")
    }()

    init() {
        loadBase()
        var raw = baseOrder.map { base[$0]! }
        if let data = try? Data(contentsOf: Self.editsURL),
           let edits = try? JSONDecoder().decode(EditsFile.self, from: data) {
            let deleted = Set(edits.deleted)
            var changed = Dictionary(edits.changed.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            // Edits saved before access tags existed: take the OSM evidence from the downloaded data,
            // and treat a bike-access value that differs from it as one you set.
            for (id, t) in changed {
                guard let b = base[id] else { continue }
                var u = t
                if u.bike == nil { u.bike = b.bike }
                if u.foot == nil { u.foot = b.foot }
                if u.informal == nil { u.informal = b.informal }
                if u.oneway == nil { u.oneway = b.oneway }
                if u.onewayBike == nil { u.onewayBike = b.onewayBike }
                if u.bridge == nil { u.bridge = b.bridge }
                if u.legalSrc == nil && u.legal != b.legal { u.legalSrc = "user" }
                changed[id] = u
            }
            // Edits saved before climbing existed: reuse the downloaded numbers when the shape is unchanged.
            for (id, t) in changed where t.up == nil {
                if let b = base[id], b.pts == t.pts { changed[id]!.up = b.up; changed[id]!.down = b.down }
            }
            raw = raw.filter { !deleted.contains($0.id) }.map { changed[$0.id] ?? $0 }
            let present = Set(raw.map(\.id))
            raw += edits.changed.filter { !present.contains($0.id) }.map { changed[$0.id]! }
            hasUserEdits = !edits.changed.isEmpty || !edits.deleted.isEmpty
        }
        setTrails(raw)
        nextUserID = min(0, raw.map(\.id).min() ?? 0) - 1
        fillElevation()
    }

    private func loadBase() {
        guard let url = Bundle.main.url(forResource: "trails", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else {
            sourceNote = "Trail data missing — run tools/update_data.sh"
            return
        }
        sourceNote = file.source
        base = Dictionary(file.trails.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        baseOrder = file.trails.map(\.id)
    }

    /// Unchanged trails keep their LoadedTrail (and polyline), so the map only redraws what changed.
    private func setTrails(_ raw: [Trail]) {
        revision += 1
        let old = trails, oldIndex = indexByID
        trails = raw.map { t in
            if let i = oldIndex[t.id], old[i].trail == t { return old[i] }
            return LoadedTrail(t)
        }
        indexByID = Dictionary(uniqueKeysWithValues: trails.enumerated().map { ($1.trail.id, $0) })
    }

    func trail(id: Int) -> LoadedTrail? { indexByID[id].map { trails[$0] } }

    // MARK: - Queries

    /// Nearest visible trail to `point` within `tolerance` (both in map points).
    func nearestTrail(to point: MKMapPoint, tolerance: Double, excluding: Int? = nil,
                      visible: (TrailStyle) -> Bool) -> LoadedTrail? {
        let probe = MKMapRect(x: point.x - tolerance, y: point.y - tolerance,
                              width: tolerance * 2, height: tolerance * 2)
        var best: (LoadedTrail, Double)?
        for t in trails where t.trail.id != excluding && t.bounds.intersects(probe) && visible(t.trail.style) {
            let d = Self.project(point, onto: t.mapPoints).distance
            if d <= tolerance && d < (best?.1 ?? .infinity) { best = (t, d) }
        }
        return best?.0
    }

    /// All segments that make up the same named trail near `trail` (OSM splits trails into many ways).
    func segments(matching trail: LoadedTrail) -> [LoadedTrail] {
        guard let name = trail.trail.name else { return [trail] }
        let reach = MKMapPointsPerMeterAtLatitude(38) * 4000
        let area = trail.bounds.insetBy(dx: -reach, dy: -reach)
        return trails.filter {
            $0.trail.name == name && $0.trail.cat == trail.trail.cat && $0.bounds.intersects(area)
        }
    }

    /// Closest point on a polyline: the segment index it falls on, the point, and its distance.
    static func project(_ p: MKMapPoint, onto pts: [MKMapPoint]) -> (segment: Int, point: MKMapPoint, distance: Double) {
        var best = (segment: 0, point: pts.first ?? p, distance: Double.infinity)
        for i in 1..<max(pts.count, 1) {
            let a = pts[i - 1], b = pts[i]
            let dx = b.x - a.x, dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0
            let q = MKMapPoint(x: a.x + t * dx, y: a.y + t * dy)
            let d = ((q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)).squareRoot()
            if d < best.distance { best = (i - 1, q, d) }
        }
        return best
    }

    // MARK: - Edits

    private func commit(_ raw: [Trail]) {
        undoStack.append(trails.map(\.trail))
        if undoStack.count > 100 { undoStack.removeFirst() }
        setTrails(raw)
        save()
        fillElevation()
    }

    // MARK: - Climbing

    /// Called on the main thread when background climbing results have been filled in.
    var onElevationUpdate: (() -> Void)?
    private let elevationQueue = DispatchQueue(label: "elevation", qos: .utility)
    private lazy var elevationSource = ElevationSource(cacheDir: Self.cacheURL)
    private var elevationPending: Set<Int> = []
    /// Shapes whose elevation couldn't be loaded (offline), so they aren't retried after every edit.
    private var elevationFailed: [Int: [Double]] = [:]

    /// Elevation tiles: the project's data/cache when built from the project, else Application Support.
    static let cacheURL: URL = {
        if let path = ProcessInfo.processInfo.environment["MARINTRAIL_CACHE_DIR"] { return URL(fileURLWithPath: path) }
        if let project = Bundle.main.object(forInfoDictionaryKey: "MarinTrailProjectDir") as? String {
            let dataDir = URL(fileURLWithPath: project).appendingPathComponent("data", isDirectory: true)
            if FileManager.default.fileExists(atPath: dataDir.path) { return dataDir.appendingPathComponent("cache") }
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Marin Trail Project/cache")
    }()

    /// Computes climbing in the background for trails that don't have it yet (new or reshaped ones).
    /// Results aren't undo steps; a result is dropped if the trail changed shape in the meantime.
    private func fillElevation() {
        let todo = trails.map(\.trail).filter {
            $0.up == nil && !elevationPending.contains($0.id) && elevationFailed[$0.id] != $0.pts
        }
        guard !todo.isEmpty else { return }
        elevationPending.formUnion(todo.map(\.id))
        let source = elevationSource
        elevationQueue.async { [weak self] in
            let results = todo.map { t -> (Trail, (up: Double, down: Double)?) in
                let pts = stride(from: 0, to: t.pts.count - 1, by: 2).map { LatLon(lat: t.pts[$0], lon: t.pts[$0 + 1]) }
                return (t, elevationChange(pts, elev: source))
            }
            DispatchQueue.main.async { self?.applyElevation(results) }
        }
    }

    private func applyElevation(_ results: [(Trail, (up: Double, down: Double)?)]) {
        var changed = false
        for (t, change) in results {
            elevationPending.remove(t.id)
            guard let i = indexByID[t.id], trails[i].trail.pts == t.pts, trails[i].trail.up == nil else { continue }
            guard let change else { elevationFailed[t.id] = t.pts; continue }
            trails[i].trail.up = Int(change.up.rounded())
            trails[i].trail.down = Int(change.down.rounded())
            changed = true
        }
        guard changed else { return }
        save()
        onElevationUpdate?()
        fillElevation()   // trails edited while this batch ran
    }

    /// Elevation gain for a whole trail: its segments chained end to end, so pieces drawn in opposite
    /// directions add up correctly. Nil while any segment's climbing is still being computed.
    static func climb(_ segments: [LoadedTrail]) -> Climb? {
        guard !segments.isEmpty, segments.allSatisfy({ $0.trail.up != nil }) else { return nil }
        /// Walks every segment from a starting one, always continuing at the nearest remaining end
        /// (OSM pieces of one trail can be separated by a road or parking lot).
        func walk(from first: Int, reversed firstReversed: Bool)
            -> (up: Int, down: Int, last: (Int, Bool)) {
            var left = Array(segments.indices)
            var up = 0, down = 0, end = MKMapPoint(), last = (first, firstReversed)
            var next = (first, firstReversed)
            while true {
                let (i, reversed) = next
                left.removeAll { $0 == i }
                let s = segments[i]
                up += reversed ? s.trail.down! : s.trail.up!
                down += reversed ? s.trail.up! : s.trail.down!
                end = reversed ? s.mapPoints.first! : s.mapPoints.last!
                last = (i, reversed)
                guard !left.isEmpty else { break }
                // distance(to:) is in meters.
                next = left.flatMap { j in [(j, false, end.distance(to: segments[j].mapPoints.first!)),
                                            (j, true, end.distance(to: segments[j].mapPoints.last!))] }
                    .min { $0.2 < $1.2 }.map { ($0.0, $0.1) }!
            }
            return (up, down, last)
        }
        // Two passes: the first ends at one extreme of the trail; the second starts from there,
        // walking the last segment backward, so the whole trail is covered in one direction.
        let rough = walk(from: 0, reversed: false)
        let w = walk(from: rough.last.0, reversed: !rough.last.1)
        return Climb(gain: max(w.up, w.down))
    }

    /// Applies `change` to each listed trail as one undoable edit.
    func modify(_ ids: [Int], _ change: (inout Trail) -> Void) {
        var raw = trails.map(\.trail)
        for id in ids {
            guard let i = indexByID[id] else { continue }
            change(&raw[i])
            raw[i].edited = true
        }
        commit(raw)
    }

    func setCoordinates(_ id: Int, _ coords: [CLLocationCoordinate2D]) {
        guard coords.count >= 2 else { return }
        modify([id]) { $0.coordinates = coords }
    }

    /// Adds a new trail drawn by the user. It starts as bike-legal intermediate singletrack.
    @discardableResult
    func create(_ coords: [CLLocationCoordinate2D]) -> Int {
        var t = Trail(id: nextUserID, name: nil, cat: .singletrack, legal: true, diff: .intermediate,
                      diffSrc: "user", grade: nil, surface: nil, len: 0, up: nil, down: nil, pts: [], edited: true)
        t.coordinates = coords
        nextUserID -= 1
        commit(trails.map(\.trail) + [t])
        return t.id
    }

    /// Deletes several segments as one undoable edit.
    func delete(_ ids: Set<Int>) {
        commit(trails.map(\.trail).filter { !ids.contains($0.id) })
    }

    /// Splits a trail at the point nearest `point`. Returns the ids of the two halves.
    func split(_ id: Int, at point: MKMapPoint, tolerance: Double) -> (Int, Int)? {
        guard let t = trail(id: id) else { return nil }
        let hit = Self.project(point, onto: t.mapPoints)
        guard hit.distance <= tolerance else { return nil }
        let coords = t.trail.coordinates
        let i = hit.segment
        let first: [CLLocationCoordinate2D], second: [CLLocationCoordinate2D]
        // Snap to an existing vertex if the click is right on one. (distance(to:) is in meters;
        // tolerance is in map points.)
        let snap = tolerance / 2 / MKMapPointsPerMeterAtLatitude(hit.point.coordinate.latitude)
        if i > 0, hit.point.distance(to: t.mapPoints[i]) <= snap {
            first = Array(coords[...i]); second = Array(coords[i...])
        } else if i + 1 < coords.count - 1, hit.point.distance(to: t.mapPoints[i + 1]) <= snap {
            first = Array(coords[...(i + 1)]); second = Array(coords[(i + 1)...])
        } else {
            let q = hit.point.coordinate
            first = Array(coords[...i]) + [q]; second = [q] + Array(coords[(i + 1)...])
        }
        guard first.count >= 2, second.count >= 2,
              first.first!.latitude != first.last!.latitude || first.first!.longitude != first.last!.longitude,
              second.first!.latitude != second.last!.latitude || second.first!.longitude != second.last!.longitude
        else { return nil }

        var a = t.trail, b = t.trail
        a.coordinates = first; a.edited = true
        b.coordinates = second; b.edited = true
        b.id = nextUserID
        nextUserID -= 1
        var raw = trails.map(\.trail)
        let index = indexByID[id]!
        raw[index] = a
        raw.insert(b, at: index + 1)
        commit(raw)
        return (a.id, b.id)
    }

    /// Joins trail `b` onto trail `a` at their closest endpoints. `a` keeps its attributes.
    /// Returns the gap in meters that was bridged, or nil if the trails are too far apart.
    func join(_ aID: Int, _ bID: Int, maxGap: Double = 500) -> Double? {
        guard aID != bID, let a = trail(id: aID), let b = trail(id: bID) else { return nil }
        let ca = a.trail.coordinates, cb = b.trail.coordinates
        let pa = a.mapPoints, pb = b.mapPoints
        let options: [(Double, [CLLocationCoordinate2D], [CLLocationCoordinate2D])] = [
            (pa.last!.distance(to: pb.first!), ca, cb),
            (pa.last!.distance(to: pb.last!), ca, cb.reversed()),
            (pa.first!.distance(to: pb.last!), cb, ca),
            (pa.first!.distance(to: pb.first!), cb.reversed(), ca),
        ]
        let (gap, head, tail) = options.min { $0.0 < $1.0 }!
        guard gap <= maxGap else { return nil }
        let merged = gap < 1 ? head + tail.dropFirst() : head + tail

        var raw = trails.map(\.trail)
        let ai = indexByID[aID]!
        raw[ai].coordinates = merged
        raw[ai].edited = true
        if raw[ai].name == nil { raw[ai].name = b.trail.name }
        raw.remove(at: indexByID[bID]!)
        commit(raw)
        return gap
    }

    func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        setTrails(previous)
        save()
        fillElevation()
        return true
    }

    /// Discards all edits and restores the downloaded data. The edits file is kept as a backup.
    /// Returns the backup's location.
    @discardableResult
    func revertAll() -> URL? {
        var backup: URL?
        if FileManager.default.fileExists(atPath: Self.editsURL.path) {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let url = Self.editsURL.deletingLastPathComponent().appendingPathComponent("edits-backup-\(stamp).json")
            if (try? FileManager.default.moveItem(at: Self.editsURL, to: url)) != nil { backup = url }
        }
        undoStack.removeAll()
        hasUserEdits = false
        setTrails(baseOrder.map { base[$0]! })
        return backup
    }

    /// Writes only the differences from the downloaded data.
    private func save() {
        let current = trails.map(\.trail)
        let changed = current.filter { base[$0.id] != $0 }
        let present = Set(current.map(\.id))
        let deleted = baseOrder.filter { !present.contains($0) }
        hasUserEdits = !changed.isEmpty || !deleted.isEmpty
        let edits = EditsFile(updated: ISO8601DateFormatter().string(from: Date()), changed: changed, deleted: deleted)
        do {
            try FileManager.default.createDirectory(at: Self.editsURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(edits).write(to: Self.editsURL, options: .atomic)
        } catch {
            NSLog("Marin Trail Project: failed to save edits: \(error)")
            let alert = NSAlert()
            alert.messageText = "Couldn't save your trail edits"
            alert.informativeText = "\(Self.editsURL.path)\n\n\(error.localizedDescription)"
            alert.runModal()
        }
    }
}
