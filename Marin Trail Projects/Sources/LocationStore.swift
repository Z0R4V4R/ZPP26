// Saved places (data/locations.json): pins you drop and name, usable as route starts, stops and
// destinations. Stored locally only, apart from trail edits, so they survive data rebuilds and reverts.
import AppKit
import MapKit

enum PlaceCategory: String, Codable, CaseIterable {
    case home, school, trailhead, parking, water, restroom, meetingPoint, custom

    var label: String {
        switch self {
        case .home: "Home"
        case .school: "School"
        case .trailhead: "Trailhead"
        case .parking: "Parking"
        case .water: "Water"
        case .restroom: "Restroom"
        case .meetingPoint: "Meeting point"
        case .custom: "Custom"
        }
    }
    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .school: "graduationcap.fill"
        case .trailhead: "signpost.right.fill"
        case .parking: "parkingsign"
        case .water: "drop.fill"
        case .restroom: "toilet.fill"
        case .meetingPoint: "person.3.fill"
        case .custom: "mappin"
        }
    }
    var color: String {
        switch self {
        case .home: "#E0533D"
        case .school: "#8E5CD9"
        case .trailhead: "#2E8B57"
        case .parking: "#2F6FDB"
        case .water: "#1FA3C7"
        case .restroom: "#7A7A7A"
        case .meetingPoint: "#F08C00"
        case .custom: "#D6336C"
        }
    }
}

/// SF Symbols offered for pins.
let placeSymbols = ["mappin", "house.fill", "graduationcap.fill", "signpost.right.fill", "parkingsign", "drop.fill",
                    "toilet.fill", "person.3.fill", "star.fill", "flag.fill", "bicycle", "figure.run", "mountain.2.fill",
                    "tree.fill", "binoculars.fill", "cup.and.saucer.fill", "camera.fill", "exclamationmark.triangle.fill",
                    "wrench.and.screwdriver.fill", "heart.fill"]

struct SavedLocation: Codable, Equatable {
    var id = UUID()
    var name: String
    var category: PlaceCategory
    var symbol: String
    var color: String      // #RRGGBB
    var lat: Double
    var lon: Double
    var address: String?
    var notes = ""
    var favorite = false
    var created = Date()
    var modified = Date()

    init(name: String, category: PlaceCategory, coordinate c: CLLocationCoordinate2D) {
        self.name = name
        self.category = category
        symbol = category.symbol
        color = category.color
        lat = c.latitude
        lon = c.longitude
    }

    var coordinate: CLLocationCoordinate2D {
        get { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
        set { lat = newValue.latitude; lon = newValue.longitude }
    }
    var nsColor: NSColor { NSColor(hex: color) ?? .systemRed }
}

final class LocationStore {
    private struct File: Codable {
        var version = 1
        var updated = Date()
        var locations: [SavedLocation]
    }
    static let fileName = "locations.json"
    private(set) var locations: [SavedLocation] = []
    var onChange: (() -> Void)?

    init() {
        locations = PlannerFiles.read(File.self, Self.fileName)?.locations ?? []
    }

    private func persist() {
        PlannerFiles.write(File(updated: Date(), locations: locations), Self.fileName)
        onChange?()
    }

    func location(_ id: UUID) -> SavedLocation? { locations.first { $0.id == id } }

    @discardableResult
    func add(_ l: SavedLocation) -> SavedLocation {
        locations.append(l)
        persist()
        return l
    }

    func update(_ id: UUID, _ change: (inout SavedLocation) -> Void) {
        guard let i = locations.firstIndex(where: { $0.id == id }) else { return }
        change(&locations[i])
        locations[i].modified = Date()
        persist()
    }

    func move(_ id: UUID, to c: CLLocationCoordinate2D) {
        update(id) { $0.coordinate = c; $0.address = nil }
    }

    func delete(_ id: UUID) {
        locations.removeAll { $0.id == id }
        persist()
    }

    /// Favorites first, then by category and name.
    var sorted: [SavedLocation] {
        locations.sorted {
            if $0.favorite != $1.favorite { return $0.favorite }
            let a = PlaceCategory.allCases.firstIndex(of: $0.category)!, b = PlaceCategory.allCases.firstIndex(of: $1.category)!
            return a != b ? a < b : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func search(_ text: String) -> [SavedLocation] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return sorted }
        return sorted.filter {
            $0.name.lowercased().contains(q) || $0.category.label.lowercased().contains(q)
                || ($0.address?.lowercased().contains(q) ?? false) || $0.notes.lowercased().contains(q)
        }
    }

    /// The place a typed name refers to: exact name, then category ("home"), then a name containing it.
    func match(_ name: String) -> SavedLocation? {
        let q = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return nil }
        return locations.first { $0.name.lowercased() == q }
            ?? locations.first { $0.category.label.lowercased() == q }
            ?? locations.first { $0.name.lowercased().contains(q) || q.contains($0.name.lowercased()) }
    }
}

extension NSColor {
    convenience init?(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                  blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}
