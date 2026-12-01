// Saved routes (data/routes.json) and route planner settings (data/route-preferences.json).
// Kept apart from trail edits: Revert All Trail Edits and trail undo never touch them.
import Foundation
import MapKit

/// A trail a saved route uses, with fingerprints of its shape and its access at save time.
struct TrailRef: Codable, Equatable {
    var id: Int
    var shape: UInt64
    var access: UInt64

    static func shape(_ t: Trail) -> UInt64 {
        var h = StableHash()
        for v in t.pts { h.add(v) }
        return h.value
    }

    static func access(_ t: Trail) -> UInt64 {
        var h = StableHash()
        h.add(t.cat.rawValue); h.add(t.legal); h.add(t.legalSrc); h.add(t.closed ?? false)
        h.add(t.bike); h.add(t.foot); h.add(t.informal ?? false)
        h.add(UInt64(bitPattern: Int64(t.oneway ?? 0))); h.add(UInt64(bitPattern: Int64(t.onewayBike ?? 9)))
        return h.value
    }
}

struct SavedRoute: Codable, Equatable {
    var id = UUID()
    var name: String
    var notes = ""
    var activity: Activity
    var routeType: RouteType
    var created = Date()
    var modified = Date()
    var waypoints: [Waypoint]
    /// The complete geometry as planned. Never recalculated behind your back.
    var route: PlannedRoute
    var distance: Double
    var gain: Double?
    var loss: Double?
    var minElevation: Double?
    var maxElevation: Double?
    var preferences: RoutePreferences
    var workout: WorkoutPlan?
    var favorite = false
    var collection: String?
    var trails: [TrailRef] = []

    /// One line for lists: "MTB · Loop · 14.2 mi · 1,980 ft".
    var detail: String {
        var parts = [activity == .bike ? "MTB" : "Run", workout.map { $0.kind.label } ?? routeType.label, Fmt.distance(distance)]
        if let g = gain { parts.append("↑" + Fmt.elevation(g)) }
        return parts.joined(separator: " · ")
    }
}

/// Whether the trails under a saved route still match what it was planned on.
enum RouteDataStatus: Equatable {
    case current
    case changed(shape: [String], access: [String], removed: [String])

    var needsAttention: Bool { self != .current }

    var message: String {
        guard case let .changed(shape, access, removed) = self else { return "Trail data unchanged since saving." }
        func list(_ names: [String]) -> String {
            let unique = Array(Set(names)).sorted()
            return unique.prefix(3).joined(separator: ", ") + (unique.count > 3 ? " and \(unique.count - 3) more" : "")
        }
        var parts: [String] = []
        if !access.isEmpty { parts.append("Access changed on \(list(access)) — check it's still open to you.") }
        if !removed.isEmpty { parts.append("\(list(removed)) no longer exists in the trail data.") }
        if !shape.isEmpty { parts.append("\(list(shape)) has been reshaped.") }
        return parts.joined(separator: " ") + " The saved geometry is unchanged; Recalculate re-plans it on today's data."
    }
}

/// Planner settings that persist between launches.
struct PlannerSettings: Codable, Equatable {
    var version = 1
    var units = Units.imperial
    var activity = Activity.bike
    var routeType = RouteType.loop
    var bikePrefs = RoutePreferences()
    var runPrefs: RoutePreferences = {
        var p = RoutePreferences()
        p.runStyle = .trail
        return p
    }()
    var workout = WorkoutPlan(kind: .intervals)
    var showRoute = true
    var arrows = true
    var distanceMarkers = true
    var gradientColors = false
    var highlightClimbs = false
    var showPlaces = true
}

final class RouteStore {
    private struct File: Codable {
        var version = 1
        var updated = Date()
        var collections: [String]
        var routes: [SavedRoute]
    }
    static let fileName = "routes.json"
    static let settingsName = "route-preferences.json"
    static let defaultCollections = ["Favorite MTB Rides", "Long Runs", "XC Workouts", "Hill Repeats", "Weekend Rides"]

    private(set) var routes: [SavedRoute] = []
    private(set) var collections: [String] = defaultCollections
    var settings = PlannerSettings()

    init() {
        if let f = PlannerFiles.read(File.self, Self.fileName) {
            routes = f.routes
            collections = f.collections
        }
        if let s = PlannerFiles.read(PlannerSettings.self, Self.settingsName) { settings = s }
    }

