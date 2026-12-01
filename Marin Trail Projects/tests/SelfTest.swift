// End-to-end checks for edit mode, driven by synthetic mouse events.
// Run with: ./tests/run_selftest.sh
import AppKit
import MapKit

final class SelfTest {
    let window: NSWindow
    var vc: MapViewController { window.contentViewController as! MapViewController }
    var failures = 0

    init(window: NSWindow) { self.window = window }

    func check(_ ok: Bool, _ what: String) {
        print(ok ? "PASS" : "FAIL", what)
        if !ok { failures += 1 }
    }

    func after(_ seconds: Double, _ block: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: block)
    }

    func post(_ type: NSEvent.EventType, _ p: NSPoint, flags: NSEvent.ModifierFlags = []) {
        let w = vc.mapView.convert(p, to: nil)
        let e = NSEvent.mouseEvent(with: type, location: w, modifierFlags: flags,
                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil,
                                   eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        NSApp.postEvent(e, atStart: false)
    }

    func click(_ p: NSPoint) { post(.leftMouseDown, p); post(.leftMouseUp, p) }

    /// Window-targeted drag events that also carry movement deltas, like a physical trackpad.
    func dragEvents(from a: NSPoint, to b: NSPoint) {
        func send(_ type: NSEvent.EventType, _ p: NSPoint, delta: CGPoint = .zero) {
            let base = NSEvent.mouseEvent(with: type, location: vc.mapView.convert(p, to: nil), modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            let cg = base.cgEvent!
            cg.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.x))
            cg.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.y))
            NSApp.postEvent(NSEvent(cgEvent: cg)!, atStart: false)
        }
        send(.leftMouseDown, a)
        var last = a
        for i in 1...10 {
            let f = CGFloat(i) / 10
            let p = NSPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
            // Screen deltas: y grows downward on screen, upward in the (unflipped) map view.
            send(.leftMouseDragged, p, delta: CGPoint(x: p.x - last.x, y: -(p.y - last.y)))
            last = p
        }
        send(.leftMouseUp, b)
    }

    func screenPoint(_ c: CLLocationCoordinate2D) -> NSPoint { vc.mapView.convert(c, toPointTo: vc.mapView) }

    func run() {
        let store = vc.store
        guard let target = store.trails.first(where: {
            $0.trail.name == "Endor" && $0.trail.coordinates.count >= 6
        }) ?? store.trails.first(where: { $0.trail.cat == .singletrack && $0.trail.coordinates.count >= 6 }) else {
            print("FAIL no test trail"); exit(1)
        }
        let id = target.trail.id
        print("Testing on \(target.trail.name ?? "unnamed") (\(id)), \(target.trail.coordinates.count) points")
        vc.mapView.setVisibleMapRect(target.bounds.insetBy(dx: -target.bounds.width * 0.6, dy: -target.bounds.height * 0.6),
                                     animated: false)

        after(1.5) { [self] in
            vc.toggleEditMode(nil)
            check(vc.editMode, "edit mode turns on")
            // Click between vertex 1 and 2 (avoiding handles) to select the segment.
            let c = target.trail.coordinates
            let a = screenPoint(c[1]), b = screenPoint(c[2])
            let onLine = NSPoint(x: a.x * 0.3 + b.x * 0.7, y: a.y * 0.3 + b.y * 0.7)
            click(onLine)
            after(1.0) { [self] in
                check(vc.selectedID == id, "clicking a trail selects that segment (got \(String(describing: vc.selectedID)))")
                check(vc.handles.count == c.count * 2 - 1, "vertex + midpoint handles shown (\(vc.handles.count))")
                testVertexDrag(id)
            }
        }
    }

    func testVertexDrag(_ id: Int) {
        let before = vc.store.trail(id: id)!.trail.coordinates
        let rectBefore = vc.mapView.visibleMapRect
        let start = screenPoint(before[2])
        check(vc.handle(at: start)?.index == 2, "handle hit-test finds vertex 2")
        dragEvents(from: start, to: NSPoint(x: start.x + 40, y: start.y + 25))
        after(1.0) { [self] in
            let after = vc.store.trail(id: id)!.trail.coordinates
            let moved = MKMapPoint(after[2]).distance(to: MKMapPoint(before[2]))
            check(moved > 5, "dragging a vertex moves it (\(Int(moved)) m)")
            check(after.count == before.count, "vertex drag keeps point count")
            let r = vc.mapView.visibleMapRect
            check(abs(r.origin.x - rectBefore.origin.x) < 1 && abs(r.origin.y - rectBefore.origin.y) < 1,
                  "map does not pan while dragging a vertex")
            testMidpointDrag(id)
        }
    }

    func testMidpointDrag(_ id: Int) {
        let before = vc.store.trail(id: id)!.trail.coordinates
        guard let mid = vc.handles.first(where: { $0.kind == .midpoint && $0.index == 3 }) else {
            check(false, "midpoint handle exists"); return finish()
        }
        let start = screenPoint(mid.coordinate)
        dragEvents(from: start, to: NSPoint(x: start.x - 30, y: start.y + 30))
        after(1.0) { [self] in
            check(vc.store.trail(id: id)!.trail.coordinates.count == before.count + 1, "dragging a midpoint adds a point")
            testOptionClickDelete(id)
        }
    }

    func testOptionClickDelete(_ id: Int) {
        let before = vc.store.trail(id: id)!.trail.coordinates
        let p = screenPoint(before[1])
        post(.leftMouseDown, p, flags: .option); post(.leftMouseUp, p, flags: .option)
        after(1.0) { [self] in
            check(vc.store.trail(id: id)!.trail.coordinates.count == before.count - 1, "option-click removes a point")
            testScrollZoom()
        }
    }

    func testScrollZoom() {
        let before = vc.mapView.visibleMapRect.width
        let p = vc.mapView.convert(NSPoint(x: vc.mapView.bounds.midX, y: vc.mapView.bounds.midY), to: nil)
        let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 40, wheel2: 0, wheel3: 0)!
        cg.location = window.convertPoint(toScreen: p).flipped(screenHeight: NSScreen.screens[0].frame.height)
        if let e = NSEvent(cgEvent: cg) { vc.mapView.scrollWheel(with: e) }
        after(0.5) { [self] in
            let w = vc.mapView.visibleMapRect.width
            check(w < before * 0.95, "two-finger scroll up zooms in (\(Int(before)) → \(Int(w)))")
            testMultiSelect()
        }
    }

    func key(_ code: UInt16, _ chars: String) {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                 context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                 isARepeat: false, keyCode: code)!
        NSApp.postEvent(e, atStart: false)
    }

    func testMultiSelect() {
        guard let first = vc.selectedID else { check(false, "still selected"); return finish() }
        let store = vc.store
        let city = store.trails.filter { $0.trail.cat == .city }
        check(city.count > 100, "data has city trails (\(city.count))")
        check(city.allSatisfy { if case .city = $0.trail.style { true } else { false } } && city[0].trail.style.layer == .cityTrails,
              "city trails get their own style and layer")
        check(vc.hitTolerance == 14, "edit mode uses the larger click target")

        // Shift-click two more visible segments, picked where a click lands unambiguously on them.
        vc.mapView.setVisibleMapRect(store.trail(id: first)!.bounds.insetBy(dx: -3000, dy: -3000), animated: false)
        let rect = vc.mapView.visibleMapRect
        let perPixel = rect.width / vc.mapView.bounds.width
        var targets: [(Int, NSPoint)] = []
        for t in store.trails where t.trail.id != first && t.trail.style.layer != .walkways && t.mapPoints.count >= 3 {
            let mp = t.mapPoints[t.mapPoints.count / 2]
            guard rect.insetBy(dx: rect.width * 0.2, dy: rect.height * 0.2).contains(mp),
                  store.nearestTrail(to: mp, tolerance: vc.hitTolerance * perPixel, visible: { $0.layer != .walkways })?.trail.id == t.trail.id
            else { continue }
            targets.append((t.trail.id, screenPoint(mp.coordinate)))
            if targets.count == 2 { break }
        }
        guard targets.count == 2 else { check(false, "found two segments to shift-click"); return finish() }
        for (_, p) in targets { post(.leftMouseDown, p, flags: .shift); post(.leftMouseUp, p, flags: .shift) }
        after(1.0) { [self] in
            let ids = [first] + targets.map(\.0)
            check(vc.selectedIDs == ids, "shift-click adds segments to the selection (\(vc.selectedIDs))")
            check(vc.handles.isEmpty, "no vertex handles while several segments are selected")
            let count = store.trails.count
            key(51, "\u{7F}")
            after(0.5) { [self] in
                check(store.trails.count == count - 3 && ids.allSatisfy { store.trail(id: $0) == nil },
                      "Delete key removes all selected segments")
                check(vc.selectedIDs.isEmpty, "selection clears after deleting")
                _ = store.undo()
                check(store.trails.count == count && ids.allSatisfy { store.trail(id: $0) != nil },
                      "one undo restores every deleted segment")
                vc.selectSegment(first)
                testExtend()
            }
        }
    }

    /// A screen spot near `p` with no trail within 40 px, so a click there won't snap or select.
    func emptySpot(near p: NSPoint) -> NSPoint? {
        let perPixel = vc.mapView.visibleMapRect.width / vc.mapView.bounds.width
        let inside = vc.mapView.bounds.insetBy(dx: 80, dy: 80)
        for r in stride(from: 40.0, through: 500, by: 20) {
            for k in 0..<16 {
                let a = Double(k) * .pi / 8
                let q = NSPoint(x: p.x + r * cos(a), y: p.y + r * sin(a))
                guard inside.contains(q) else { continue }
                let mp = MKMapPoint(vc.mapView.convert(q, toCoordinateFrom: vc.mapView))
                if vc.store.nearestTrail(to: mp, tolerance: 40 * perPixel, visible: { _ in true }) == nil { return q }
            }
        }
        return nil
    }

    func meters(_ a: CLLocationCoordinate2D, _ p: NSPoint) -> Double {
        MKMapPoint(a).distance(to: MKMapPoint(vc.mapView.convert(p, toCoordinateFrom: vc.mapView)))
    }

    func testExtend() {
        guard let id = vc.selectedID else { check(false, "still selected"); return finish() }
        let store = vc.store
        let before = store.trail(id: id)!.trail.coordinates
        guard let p1 = emptySpot(near: screenPoint(before.last!)) else { check(false, "found an empty spot"); return finish() }
        guard let p2 = emptySpot(near: p1) else { check(false, "found a second empty spot"); return finish() }
        vc.beginExtend()
        check(vc.tool == .extend, "Extend turns on for the selected segment")
        let loaded = vc.mapView.overlays.compactMap { ($0 as? MKMultiPolyline)?.polylines.count }.reduce(0, +)
        check(loaded > 0 && loaded < store.trails.count, "zoomed in, only nearby trails are loaded (\(loaded) lines of \(store.trails.count * 2) max)")
        let overlaysBefore = Set(vc.mapView.overlays.map { ObjectIdentifier($0) })
        click(p1)
        after(0.6) { [self] in
            let c = store.trail(id: id)!.trail.coordinates
            let replaced = Set(vc.mapView.overlays.map { ObjectIdentifier($0) }).subtracting(overlaysBefore).count
            check(replaced <= 3, "adding a point redraws only the edited trail (\(replaced) overlays replaced)")
            check(c.count == before.count + 1, "Extend: a click adds a point (\(before.count) → \(c.count))")
            check(min(meters(c.first!, p1), meters(c.last!, p1)) < 2, "Extend: the new point is where the click was")
            click(p2)
            after(0.6) { [self] in
                check(store.trail(id: id)!.trail.coordinates.count == before.count + 2, "Extend: each click adds another point")
                vc.undoEdit(nil)
                check(store.trail(id: id)!.trail.coordinates.count == before.count + 1 && vc.tool == .extend,
                      "Extend: ⌘Z removes the last point and keeps extending")
                key(36, "\r")
                after(0.4) { [self] in
                    check(vc.tool == .none, "Return finishes extending")
                    vc.undoEdit(nil)
                    check(store.trail(id: id)!.trail.coordinates.count == before.count, "undo restores the original segment")
                    testNewTrail(snapTo: id)
                }
            }
        }
    }

    func testNewTrail(snapTo other: Int) {
        let store = vc.store
        let count = store.trails.count
        let center = NSPoint(x: vc.mapView.bounds.midX, y: vc.mapView.bounds.midY)
        guard let q1 = emptySpot(near: center), let q2 = emptySpot(near: q1) else {
            check(false, "found empty spots to draw on"); return finish()
        }
        // A point on another trail, between its vertices 1 and 2, to test snapping.
        let oc = store.trail(id: other)!.trail.coordinates
        let a = screenPoint(oc[1]), b = screenPoint(oc[2])
        let onTrail = NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        vc.beginNewTrail()
        check(vc.tool == .draw && vc.selectedIDs.isEmpty, "New Trail starts drawing with nothing selected")
        click(q1)
        after(0.6) { [self] in
            check(store.trails.count == count && vc.tool == .draw, "New Trail: the first click places a start point only")
            click(q2)
            after(0.6) { [self] in
                guard let id = vc.selectedID, let t = store.trail(id: id)?.trail else {
                    check(false, "New Trail: the second click creates the trail"); return finish()
                }
                check(store.trails.count == count + 1 && id < 0 && t.coordinates.count == 2,
                      "New Trail: the second click creates a 2-point trail with a user id")
                check(t.cat == .singletrack && t.legal && t.diff == .intermediate,
                      "New Trail: starts as bike-legal intermediate singletrack")
                check(meters(t.coordinates[0], q1) < 2 && meters(t.coordinates[1], q2) < 2,
                      "New Trail: points land where clicked")
                check(vc.tool == .extend, "New Trail: keeps adding points after the second click")
                click(onTrail)
                after(0.6) { [self] in
                    let c = store.trail(id: id)!.trail.coordinates
                    let snap = TrailStore.project(MKMapPoint(c.last!), onto: store.trail(id: other)!.mapPoints).distance
                        / MKMapPointsPerMeterAtLatitude(c.last!.latitude)
                    check(c.count == 3 && snap < 2, "New Trail: a click on another trail snaps onto it (\(String(format: "%.1f", snap)) m off)")
                    check(store.trail(id: other)!.trail.coordinates.count == oc.count, "snapping doesn't change the other trail")
                    key(36, "\r")
                    after(0.4) { [self] in
                        check(vc.tool == .none && vc.selectedID == id, "Return finishes the new trail and keeps it selected")
                        check(window.firstResponder is NSText, "the name field gets focus for the new trail")
                        window.makeFirstResponder(vc.mapView)
                        waitForClimb(id, tries: 20) { [self] in
                        check(store.trail(id: id)?.trail.up != nil, "a new trail gets its climbing computed in the background")
                        let reloaded = TrailStore()
                        check(reloaded.trail(id: id)?.trail.coordinates.count == 3, "the new trail is saved and survives relaunch")
                        vc.undoEdit(nil)
                        check(store.trail(id: id)?.trail.coordinates.count == 2, "undo removes the last added point")
                        vc.undoEdit(nil)
                        check(store.trail(id: id) == nil && store.trails.count == count, "undo removes the new trail")
                        vc.selectSegment(other)
                        testEditPanelOps()
                        }
                    }
                }
            }
        }
    }

    func waitForClimb(_ id: Int, tries: Int, then: @escaping () -> Void) {
        if tries == 0 || vc.store.trail(id: id)?.trail.up != nil { return then() }
        after(0.25) { [self] in waitForClimb(id, tries: tries - 1, then: then) }
    }

    func testClimbing() {
        let store = vc.store
        let missing = store.trails.filter { $0.trail.up == nil }.count
        check(missing < 10, "every trail has climbing data (\(missing) missing)")
        let ft = 3.28084
        if let hobo = store.trail(id: 550166001)?.trail {
            check(hobo.up! < hobo.down! && Double(hobo.down!) * ft > 300, "Hobo Camp descends (↑\(hobo.up!) m ↓\(hobo.down!) m)")
        }
        // Reversing a line swaps climbing and descent.
        let t = store.trails.max { ($0.trail.up ?? 0) < ($1.trail.up ?? 0) }!.trail
        let source = ElevationSource(cacheDir: TrailStore.cacheURL)
        let pts = stride(from: 0, to: t.pts.count - 1, by: 2).map { LatLon(lat: t.pts[$0], lon: t.pts[$0 + 1]) }
        if let f = elevationChange(pts, elev: source), let r = elevationChange(pts.reversed(), elev: source) {
            let slack = max(3, (f.up + f.down) * 0.02)   // samples fall at different spots from each end
            check(abs(f.up - r.down) < slack && abs(f.down - r.up) < slack && Int(f.up.rounded()) == t.up,
                  "reversing a trail swaps climb and descent (\(Int(f.up))/\(Int(f.down)) vs \(Int(r.up))/\(Int(r.down)))")
        } else { check(false, "elevation tiles load") }
        // Two pieces drawn in opposite directions still add up along the trail.
        func seg(_ id: Int, _ coords: [(Double, Double)], up: Int, down: Int) -> LoadedTrail {
            var tr = Trail(id: id, name: "x", cat: .singletrack, legal: true, diff: nil, diffSrc: nil, grade: nil,
                           surface: nil, len: 0, up: nil, down: nil, pts: [], edited: nil)
            tr.coordinates = coords.map { CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1) }
            tr.up = up; tr.down = down
            return LoadedTrail(tr)
        }
        let a = seg(-900, [(38.0, -122.60), (38.0, -122.59)], up: 10, down: 2)
        let b = seg(-901, [(38.0, -122.58), (38.0, -122.59)], up: 5, down: 20)   // drawn back toward a
        let c = TrailStore.climb([a, b])!
        check(c.gain == 30 && c.summary == "Elevation gain: 100 ft",
              "elevation gain chains segments drawn in opposite directions (\(c.summary))")
        for name in ["Dipsea Trail", "Old Railroad Grade", "Hobo Camp", "Endor", "Matt Davis Trail"] {
            if let t = store.trails.first(where: { $0.trail.name == name }) {
                print("INFO \(name): \(TrailStore.climb(store.segments(matching: t))?.summary ?? "-")")
            }
        }
    }

    func testEditPanelOps() {
        testClimbing()
        guard let id = vc.selectedID else { check(false, "still selected"); return finish() }
        let store = vc.store
        store.modify([id]) { $0.name = "Selftest Trail"; $0.legal = false; $0.diff = .hard; $0.diffSrc = "user" }
        let t = store.trail(id: id)!.trail
        check(t.name == "Selftest Trail" && !t.legal && t.diff == .hard, "rename / legality / rating edits apply")
        check(t.style == .singletrack(.hard, bikeLegal: false), "style follows edits (dotted black)")

        let total = store.trails.count
        let pts = store.trail(id: id)!.mapPoints
        let splitAt = MKMapPoint(x: (pts[2].x + pts[3].x) / 2, y: (pts[2].y + pts[3].y) / 2)
        guard let (a, b) = store.split(id, at: splitAt, tolerance: 5) else { check(false, "split works"); return finish() }
        check(store.trails.count == total + 1, "split creates a second segment")
        let ta = store.trail(id: a)!.trail, tb = store.trail(id: b)!.trail
        check(ta.coordinates.last!.latitude == tb.coordinates.first!.latitude, "split halves share the cut point")
        check(tb.name == "Selftest Trail" && b < 0, "new half keeps attributes and gets a user id")

        // Join them back, with b reversed to test orientation handling.
        store.modify([b]) { $0.coordinates = $0.coordinates.reversed() }
        let countA = store.trail(id: a)!.trail.coordinates.count, countB = store.trail(id: b)!.trail.coordinates.count
        let gap = store.join(a, b)
        check(gap != nil && gap! < 1, "join reconnects touching segments (gap \(gap ?? -1) m)")
        check(store.trails.count == total, "join removes the second segment")
        check(store.trail(id: a)!.trail.coordinates.count == countA + countB - 1, "joined segment has both halves minus the shared point")

        for _ in 0..<3 { _ = store.undo() }
        check(store.trails.count == total && store.trail(id: b) == nil, "undo x3 restores the pre-split state")

        let saved = try? Data(contentsOf: TrailStore.editsURL)
        check(saved != nil && String(data: saved!, encoding: .utf8)!.contains("Selftest Trail"), "edits are saved to disk")
        check((saved?.count ?? .max) < 200_000, "edits file holds only changes (\(saved?.count ?? -1) bytes)")

        // Permanence: a fresh store (as on relaunch) re-applies the edits on top of the downloaded data.
        let resplit = store.split(a, at: splitAt, tolerance: 5)!.1
        let resplitCount = store.trail(id: resplit)!.trail.coordinates.count
        let deletedID = store.trails.first { $0.trail.id > 0 && $0.trail.id != a }!.trail.id
        store.delete([deletedID])
        let reloaded = TrailStore()
        check(reloaded.trails.count == store.trails.count, "relaunch keeps the same number of segments")
        check(reloaded.trail(id: a)?.trail.name == "Selftest Trail", "relaunch keeps renames")
        check(reloaded.trail(id: a)?.trail.diff == .hard && reloaded.trail(id: a)?.trail.legal == false,
              "relaunch keeps rating and legality")
        check(reloaded.trail(id: resplit)?.trail.coordinates.count == resplitCount,
              "relaunch keeps split segments and their shape")
        check(reloaded.trail(id: deletedID) == nil, "relaunch keeps deletions")

        // Revert keeps a backup instead of destroying edits.
        let backup = reloaded.revertAll()
        check(backup != nil && FileManager.default.fileExists(atPath: backup!.path), "revert leaves a backup of the edits")
        check(TrailStore().trail(id: a)?.trail.name != "Selftest Trail", "after revert, original data is back")
        testRoutePlanner()
    }

    func finish() {
        // Snapshot the window (panels render; map tiles may not) for a visual check.
        if let path = ProcessInfo.processInfo.environment["MARINTRAIL_SNAPSHOT"] {
            vc.selectSegment(vc.selectedID)
            let v = window.contentView!
            if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
        }
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}

extension NSPoint {
    func flipped(screenHeight: CGFloat) -> CGPoint { CGPoint(x: x, y: screenHeight - y) }
}
