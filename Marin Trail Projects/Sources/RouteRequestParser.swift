// Turns a typed request ("a 15-mile loop from Home with 2,000 ft of climbing") into route constraints.
// The parser is local and rule-based: no account, network or paid service. It only fills in
// preferences; the routes themselves always come from the real network (RouteGenerator).
//
// To add an AI interpreter later, implement RouteRequestInterpreter and return the same RouteRequest.
import Foundation

/// A request in structured form, plus a readable list of how each part was understood.
struct RouteRequest {
    var activity: Activity
    var routeType: RouteType?
    var prefs: RoutePreferences
    var startPlace: String?
    var endPlace: String?
    var workout: WorkoutPlan?
    var interpretation: [String] = []
}

protocol RouteRequestInterpreter {
    /// `prefs` are the current preferences; the request starts from them and overrides what the text says.
    func interpret(_ text: String, activity: Activity, prefs: RoutePreferences, units: Units) -> RouteRequest
}

struct RuleBasedInterpreter: RouteRequestInterpreter {
    func interpret(_ text: String, activity current: Activity, prefs base: RoutePreferences, units: Units) -> RouteRequest {
        var t = Self.normalize(text)
        var lines: [String] = []

        // Activity.
        let bikeWords = has(t, #"\b(bike|biking|ride|riding|mtb|cycling|cyclist|mountain bik\w*|singletrack ride|enduro|gravel)\b"#)
        let runWords = has(t, #"\b(run|runs|running|jog|jogging|tempo|intervals?|hill repeats?|5k|10k|marathon|trail running|runner)\b"#)
        let activity: Activity = bikeWords && !runWords ? .bike : runWords && !bikeWords ? .run
            : bikeWords && runWords ? (has(t, #"\b(ride|riding|bike|mtb)\b"#) ? .bike : .run) : current
        lines.append("Activity: \(activity.label)")
        var p = base
        // A fresh request: drop old targets, keep standing settings like access and speed.
        p.targetDistance = nil; p.minDistance = nil; p.maxDistance = nil
        p.targetGain = nil; p.minGain = nil; p.maxGain = nil; p.targetDuration = nil; p.turnaroundDistance = nil

        var req = RouteRequest(activity: activity, routeType: nil, prefs: p)

        // Places: "starting at Home", "from X to Y", "near Y".
        if let m = capture(t, #"\bfrom ([a-z0-9' .&-]+?) to ([a-z0-9' .&-]+?)(?=\s+(?:with|and|for|that|around|about|via)\b|[,.;]|$)"#),
           !Self.isQuantity(m[0]) {
            req.startPlace = m[0].trimmingCharacters(in: .whitespaces)
            req.endPlace = m[1].trimmingCharacters(in: .whitespaces)
            req.routeType = .pointToPoint
        }
        if req.startPlace == nil,
           let m = capture(t, #"\b(?:starting|start|beginning|begin|leaving)\s+(?:at|from)\s+(?:my\s+|the\s+)?([a-z0-9' .&-]+?)(?=\s+(?:with|and|for|that|around|about|via|going|heading)\b|[,.;]|$)"#)
            ?? capture(t, #"\bnear\s+(?:my\s+|the\s+)?([a-z0-9' .&-]+?)(?=\s+(?:with|and|for|that|around|about)\b|[,.;]|$)"#) {
            req.startPlace = m[0].trimmingCharacters(in: .whitespaces)
        }
        if let s = req.startPlace { lines.append("Start: \(s.capitalized)") }
        if let e = req.endPlace { lines.append("Destination: \(e.capitalized)") }

        // Workouts first, so their distances aren't taken as the route distance.
        var workout: WorkoutPlan?
        let warm = takeDistance(&t, before: #"\s*warm\s*ups?"#, units: units)
        let cool = takeDistance(&t, before: #"\s*cool\s*downs?"#, units: units)
        var warmup = warm, cooldown = cool
        if warm != nil && cool == nil && has(t, #"warm\s*ups?\s+and\s+cool\s*downs?"#) { cooldown = warm }
        if has(t, #"\bhill\s*(repeats?|reps?|intervals?|workout)\b|\brepeats? (up|on) a hill\b"#) {
            var w = WorkoutPlan(kind: .hills)
            if let n = capture(t, #"(\d+)\s*(?:x|×|hill|reps?|repeats?|times)"#).flatMap({ Int($0[0]) }) { w.reps = n }
            if let m = capture(t, #"(\d+(?:\.\d+)?)\s*(m|meters?|metres?|ft|feet|km|mi|miles?)\s+(?:long\s+)?hills?\b"#),
               let len = Fmt.parseDistance(m[0] + " " + (m[1].hasPrefix("f") ? "ft" : m[1]), units: units) { w.hillLength = len }
            if let g = capture(t, #"(\d+(?:\.\d+)?)\s*%"#).flatMap({ Double($0[0]) }) { w.hillGrade = g }
            if let warmup { w.warmup = warmup }
            if let cooldown { w.cooldown = cooldown }
            workout = w
            lines.append("Workout: \(w.reps) hill repeats of ~\(Fmt.distance(w.hillLength, units: units)) at ~\(Int(w.hillGrade))%"
                         + ", warm-up \(Fmt.distance(w.warmup, units: units)), cool-down \(Fmt.distance(w.cooldown, units: units))")
        } else if let m = capture(t, #"(\d+)\s*(?:x|×)\s*(\d+(?:\.\d+)?)\s*(m|meters?|metres?|k|km|mi|miles?)?\b"#) {
            var w = WorkoutPlan(kind: .intervals)
            w.reps = Int(m[0]) ?? 6
            w.intervalDistance = Fmt.parseDistance(m[1] + " " + (m[2].isEmpty ? "m" : m[2]), units: units) ?? 800
            if let r = capture(t, #"(\d+(?:\.\d+)?)\s*(m|meters?|k|km|mi|miles?)\s*(?:jog\s+)?(?:recovery|rest|jog)"#) {
                w.recoveryDistance = Fmt.parseDistance(r[0] + " " + r[1], units: units)
            } else if let r = capture(t, #"(\d+(?:\.\d+)?)\s*(s|sec|secs|seconds?|min|mins|minutes?)\s*(?:of\s+)?(?:recovery|rest)"#) {
                let v = Double(r[0]) ?? 90
                w.recoveryTime = r[1].hasPrefix("m") ? v * 60 : v
                w.recoveryDistance = nil
            }
            if let warmup { w.warmup = warmup }
            if let cooldown { w.cooldown = cooldown }
            t = t.replacingOccurrences(of: #"(\d+(?:\.\d+)?)\s*(m|meters?|k|km|mi|miles?|s|sec|secs|seconds?|min|mins|minutes?)\s*(?:jog\s+)?(?:of\s+)?(?:recovery|rest|jog)"#,
                                       with: " ", options: .regularExpression)
            t = t.replacingOccurrences(of: #"(\d+)\s*(?:x|×)\s*(\d+(?:\.\d+)?)\s*(m|meters?|metres?|k|km|mi|miles?)?\b"#,
                                       with: " ", options: .regularExpression)
            workout = w
            lines.append("Workout: \(w.reps) × \(Fmt.distance(w.intervalDistance, units: units)) intervals")
        }
        if let w = workout {
            req.routeType = .loop
            // The workout's own numbers are its distances; don't read them again as the route's.
            t = t.replacingOccurrences(of: #"\brecovery\b"#, with: " ", options: .regularExpression)
            p.runStyle = w.kind == .hills ? .hills : .intervals
        }

        // Route type.
        if has(t, #"\bout\s*(and|&)\s*back\b|\bthere and back\b|\bturn\s*around\b"#) { req.routeType = .outAndBack }
        else if has(t, #"\bloops?\b|\bcircuit\b|\bround\s*trip\b|\blap\b"#) { req.routeType = .loop }
        else if has(t, #"\bpoint\s*to\s*point\b|\bone\s*way\b"#) { req.routeType = .pointToPoint }
        if let r = req.routeType { lines.append("Route: \(r.label)") }

        // Elevation, before distance (so "2000 feet" isn't read as a distance).
        let elevUnit = #"(feet|foot|ft|meters?|metres?|m)\b"#
        let climbWords = #"(?:of\s+)?(?:climbing|climb|elevation(?:\s+gain)?|gain|vert|vertical|ascent|elevation change)"#
        func parseElev(_ v: String, _ u: String) -> Double? {
            Fmt.parseElevation(v + " " + (u.hasPrefix("f") ? "ft" : "m"), units: units)
        }
        if let m = capture(t, #"(?:at most|under|less than|no more than|max(?:imum)?(?: of)?)\s+(\d+(?:\.\d+)?)\s*"# + elevUnit + #"\s*"# + climbWords) {
            p.maxGain = parseElev(m[0], m[1]); lines.append("Climbing ≤ \(Fmt.elevation(p.maxGain!, units: units))")
        } else if let m = capture(t, #"(?:at least|over|more than|min(?:imum)?(?: of)?)\s+(\d+(?:\.\d+)?)\s*"# + elevUnit + #"\s*"# + climbWords) {
            p.minGain = parseElev(m[0], m[1]); lines.append("Climbing ≥ \(Fmt.elevation(p.minGain!, units: units))")
        } else if let m = capture(t, #"(\d+(?:\.\d+)?)\s*"# + elevUnit + #"\s*"# + climbWords)
                    ?? capture(t, #"(\d+(?:\.\d+)?)\s*(feet|foot|ft)\b"#) {
            p.targetGain = parseElev(m[0], m[1]); lines.append("Climbing ≈ \(Fmt.elevation(p.targetGain!, units: units))")
        }
        t = t.replacingOccurrences(of: #"(\d+(?:\.\d+)?)\s*"# + elevUnit + #"\s*"# + climbWords, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(\d+(?:\.\d+)?)\s*(feet|foot|ft)\b"#, with: " ", options: .regularExpression)
        if has(t, #"\b(minimal|minimum|little|low|no|without much)\s+(elevation|climbing|climb|hills?|vert)\b|\bflat\b"#) {
            p.maxGain = nil
            p.targetGain = nil
            p.maxGradientPct = p.maxGradientPct ?? 5
            lines.append("Minimal climbing")
        }

        // Distance.
        let distUnit = #"(miles?|mi|kilometers?|kilometres?|km|k|meters?|metres?|m)\b"#
        func parseDist(_ v: String, _ u: String) -> Double? { Fmt.parseDistance(v + " " + u, units: units) }
        if has(t, #"\bhalf marathon\b"#) { p.targetDistance = 21_097 }
        else if has(t, #"\bmarathon\b"#) { p.targetDistance = 42_195 }
        if let m = capture(t, #"(?:at most|under|less than|no more than|max(?:imum)?(?: of)?|up to)\s+(\d+(?:\.\d+)?)\s*"# + distUnit) {
            p.maxDistance = parseDist(m[0], m[1])
        }
        if let m = capture(t, #"(?:at least|over|more than|min(?:imum)?(?: of)?)\s+(\d+(?:\.\d+)?)\s*"# + distUnit) {
            p.minDistance = parseDist(m[0], m[1])
        }
        if workout == nil, p.targetDistance == nil, p.maxDistance == nil, p.minDistance == nil,
           let m = capture(t, #"(\d+(?:\.\d+)?)\s*"# + distUnit) {
            p.targetDistance = parseDist(m[0], m[1])
        }
        if let d = p.targetDistance {
            let approx = has(t, #"\b(about|around|approximately|approx|roughly|~|ish)\b"#)
            lines.append("Distance \(approx ? "≈ " : "")\(Fmt.distance(d, units: units))")
            if approx { p.minDistance = d * 0.85; p.maxDistance = d * 1.15 }
        }
        if let d = p.maxDistance, p.targetDistance == nil { lines.append("Distance ≤ \(Fmt.distance(d, units: units))") }
        if let d = p.minDistance, p.targetDistance == nil { lines.append("Distance ≥ \(Fmt.distance(d, units: units))") }

        // Duration.
        if has(t, #"\bhalf (an )?hour\b"#) { p.targetDuration = 1800 }
        else if let m = capture(t, #"(\d+(?:\.\d+)?)\s*(hours?|hrs?|h|minutes?|mins?)\b"#) {
            let v = Double(m[0]) ?? 0
            p.targetDuration = m[1].hasPrefix("h") ? v * 3600 : v * 60
        }
        if let d = p.targetDuration { lines.append("Duration ≈ \(Fmt.duration(d))") }

        // Style.
        if workout != nil {
            // Style was set by the workout.
        } else if activity == .bike {
            let styles: [(String, BikeStyle)] = [
                (#"\bflow(y)?\b"#, .flow), (#"\benduro\b"#, .enduro), (#"\btechnical|\btech\b|\brocky\b|\bchunky\b"#, .technical),
                (#"\blong[\s-]*distance\b|\bepic\b|\ball[\s-]*day\b|\blong ride\b"#, .longDistance),
                (#"\bcross[\s-]*country\b|\bxc\b"#, .crossCountry), (#"\bfire\s*roads?\b"#, .fireRoad), (#"\bgravel\b"#, .gravel),
                (#"\bdescen(t|ding|ds?)\b|\bdownhill\b"#, .descending),
                (#"\bclimb(ing)?[\s-]*(focused|heavy)\b|\blots of climbing\b|\bhilly\b|\bclimbing ride\b"#, .climbing),
                (#"\bmixed\b"#, .mixed), (#"\b(easy|recreational|chill|family|beginner|casual|mellow|relaxed)\b"#, .easy),
            ]
            if let s = styles.first(where: { has(t, $0.0) })?.1 { p.bikeStyle = s; lines.append("Style: \(s.label)") }
        } else {
            let styles: [(String, RunStyle)] = [
                (#"\brecovery\b"#, .recovery), (#"\btempo\b"#, .tempo), (#"\bintervals?\b"#, .intervals),
                (#"\bhill\s*repeats?\b"#, .hills), (#"\blong run\b"#, .long), (#"\btrail\s*run(ning)?\b|\btrails?\b"#, .trail),
                (#"\broad\s*run(ning)?\b|\broads?\b|\bstreets?\b"#, .road), (#"\bmixed\b"#, .mixed),
                (#"\bcross[\s-]*country\b|\bxc\b"#, .crossCountry), (#"\bflat\b"#, .flat),
                (#"\bclimb(ing)?\b|\bhilly\b"#, .climbing), (#"\beasy\b"#, .easy),
            ]
            if let s = styles.first(where: { has(t, $0.0) })?.1 { p.runStyle = s; lines.append("Style: \(s.label)") }
        }

        // Terrain and difficulty.
        if has(t, #"\b(minimal|minimum|little|no|low|avoid(ing)?|without)\s+(pavement|paved|roads?|asphalt|streets?)\b|\bno roads?\b|\boff[\s-]*road\b"#) {
            p.maxPavementPct = 10; lines.append("Pavement ≤ 10%")
        }
        if has(t, #"\b(lots of|mostly|max(imum)?|all)\s+singletrack\b"#) { p.minSingletrackPct = 60; lines.append("Singletrack ≥ 60%") }
        if has(t, #"\b(no|avoid|without)\s+(hard|difficult|black|advanced)\b"#) { p.maxDifficulty = .intermediate; lines.append("No hard trails") }
        else if has(t, #"\bbeginner\b|\beasy trails?\b"#) { p.maxDifficulty = .easy; lines.append("Easy trails only") }
        if has(t, #"\bintermediate\b|\bblue\b"#) { p.preferredDifficulty = .intermediate; lines.append("Prefers intermediate trails") }
        else if has(t, #"\b(hard|difficult|advanced|expert|black)\b"#) && !has(t, #"\b(no|avoid|without)\s+(hard|difficult|black|advanced)\b"#) {
            p.preferredDifficulty = .hard; lines.append("Prefers hard trails")
        }
        if has(t, #"\b(repeat|reuse|repeating)\b(?! workout)"#) && !has(t, #"\bhill\s*repeats?\b"#) {
            p.avoidRepeats = false; lines.append("Repeating trails is fine")
        }
        if p.targetDistance == nil && p.minDistance == nil && p.maxDistance == nil && p.targetDuration == nil && workout == nil {
            let d = activity == .bike ? p.bikeStyle.defaultDistance : p.runStyle.defaultDistance
            lines.append("Distance: \(Fmt.distance(d, units: units)) (the default for this style)")
        }
        if workout == nil && req.routeType == nil { req.routeType = req.endPlace == nil ? .loop : .pointToPoint }
        req.prefs = p
        req.workout = workout
        req.interpretation = lines
        return req
    }

    // MARK: - Text helpers

    /// Lowercase, "15-mile" → "15 mile", "2,000" → "2000", number words → digits.
    static func normalize(_ s: String) -> String {
        var t = " " + s.lowercased() + " "
        t = t.replacingOccurrences(of: "’", with: "'")
        t = t.replacingOccurrences(of: #"(\d),(\d{3})"#, with: "$1$2", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(\d)-(?=[a-z])"#, with: "$1 ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<=[a-z])-(?=[a-z])"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\bhalf an hour\b"#, with: "30 minutes", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\ban hour and a half\b"#, with: "90 minutes", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\ban hour\b"#, with: "1 hour", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\bhalf a (mile|kilometer|km)\b"#, with: "0.5 $1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\ba (mile|kilometer)\b"#, with: "1 $1", options: .regularExpression)
        let words = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
                     "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"]
        for (i, w) in words.enumerated() {
            t = t.replacingOccurrences(of: "\\b\(w)\\b", with: String(i), options: .regularExpression)
        }
        for (w, v) in [("thirty", 30), ("forty", 40), ("fifty", 50), ("sixty", 60), ("ninety", 90)] {
            t = t.replacingOccurrences(of: "\\b\(w)\\b", with: String(v), options: .regularExpression)
        }
        t = t.replacingOccurrences(of: #"(\d+) and a half"#, with: "$1.5", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(\d)\s*(k)\b"#, with: "$1 km", options: .regularExpression)
        return t
    }

    static func isQuantity(_ s: String) -> Bool { s.range(of: #"^\s*\d"#, options: .regularExpression) != nil }

    private func has(_ t: String, _ pattern: String) -> Bool {
        t.range(of: pattern, options: [.regularExpression]) != nil
    }

    /// The capture groups of the first match (empty strings for groups that didn't take part).
    private func capture(_ t: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
        return (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: t).map { String(t[$0]) } ?? "" }
    }

    /// Finds "<number> <unit>" right before `suffix` (e.g. "2 mile warm up"), removes it, returns meters.
    private func takeDistance(_ t: inout String, before suffix: String, units: Units) -> Double? {
        let pattern = #"(\d+(?:\.\d+)?)\s*(miles?|mi|kilometers?|km|meters?|metres?|m)?\s*"# + suffix
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let r = Range(m.range, in: t), let v = Range(m.range(at: 1), in: t) else { return nil }
        let unit = Range(m.range(at: 2), in: t).map { String(t[$0]) } ?? ""
        let d = Fmt.parseDistance(String(t[v]) + " " + (unit.isEmpty ? (units == .metric ? "km" : "mi") : unit), units: units)
        let matched = String(t[r])
        // Keep the warm-up/cool-down words so "warm-up and cool-down" still reads as both.
        let keep = matched.replacingOccurrences(of: #"^\d+(?:\.\d+)?\s*(miles?|mi|kilometers?|km|meters?|metres?|m)?\s*"#,
                                                with: "", options: .regularExpression)
        t.replaceSubrange(r, with: " " + keep)
        return d
    }
}