    @discardableResult
    private func persist() -> Bool {
        PlannerFiles.write(File(updated: Date(), collections: collections, routes: routes), Self.fileName)
    }

    func saveSettings() { PlannerFiles.write(settings, Self.settingsName) }

    func route(_ id: UUID) -> SavedRoute? { routes.first { $0.id == id } }

    /// Adds or replaces (by id) a route.
    func save(_ r: SavedRoute) {
        var r = r
        r.modified = Date()
        if let i = routes.firstIndex(where: { $0.id == r.id }) { routes[i] = r } else { routes.append(r) }
        if let c = r.collection, !collections.contains(c) { collections.append(c) }
        persist()
    }

    func update(_ id: UUID, _ change: (inout SavedRoute) -> Void) {
        guard let i = routes.firstIndex(where: { $0.id == id }) else { return }
        change(&routes[i])
        routes[i].modified = Date()
        persist()
    }

    func delete(_ id: UUID) {
        routes.removeAll { $0.id == id }
        persist()
    }

    @discardableResult
    func duplicate(_ id: UUID) -> SavedRoute? {
        guard var r = route(id) else { return nil }
        r.id = UUID()
        r.name += " copy"
        r.created = Date()
        r.favorite = false
        save(r)
        return r
    }

    /// Saves the route ridden the other way as a new route.
    @discardableResult
    func reversedCopy(_ id: UUID) -> SavedRoute? {
        guard var r = route(id) else { return nil }
        r.id = UUID()
        r.name += " (reversed)"
        r.created = Date()
        r.route = r.route.reversed()
        r.waypoints = r.routeType == .loop ? [r.waypoints[0]] + r.waypoints.dropFirst().reversed() : r.waypoints.reversed()
        (r.gain, r.loss) = (r.loss, r.gain)
        save(r)
        return r
    }

    func addCollection(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !collections.contains(n) else { return }
        collections.append(n)
        persist()
    }

    /// Removes a collection. Its routes stay, unfiled.
    func removeCollection(_ name: String) {
        collections.removeAll { $0 == name }
        for i in routes.indices where routes[i].collection == name { routes[i].collection = nil }
        persist()
    }

    /// Routes matching a search (name, notes, trail names), collection and favorites filter. Newest first.
    func search(_ text: String, collection: String? = nil, favoritesOnly: Bool = false, activity: Activity? = nil) -> [SavedRoute] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        return routes.filter { r in
            (collection == nil || r.collection == collection)
                && (!favoritesOnly || r.favorite)
                && (activity == nil || r.activity == activity)
                && (q.isEmpty || r.name.lowercased().contains(q) || r.notes.lowercased().contains(q)
                    || r.route.segments.contains { $0.name?.lowercased().contains(q) ?? false })
        }.sorted { $0.modified > $1.modified }
    }

    // MARK: Trail data changes

    /// Fingerprints of every trail a route uses.
    static func refs(_ route: PlannedRoute, trails: TrailStore) -> [TrailRef] {
        var seen = Set<Int>()
        return route.segments.compactMap { s in
            guard s.way.kind == .trail, seen.insert(s.way.id).inserted, let t = trails.trail(id: s.way.id)?.trail else { return nil }
            return TrailRef(id: t.id, shape: TrailRef.shape(t), access: TrailRef.access(t))
        }
    }

    /// Compares a saved route's trails with the current trail data.
    static func status(_ r: SavedRoute, trails: TrailStore) -> RouteDataStatus {
        var shape: [String] = [], access: [String] = [], removed: [String] = []
        let names = Dictionary(r.route.segments.filter { $0.way.kind == .trail }.map { ($0.way.id, $0.name ?? "An unnamed trail") },
                               uniquingKeysWith: { a, _ in a })
        for ref in r.trails {
            let name = names[ref.id] ?? "A trail"
            guard let t = trails.trail(id: ref.id)?.trail else { removed.append(name); continue }
            if TrailRef.shape(t) != ref.shape { shape.append(name) }
            if TrailRef.access(t) != ref.access { access.append(name) }
        }
        return shape.isEmpty && access.isEmpty && removed.isEmpty ? .current : .changed(shape: shape, access: access, removed: removed)
    }
}
