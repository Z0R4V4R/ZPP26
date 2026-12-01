import AppKit

/// Visual style for each kind of trail. Solid = bikes allowed, dotted = no bikes.
enum TrailStyle: Hashable {
    case singletrack(Difficulty, bikeLegal: Bool)
    case fireRoad(bikeLegal: Bool)
    case pavedBike
    case walkway
    case city(bikeLegal: Bool)
    /// Display only (the legend's "Color by access" mode); never a trail's own style.
    case access(AccessLevel, byUser: Bool)

    /// Back-to-front draw order: hiking-only underneath, legal singletrack on top.
    static let drawOrder: [TrailStyle] = [
        .walkway,
        .city(bikeLegal: false),
        .singletrack(.easy, bikeLegal: false),
        .singletrack(.intermediate, bikeLegal: false),
        .singletrack(.hard, bikeLegal: false),
        .fireRoad(bikeLegal: false),
        .pavedBike,
        .city(bikeLegal: true),
        .fireRoad(bikeLegal: true),
        .singletrack(.easy, bikeLegal: true),
        .singletrack(.intermediate, bikeLegal: true),
        .singletrack(.hard, bikeLegal: true),
    ] + [AccessLevel.prohibited, .closed, .uncertain, .assumed, .confirmed].flatMap {
        [TrailStyle.access($0, byUser: false), .access($0, byUser: true)]
    }

    var color: NSColor {
        switch self {
        case .singletrack(.easy, _): NSColor(srgbRed: 0.18, green: 0.68, blue: 0.24, alpha: 1)
        case .singletrack(.intermediate, _): NSColor(srgbRed: 0.10, green: 0.42, blue: 0.90, alpha: 1)
        case .singletrack(.hard, _): NSColor(srgbRed: 0.05, green: 0.05, blue: 0.05, alpha: 1)
        case .fireRoad: NSColor(srgbRed: 0.53, green: 0.22, blue: 0.80, alpha: 1)
        case .pavedBike: NSColor(srgbRed: 0.02, green: 0.36, blue: 0.13, alpha: 1)
        case .walkway: NSColor(srgbRed: 0.48, green: 0.48, blue: 0.48, alpha: 1)
        case .city: NSColor(srgbRed: 0.0, green: 0.62, blue: 0.62, alpha: 1)
        case .access(let level, _):
            switch level {
            case .confirmed: NSColor(srgbRed: 0.12, green: 0.62, blue: 0.23, alpha: 1)
            case .assumed: NSColor(srgbRed: 0.18, green: 0.50, blue: 0.93, alpha: 1)
            case .uncertain: NSColor(srgbRed: 0.94, green: 0.55, blue: 0.0, alpha: 1)
            case .prohibited: NSColor(srgbRed: 0.85, green: 0.19, blue: 0.15, alpha: 1)
            case .closed: NSColor(srgbRed: 0.33, green: 0.33, blue: 0.33, alpha: 1)
            }
        }
    }

    var isDotted: Bool {
        switch self {
        case .singletrack(_, let legal), .fireRoad(let legal), .city(let legal): !legal
        case .pavedBike: false
        case .walkway: true
        case .access(let level, _): level == .prohibited || level == .closed
        }
    }

    var lineWidth: CGFloat {
        switch self {
        case .singletrack, .city: 3
        case .fireRoad, .pavedBike: 3.5
        case .walkway: 2
        case .access: 3
        }
    }

    /// Dotted = not allowed; long dashes = access you set yourself (access view only).
    var dashPattern: [NSNumber]? {
        if isDotted { return [0.1, NSNumber(value: Double(lineWidth) * 1.9)] }
        if case .access(_, true) = self { return [8, 5] }
        return nil
    }

    /// Solid lines get a light halo so black trails stay readable on satellite imagery.
    var hasCasing: Bool { !isDotted }

    var layer: TrailLayer {
        switch self {
        case .singletrack(_, true): .bikeSingletrack
        case .singletrack(_, false): .hikingSingletrack
        case .fireRoad: .fireRoads
        case .pavedBike: .pavedBike
        case .walkway: .walkways
        case .city: .cityTrails
        case .access: .bikeSingletrack   // display-only style; filtering uses the trail's own style
        }
    }

    var description: String {
        switch self {
        case .singletrack(_, true): "Singletrack · Bikes allowed"
        case .singletrack(_, false): "Singletrack · No bikes (hiking only)"
        case .fireRoad(true): "Fire road · Bikes allowed"
        case .fireRoad(false): "Fire road · No bikes"
        case .pavedBike: "Paved bike path"
        case .walkway: "Paved walkway · No bikes"
        case .city(true): "City trail · Bikes allowed"
        case .city(false): "City trail · No bikes"
        case .access(let level, let user): level.label + (user ? " (set by you)" : "")
        }
    }
}

/// Groups of styles the user can toggle on and off.
enum TrailLayer: CaseIterable {
    case bikeSingletrack, hikingSingletrack, fireRoads, pavedBike, cityTrails, walkways

    var title: String {
        switch self {
        case .bikeSingletrack: "Bike-legal singletrack"
        case .hikingSingletrack: "Hiking-only singletrack"
        case .fireRoads: "Fire roads"
        case .pavedBike: "Paved bike paths"
        case .cityTrails: "City trails (neighborhood shortcuts)"
        case .walkways: "Paved walkways"
        }
    }

    var defaultOn: Bool { self != .walkways }

    /// Swatches shown in the legend for this layer.
    var legendSwatches: [(TrailStyle, String)] {
        switch self {
        case .bikeSingletrack:
            [(.singletrack(.easy, bikeLegal: true), "Easy"),
             (.singletrack(.intermediate, bikeLegal: true), "Intermediate"),
             (.singletrack(.hard, bikeLegal: true), "Hard")]
        case .hikingSingletrack:
            [(.singletrack(.easy, bikeLegal: false), "Easy"),
             (.singletrack(.intermediate, bikeLegal: false), "Intermediate"),
             (.singletrack(.hard, bikeLegal: false), "Hard")]
        case .fireRoads:
            [(.fireRoad(bikeLegal: true), "Bikes OK"), (.fireRoad(bikeLegal: false), "No bikes")]
        case .pavedBike: [(.pavedBike, "")]
        case .cityTrails: [(.city(bikeLegal: true), "Bikes OK"), (.city(bikeLegal: false), "No bikes")]
        case .walkways: [(.walkway, "")]
        }
    }
}
