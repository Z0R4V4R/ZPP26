import AppKit
import MapKit

final class MapViewController: NSViewController, MKMapViewDelegate, NSGestureRecognizerDelegate, NSMenuItemValidation {
    let store = TrailStore()
    let mapView = TrailMapView()
    private let legend = LegendView()
    private let infoCard = TrailInfoCard()
    private let editPanel = EditPanel()
    private let editButton = NSButton(title: "Edit Trails", target: nil, action: nil)
    private let plannerButton = NSButton(title: "Route Planner", target: nil, action: nil)
    /// Route planning, saved routes and places (RoutePlanner.swift). Never edits trails.
    private(set) var planner: RoutePlannerController!
    private let controlsButton = NSButton(title: "", target: nil, action: nil)
    private let controlsPopover = NSPopover()
    private(set) var dragRecognizer: NSPanGestureRecognizer!

    private let previewLine = PreviewLineView()
    private var groups: [GroupKey: Group] = [:]
    private var overlayInfo: [ObjectIdentifier: (style: TrailStyle, casing: Bool)] = [:]
    private var cellLevel = 0
    /// The area whose trails are on the map. Moving past it, or zooming far, loads a new set.
    private var loadedRect = MKMapRect.null
    private var highlight: [MKPolyline] = []
    private var highlightIDs: Set<ObjectIdentifier> = []
    private var enabledLayers = Set(TrailLayer.allCases.filter(\.defaultOn))
    /// Legend's "Color by": trail type, or bike / foot access (with per-class filters).
    private(set) var colorMode = TrailColorMode.type
    private var enabledAccess = Set(AccessLevel.allCases)

    // Edit mode
    enum Tool { case none, split, join, extend, draw }
    private(set) var editMode = false
    private(set) var tool = Tool.none
    /// Selected segments in click order. Shift-click adds or removes segments.
    private(set) var selectedIDs: [Int] = []
    /// The selected segment when exactly one is selected; only then can it be reshaped, split or joined.
    var selectedID: Int? { selectedIDs.count == 1 ? selectedIDs[0] : nil }
    private var keyMonitor: Any?
    private(set) var handles: [VertexAnnotation] = []
    private var drag: (id: Int, index: Int, coords: [CLLocationCoordinate2D], handle: VertexAnnotation)?
    /// Extend: which end gets new points (decided by the first click). Nil until then.
    private var extendAtStart: Bool?
    /// New Trail: the first point, before there are two points to make a segment.
    private var pendingStart: VertexAnnotation?
    /// The trail being drawn with New Trail, while points are still being added.
    private var drawingID: Int?
    /// Where the pointer is while adding points, for the dashed preview line.
    private var cursorPoint: NSPoint?

    /// Mt. Tam / southern Marin, where most of the riding is.
    private static let initialRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 37.935, longitude: -122.58),
        span: MKCoordinateSpan(latitudeDelta: 0.16, longitudeDelta: 0.2))

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 860))

        mapView.delegate = self
        mapView.preferredConfiguration = MKStandardMapConfiguration(emphasisStyle: .muted)
        mapView.showsCompass = true
        mapView.showsZoomControls = true
        mapView.showsScale = true
        mapView.setRegion(Self.initialRegion, animated: false)
        mapView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mapView)
        previewLine.mapView = mapView
        previewLine.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(previewLine)

        let clickRecognizer = NSClickGestureRecognizer(target: self, action: #selector(mapClicked(_:)))
        clickRecognizer.delaysPrimaryMouseButtonEvents = false
        mapView.addGestureRecognizer(clickRecognizer)

        // Drags that start on a vertex handle reshape the trail; all other drags pan the map.
        dragRecognizer = NSPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        dragRecognizer.delegate = self
        dragRecognizer.delaysPrimaryMouseButtonEvents = true
        mapView.addGestureRecognizer(dragRecognizer)
        mapView.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited,
                                                                      .activeInKeyWindow, .inVisibleRect],
                                               owner: self))

        let mapType = NSSegmentedControl(labels: ["Map", "Satellite", "Hybrid"],
                                         trackingMode: .selectOne,
                                         target: self, action: #selector(mapTypeChanged(_:)))
        mapType.selectedSegment = 0

        editButton.setButtonType(.pushOnPushOff)
        editButton.bezelStyle = .rounded
        editButton.target = self
        editButton.action = #selector(toggleEditMode(_:))
        controlsButton.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: "Controls")
        controlsButton.bezelStyle = .rounded
        controlsButton.toolTip = "Mouse and keyboard controls"
        controlsButton.target = self
        controlsButton.action = #selector(showControls(_:))
        controlsButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controlsButton)

        plannerButton.setButtonType(.pushOnPushOff)
        plannerButton.bezelStyle = .rounded
        plannerButton.target = self
        plannerButton.action = #selector(toggleRoutePlanner(_:))
        plannerButton.toolTip = "Plan rides and runs on the trail network (⌘R). Never changes trails."
        let topBar = NSStackView(views: [mapType, editButton, plannerButton])
        topBar.spacing = 12
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)

        legend.enabledLayers = enabledLayers
        legend.onToggle = { [weak self] layer, on in self?.setLayer(layer, enabled: on) }
        legend.onColorMode = { [weak self] mode in self?.setColorMode(mode) }
        legend.onAccessToggle = { [weak self] level, on in
            guard let self else { return }
            if on { enabledAccess.insert(level) } else { enabledAccess.remove(level) }
            legend.enabledAccess = enabledAccess
            syncOverlays()
        }
        legend.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(legend)

        infoCard.onClose = { [weak self] in self?.clearSelection() }
        infoCard.isHidden = true
        infoCard.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(infoCard)

        configureEditPanel()
        editPanel.isHidden = true
        editPanel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(editPanel)

        planner = RoutePlannerController(vc: self)
        for v in [planner.panel, planner.profilePanel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        mapView.contextMenuProvider = { [weak self] p in
            guard let self, !editMode else { return nil }
            return planner.contextMenu(at: p)
        }

        let attribution = NSTextField(labelWithString: "Trails: " + store.sourceNote)
        attribution.font = .systemFont(ofSize: 10)
        attribution.textColor = .secondaryLabelColor
        attribution.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(attribution)

        NSLayoutConstraint.activate([
            mapView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mapView.topAnchor.constraint(equalTo: view.topAnchor),
            mapView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            previewLine.leadingAnchor.constraint(equalTo: mapView.leadingAnchor),
            previewLine.trailingAnchor.constraint(equalTo: mapView.trailingAnchor),
            previewLine.topAnchor.constraint(equalTo: mapView.topAnchor),
            previewLine.bottomAnchor.constraint(equalTo: mapView.bottomAnchor),

            legend.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            legend.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            legend.widthAnchor.constraint(greaterThanOrEqualToConstant: 330),

            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topBar.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),

            infoCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            infoCard.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -36),
            infoCard.widthAnchor.constraint(equalToConstant: 300),

            editPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            controlsButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            controlsButton.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),

            editPanel.topAnchor.constraint(equalTo: controlsButton.bottomAnchor, constant: 10),
            editPanel.widthAnchor.constraint(equalToConstant: 260),

            attribution.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -110),
            attribution.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),

            planner.panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            planner.panel.topAnchor.constraint(equalTo: controlsButton.bottomAnchor, constant: 10),
            planner.panel.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -30),
            planner.profilePanel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            planner.profilePanel.trailingAnchor.constraint(equalTo: planner.panel.leadingAnchor, constant: -10),
            planner.profilePanel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -30),
        ])
        // The sidebar fills the height when there's room, and scrolls.
        let fill = planner.panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -30)
        fill.priority = .defaultHigh
        fill.isActive = true

        syncOverlays()
        store.onElevationUpdate = { [weak self] in self?.climbingUpdated() }

        // Delete / forward-delete removes the selected segments; Return finishes Extend or New Trail.
        // Both are skipped while a text field is being edited.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, editMode, event.window === view.window,
                  !(view.window?.firstResponder is NSText) else { return event }
            if [36, 76].contains(event.keyCode), isAddingPoints {
                finishTool()
                return nil
            }
            guard !selectedIDs.isEmpty, [51, 117].contains(event.keyCode) else { return event }
            deleteSelected()
            return nil
        }
    }

    // MARK: - Overlays
    //
    // Trails are drawn per grid cell and style, and only cells near the screen are on the map.
    // An overlay stays on the map until its trails change, so panning adds only the new cells and an
    // edit redraws only the cells it touched. In edit mode the selected segments get overlays of their
    // own, so adding a point redraws one trail instead of a whole cell.

    private enum Bucket: Hashable, Comparable {
        case cell(x: Int, y: Int)
        case pinned(Int)
        var isPinned: Bool { if case .pinned = self { true } else { false } }
    }
    private struct GroupKey: Hashable { let style: TrailStyle; let bucket: Bucket }
    private struct Group { let members: [ObjectIdentifier]; let line: MKMultiPolyline; let casing: MKMultiPolyline? }
    private static let styleRank = Dictionary(uniqueKeysWithValues: TrailStyle.drawOrder.enumerated().map { ($1, $0) })

    private func cellSize(_ level: Int) -> Double { MKMapSize.world.width / Double(1 << level) }

    /// A cell size between one and four screen widths keeps a handful of cells loaded at any zoom.
    private func fitsLevel(_ level: Int, _ width: Double) -> Bool {
        let size = cellSize(level)
        return (size >= width || level == 24) && size <= width * 4
    }

    private var needsReload: Bool {
        let v = mapView.visibleMapRect
        return !loadedRect.contains(v) || !fitsLevel(cellLevel, v.width)
    }

    /// Works out which trail overlays belong on the map (cells within half a screen of the view, plus
    /// the selected segments) and reuses every overlay whose trails haven't changed.
    private func syncOverlays() {
        let visible = mapView.visibleMapRect
        guard !visible.isNull, visible.width > 0 else { return }
        if !fitsLevel(cellLevel, visible.width) {
            cellLevel = max(0, min(24, Int(log2(MKMapSize.world.width / visible.width))))
        }
        let size = cellSize(cellLevel)
        loadedRect = visible.insetBy(dx: -visible.width / 2, dy: -visible.height / 2)
        let pinned = editMode ? Set(selectedIDs) : []

        func bucket(_ t: LoadedTrail) -> Bucket {
            pinned.contains(t.trail.id) ? .pinned(t.trail.id)
                : .cell(x: Int(t.bounds.midX / size), y: Int(t.bounds.midY / size))
        }
        let shown = store.trails.filter { enabledLayers.contains($0.trail.style.layer) && accessShown($0.trail) }
        // A cell is needed if any of its trails reaches the loaded area (long trails can start far away).
        var needed = Set(pinned.map(Bucket.pinned))
        for t in shown where t.bounds.intersects(loadedRect) { needed.insert(bucket(t)) }
        var byKey: [GroupKey: [LoadedTrail]] = [:]
        for t in shown {
            let b = bucket(t)
            if needed.contains(b) { byKey[GroupKey(style: displayStyle(t.trail), bucket: b), default: []].append(t) }
        }

        var next: [GroupKey: Group] = [:]
        for (key, trails) in byKey {
            let members = trails.map { ObjectIdentifier($0.polyline) }
            if let old = groups[key], old.members == members {
                next[key] = old
            } else {
                let lines = trails.map(\.polyline)
                next[key] = Group(members: members, line: MKMultiPolyline(lines),
                                  casing: key.style.hasCasing ? MKMultiPolyline(lines) : nil)
            }
        }
        groups = next
        overlayInfo = [:]
        for (key, g) in groups {
            overlayInfo[ObjectIdentifier(g.line)] = (key.style, false)
            if let c = g.casing { overlayInfo[ObjectIdentifier(c)] = (key.style, true) }
        }
        applyOverlays()
    }

    /// Puts the wanted overlays on the map in draw order, adding and removing only the ones that changed:
    /// selection highlight, casings, colored lines, then the selected segments on top.
    private func applyOverlays() {
        func rank(_ k: GroupKey) -> (Int, Int) { (k.bucket.isPinned ? 1 : 0, Self.styleRank[k.style] ?? 0) }
        let keys = groups.keys.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : $0.bucket < $1.bucket }
        var desired: [MKOverlay] = highlight
        for pinnedPass in [false, true] {
            let part = keys.filter { $0.bucket.isPinned == pinnedPass }
            desired += part.compactMap { groups[$0]!.casing }
            desired += part.map { groups[$0]!.line }
        }
        let wanted = Set(desired.map { ObjectIdentifier($0) })
        let current = mapView.overlays(in: .aboveRoads)
        let stale = current.filter { !wanted.contains(ObjectIdentifier($0)) }
        if !stale.isEmpty { mapView.removeOverlays(stale) }
        let present = Set(current.map { ObjectIdentifier($0) }).subtracting(stale.map { ObjectIdentifier($0) })
        for (i, o) in desired.enumerated() where !present.contains(ObjectIdentifier(o)) {
            mapView.insertOverlay(o, at: i, level: .aboveRoads)
        }
    }

    /// The style a trail is drawn in: its own, or its access class in the access views.
    private func displayStyle(_ t: Trail) -> TrailStyle {
        switch colorMode {
        case .type: return t.style
        case .bikeAccess: let a = t.bikeAccess; return .access(a.level, byUser: a.byUser)
        case .footAccess: let a = t.footAccess; return .access(a.level, byUser: a.byUser)
        }
    }

    private func accessShown(_ t: Trail) -> Bool {
        switch colorMode {
        case .type: return true
        case .bikeAccess: return enabledAccess.contains(t.bikeAccess.level)
        case .footAccess: return enabledAccess.contains(t.footAccess.level)
        }
    }

    func setColorMode(_ mode: TrailColorMode) {
        colorMode = mode
        legend.colorMode = mode
        syncOverlays()
    }

    private func setLayer(_ layer: TrailLayer, enabled: Bool) {
        if enabled { enabledLayers.insert(layer) } else { enabledLayers.remove(layer) }
        if let selected = infoCard.trail, !enabledLayers.contains(selected.trail.style.layer) { clearSelection() }
        syncOverlays()
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        previewLine.needsDisplay = true
        if needsReload { syncOverlays() }
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        if needsReload { syncOverlays() }
        updateHandles()
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let r = planner.renderer(for: overlay) { return r }
        let id = ObjectIdentifier(overlay)
        if let line = overlay as? MKPolyline, highlightIDs.contains(id) {
            let r = MKPolylineRenderer(polyline: line)
            r.strokeColor = (editMode ? NSColor.systemOrange : NSColor.systemYellow).withAlphaComponent(0.85)
            r.lineWidth = 9
            r.lineCap = .round
            r.lineJoin = .round
            return r
        }
        guard let multi = overlay as? MKMultiPolyline, let info = overlayInfo[id] else {
            return MKOverlayRenderer(overlay: overlay)
        }
        let r = MKMultiPolylineRenderer(multiPolyline: multi)
        r.lineCap = .round
        r.lineJoin = .round
        if info.casing {
            r.strokeColor = NSColor.white.withAlphaComponent(0.75)
            r.lineWidth = info.style.lineWidth + 2
        } else {
            r.strokeColor = info.style.color
            r.lineWidth = info.style.lineWidth
            r.lineDashPattern = info.style.dashPattern
        }
        return r
    }

    // MARK: - Clicks

    private var pointsPerPixel: Double { mapView.visibleMapRect.width / mapView.bounds.width }

    private func mapPoint(at point: NSPoint) -> MKMapPoint {
        MKMapPoint(mapView.convert(point, toCoordinateFrom: mapView))
    }

    /// Click slop around a trail line, in screen points. Edit mode is more forgiving.
    var hitTolerance: Double { editMode ? 14 : 8 }

    private func trailHit(at point: NSPoint, excluding: Int? = nil) -> LoadedTrail? {
        store.nearestTrail(to: mapPoint(at: point), tolerance: hitTolerance * pointsPerPixel, excluding: excluding) {
            [enabledLayers] in enabledLayers.contains($0.layer)
        }
    }

    @objc private func mapClicked(_ gesture: NSClickGestureRecognizer) {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        handleClick(at: gesture.location(in: mapView), option: flags.contains(.option), shift: flags.contains(.shift))
    }

    func handleClick(at point: NSPoint, option: Bool = false, shift: Bool = false) {
        // Take focus from the name field (committing any rename) so the Delete key reaches the map.
        view.window?.makeFirstResponder(mapView)
        if planner.isActive { return planner.handleClick(at: point, option: option) }
        guard editMode else {
            if let pin = planner.place(at: point) { return planner.showPlaceMenu(pin, at: point) }
            if let hit = trailHit(at: point) { selectGroup(hit) } else { clearSelection() }
            return
        }
        if option, let handle = handle(at: point), handle.kind != .midpoint {
            deleteVertex(handle)
            return
        }
        switch tool {
        case .split: finishSplit(at: point)
        case .join: finishJoin(at: point)
        case .extend: extendSelected(to: point)
        case .draw: drawPoint(at: point)
        case .none:
            if shift {
                if let hit = trailHit(at: point) { toggleSelection(hit.trail.id) }
            } else if let hit = trailHit(at: point) { selectSegment(hit.trail.id) }
            else if handle(at: point) == nil { selectSegment(nil) }
        }
    }

    // MARK: - View-mode selection

    private func selectGroup(_ trail: LoadedTrail) {
        let segments = store.segments(matching: trail)
        setHighlight(segments)
        infoCard.show(trail, segments: segments)
    }

    /// The highlight goes beneath the trail lines so the trail's own color stays visible.
    private func setHighlight(_ trails: [LoadedTrail], resync: Bool = false) {
        highlight = trails.map(\.polyline)
        highlightIDs = Set(highlight.map { ObjectIdentifier($0) })
        if resync { syncOverlays() } else { applyOverlays() }
    }

    private func clearSelection() {
        setHighlight([])
        infoCard.trail = nil
        infoCard.isHidden = true
        if editMode { selectSegment(nil) }
    }

    @objc private func showControls(_ sender: NSButton) {
        if controlsPopover.isShown { controlsPopover.close(); return }
        controlsPopover.contentViewController = controlsPopover.contentViewController ?? ControlsViewController()
        controlsPopover.behavior = .transient
        controlsPopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    @objc private func mapTypeChanged(_ sender: NSSegmentedControl) {
        switch sender.selectedSegment {
        case 1: mapView.preferredConfiguration = MKImageryMapConfiguration()
        case 2: mapView.preferredConfiguration = MKHybridMapConfiguration()
        default: mapView.preferredConfiguration = MKStandardMapConfiguration(emphasisStyle: .muted)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if planner.isActive { return planner.cancel() }
        if tool != .none { setTool(.none) } else { clearSelection() }
    }

    // MARK: - Edit mode

    @objc func toggleEditMode(_ sender: Any?) {
        if !editMode && planner.isActive { toggleRoutePlanner(nil) }
        editMode.toggle()
        editButton.state = editMode ? .on : .off
        editButton.title = editMode ? "Done Editing" : "Edit Trails"
        editPanel.isHidden = !editMode
        setTool(.none)
        infoCard.trail = nil
        infoCard.isHidden = true
        setHighlight([])
        selectSegment(nil)
    }

    /// Route planning and trail editing are separate modes, so planning can't change a trail by accident.
    @objc func toggleRoutePlanner(_ sender: Any?) {
        if editMode { toggleEditMode(nil) }
        let on = !planner.isActive
        infoCard.trail = nil
        infoCard.isHidden = true
        setHighlight([])
        planner.setActive(on)
        plannerButton.state = on ? .on : .off
        plannerButton.title = on ? "Done Planning" : "Route Planner"
    }

    /// The straight dashed preview while dragging a route point (screen-space, like the edit previews).
    func showDragPreview(_ coords: [CLLocationCoordinate2D]) {
        previewLine.dashed = true
        previewLine.coordinates = coords
    }

    private func configureEditPanel() {
        editPanel.onRename = { [weak self] name, wholeTrail in
            guard let self, !selectedIDs.isEmpty else { return }
            var ids = selectedIDs
            if wholeTrail, let id = selectedID, let t = store.trail(id: id) { ids = store.segments(matching: t).map(\.trail.id) }
            store.modify(ids) { $0.name = name }
            didEdit()
        }
        editPanel.onCategory = { [weak self] cat in
            self?.editSelected {
                $0.cat = cat
                if cat == .walkway { $0.legal = false }
                if cat == .pavedBike { $0.legal = true }
                if cat == .singletrack && $0.diff == nil { $0.diff = .intermediate; $0.diffSrc = "default" }
            }
        }
        editPanel.onDifficulty = { [weak self] diff in
            self?.editSelected { $0.diff = diff; $0.diffSrc = "user" }
        }
        editPanel.onLegal = { [weak self] legal in self?.editSelected { $0.legal = legal; $0.legalSrc = "user" } }
        editPanel.onClosed = { [weak self] closed in self?.editSelected { $0.closed = closed ? true : nil } }
        editPanel.onSplit = { [weak self] in self?.setTool(.split) }
        editPanel.onJoin = { [weak self] in self?.setTool(.join) }
        editPanel.onExtend = { [weak self] in
            guard let self else { return }
            if tool == .extend && drawingID == nil { finishTool() } else { beginExtend() }
        }
        editPanel.onNewTrail = { [weak self] in
            guard let self else { return }
            if tool == .draw || drawingID != nil { finishTool() } else { beginNewTrail() }
        }
        editPanel.onDelete = { [weak self] in self?.deleteSelected() }
    }

    func deleteSelected() {
        guard !selectedIDs.isEmpty else { return }
        store.delete(Set(selectedIDs))
        selectedIDs = []
        didEdit()
    }

    private func editSelected(_ change: (inout Trail) -> Void) {
        guard !selectedIDs.isEmpty else { return }
        store.modify(selectedIDs, change)
        didEdit()
    }

    /// `keepTool` keeps Extend going after each added point (and after undoing one).
    private func didEdit(keepTool: Bool = false) {
        selectedIDs = selectedIDs.filter { store.trail(id: $0) != nil }
        showSelection(keepTool: keepTool)
        planner?.trailsChanged()
    }

    func selectSegment(_ id: Int?) {
        selectedIDs = id.map { [$0] } ?? []
        showSelection()
    }

    /// Adds a segment to the selection, or removes it if it's already selected.
    func toggleSelection(_ id: Int) {
        if let i = selectedIDs.firstIndex(of: id) { selectedIDs.remove(at: i) } else { selectedIDs.append(id) }
        showSelection()
    }

    /// Highlights the selection and updates the panel. A single segment also gets its vertex handles.
    private func showSelection(keepTool: Bool = false) {
        setTool(keepTool ? tool : .none)
        let selected = selectedIDs.compactMap { store.trail(id: $0) }
        // Resync: the selected segments move into overlays of their own.
        setHighlight(selected, resync: true)
        updateHandles()
        if selected.count == 1, let t = selected.first {
            editPanel.show([t.trail], sameNameCount: store.segments(matching: t).count - 1)
        } else {
            editPanel.show(selected.map(\.trail))
        }
        editPanel.setClimb(selected.count == 1 ? TrailStore.climb(selected) : nil, single: selected.count == 1)
    }

    /// Background climbing numbers arrived: refresh whatever is showing them.
    private func climbingUpdated() {
        if let id = selectedID, let t = store.trail(id: id) { editPanel.setClimb(TrailStore.climb([t]), single: true) }
        if !infoCard.isHidden, let shown = infoCard.trail, let t = store.trail(id: shown.trail.id) {
            infoCard.show(t, segments: store.segments(matching: t))
        }
    }

    /// Shows dots for the selected segment's points, only those within half a screen of the view.
    /// Existing dots are reused (MapKit annotation views are slow to make), so adding a point adds
    /// only its own dots.
    private func updateHandles() {
        guard drag == nil else { return }
        guard editMode, let id = selectedID, let t = store.trail(id: id) else {
            mapView.removeAnnotations(handles)
            handles = []
            return
        }
        let v = mapView.visibleMapRect
        let area = v.insetBy(dx: -v.width / 2, dy: -v.height / 2)
        let coords = t.trail.coordinates, pts = t.mapPoints, last = pts.count - 1
        var wanted: [(CLLocationCoordinate2D, VertexAnnotation.Kind, Int)] = []
        for i in 0...last where area.contains(pts[i]) {
            wanted.append((coords[i], i == 0 || i == last ? .endpoint : .vertex, i))
        }
        for i in 0..<last {
            let mid = MKMapPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            if area.contains(mid) { wanted.append((mid.coordinate, .midpoint, i)) }
        }

        struct Key: Hashable { let kind: VertexAnnotation.Kind; let lat: Double; let lon: Double }
        var pool: [Key: [VertexAnnotation]] = [:]
        for h in handles {
            pool[Key(kind: h.kind, lat: h.coordinate.latitude, lon: h.coordinate.longitude), default: []].append(h)
        }
        var next: [VertexAnnotation] = [], added: [VertexAnnotation] = []
        for (c, kind, i) in wanted {
            if let h = pool[Key(kind: kind, lat: c.latitude, lon: c.longitude)]?.popLast() {
                h.index = i
                next.append(h)
            } else {
                let h = VertexAnnotation(c, kind: kind, index: i)
                next.append(h)
                added.append(h)
            }
        }
        mapView.removeAnnotations(pool.values.flatMap { $0 })
        mapView.addAnnotations(added)
        handles = next
    }

    private func setTool(_ new: Tool) {
        let wasExtending = tool == .extend
        tool = new == .draw || selectedID != nil ? new : .none
        if tool != .extend { extendAtStart = nil }
        if tool != .draw, let p = pendingStart {
            mapView.removeAnnotation(p)
            pendingStart = nil
        }
        switch tool {
        case .split: editPanel.setHint("Click a point on the orange segment to split it there. Esc cancels.")
        case .join: editPanel.setHint("Click another segment to join it to this one. Esc cancels.")
        case .extend: editPanel.setHint(EditPanel.extendHint)
        case .draw: editPanel.setHint(EditPanel.drawHint)
        case .none: if selectedID != nil { editPanel.setHint(EditPanel.defaultHint) }
                    else if selectedIDs.count > 1 { editPanel.setHint(EditPanel.multiHint) }
                    else { editPanel.setHint(EditPanel.emptyHint) }
        }
        if wasExtending && tool != .extend { finishedDrawing() }
        editPanel.setToolState(extending: tool == .extend, drawing: tool == .draw || drawingID != nil)
        updateRubberBand()
    }

    // MARK: - Adding points (Extend and New Trail)

    var isAddingPoints: Bool { tool == .extend || tool == .draw }

    func beginExtend() { setTool(.extend) }

    func beginNewTrail() {
        selectSegment(nil)
        setTool(.draw)
    }

    /// Ends Extend or New Trail, keeping every point added so far.
    func finishTool() { setTool(.none) }

    /// The map spot for a click while adding points. Clicks on another trail snap onto it so the
    /// two connect. Returns the name of the trail it snapped to, if any.
    private func placement(at point: NSPoint, excluding: Int?) -> (CLLocationCoordinate2D, snappedTo: String?) {
        let mp = mapPoint(at: point)
        if let hit = trailHit(at: point, excluding: excluding) {
            return (TrailStore.project(mp, onto: hit.mapPoints).point.coordinate, hit.trail.name ?? "an unnamed trail")
        }
        return (mp.coordinate, nil)
    }

    /// Whether a point at `p` would go on the start of the trail rather than its end.
    private func extendsStart(_ t: LoadedTrail, toward p: MKMapPoint) -> Bool {
        extendAtStart ?? (p.distance(to: t.mapPoints.first!) < p.distance(to: t.mapPoints.last!))
    }

    private func extendSelected(to point: NSPoint) {
        guard let id = selectedID, let t = store.trail(id: id) else { return setTool(.none) }
        let (c, snappedTo) = placement(at: point, excluding: id)
        let p = MKMapPoint(c)
        let atStart = extendsStart(t, toward: p)
        // A double-click lands twice on the same spot; add the point once.
        guard p.distance(to: atStart ? t.mapPoints.first! : t.mapPoints.last!) >= 1 else { return }
        extendAtStart = atStart
        var coords = t.trail.coordinates
        if atStart { coords.insert(c, at: 0) } else { coords.append(c) }
        store.setCoordinates(id, coords)
        didEdit(keepTool: true)
        if let snappedTo {
            editPanel.setHint("Connected to \(snappedTo). Keep clicking to add points, or press Return when done.")
        }
    }

    private func drawPoint(at point: NSPoint) {
        let (c, snappedTo) = placement(at: point, excluding: nil)
        guard let start = pendingStart else {
            let h = VertexAnnotation(c, kind: .endpoint, index: 0)
            pendingStart = h
            mapView.addAnnotation(h)
            editPanel.setHint((snappedTo.map { "Starts on \($0). " } ?? "")
                              + "Now click the next point. Esc cancels.")
            updateRubberBand()
            return
        }
        guard MKMapPoint(c).distance(to: MKMapPoint(start.coordinate)) >= 1 else { return }
        mapView.removeAnnotation(start)
        pendingStart = nil
        let id = store.create([start.coordinate, c])
        drawingID = id
        selectedIDs = [id]
        tool = .extend
        extendAtStart = false
        didEdit(keepTool: true)
    }

    /// After New Trail: point the user at the name field so the trail gets a name.
    private func finishedDrawing() {
        guard let id = drawingID else { return }
        drawingID = nil
        guard editMode, selectedID == id, let t = store.trail(id: id) else { return }
        editPanel.setHint(String(format: "New trail added (%.2f mi). Name it, then set its type, difficulty and bike access.",
                                 Double(t.trail.len) / 1609.34))
        if t.trail.name == nil { editPanel.focusName() }
    }

    override func mouseMoved(with event: NSEvent) {
        if planner.isActive { planner.mouseMoved(mapView.convert(event.locationInWindow, from: nil)) }
        guard isAddingPoints else { return }
        cursorPoint = mapView.convert(event.locationInWindow, from: nil)
        updateRubberBand()
    }

    override func mouseExited(with event: NSEvent) {
        planner.mouseMoved(nil)
        cursorPoint = nil
        updateRubberBand()
    }

    /// Previews the next point: a dashed line from the trail end to where a click would land.
    private func updateRubberBand() {
        guard drag == nil else { return }
        previewLine.dashed = true
        previewLine.coordinates = []
        guard isAddingPoints, let cursor = cursorPoint else { return }
        let target = placement(at: cursor, excluding: tool == .extend ? selectedID : nil).0
        let anchor: CLLocationCoordinate2D
        if tool == .draw {
            guard let start = pendingStart else { return }
            anchor = start.coordinate
        } else {
            guard let id = selectedID, let t = store.trail(id: id) else { return }
            let coords = t.trail.coordinates
            anchor = extendsStart(t, toward: MKMapPoint(target)) ? coords.first! : coords.last!
        }
        previewLine.coordinates = [anchor, target]
    }

    private func finishSplit(at point: NSPoint) {
        guard let id = selectedID,
              let (first, _) = store.split(id, at: mapPoint(at: point), tolerance: hitTolerance * pointsPerPixel) else {
            editPanel.setHint("Click directly on the orange segment, away from its ends. Esc cancels.")
            return
        }
        selectedIDs = [first]
        didEdit()
        editPanel.setHint("Split into two segments. Click either one to edit it.")
    }

    private func finishJoin(at point: NSPoint) {
        guard let id = selectedID else { return }
        guard let other = trailHit(at: point, excluding: id) else {
            editPanel.setHint("Click another trail segment to join. Esc cancels.")
            return
        }
        guard let gap = store.join(id, other.trail.id) else {
            editPanel.setHint("Those segments are more than 500 m apart — move one closer first.")
            return
        }
        didEdit()
        if gap >= 1 {
            editPanel.setHint("Joined. A \(Int(gap.rounded())) m gap was bridged with a straight line.")
        } else {
            editPanel.setHint("Joined.")
        }
    }

    // MARK: - Vertex handles

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        if let v = planner.view(for: annotation, in: mapView) { return v }
        guard let vertex = annotation as? VertexAnnotation else { return nil }
        let reuse = "\(vertex.kind)"
        let view = mapView.dequeueReusableAnnotationView(withIdentifier: reuse)
            ?? HandleView(annotation: vertex, reuseIdentifier: reuse)
        view.annotation = vertex
        view.image = VertexAnnotation.image(for: vertex.kind)
        view.canShowCallout = false
        view.displayPriority = .required
        view.collisionMode = .circle
        return view
    }

    /// The handle under `point`, preferring real vertices over midpoints.
    func handle(at point: NSPoint) -> VertexAnnotation? {
        var best: (VertexAnnotation, CGFloat)?
        for h in handles {
            let p = mapView.convert(h.coordinate, toPointTo: mapView)
            let d = hypot(p.x - point.x, p.y - point.y) + (h.kind == .midpoint ? 3 : 0)
            if d <= 9, d < (best?.1 ?? .infinity) { best = (h, d) }
        }
        return best?.0
    }

    func gestureRecognizerShouldBegin(_ gesture: NSGestureRecognizer) -> Bool {
        guard gesture === dragRecognizer else { return true }
        let now = dragRecognizer.location(in: mapView)
        let moved = dragRecognizer.translation(in: mapView)
        let start = NSPoint(x: now.x - moved.x, y: now.y - moved.y)
        if planner.isActive { return planner.canBeginDrag(at: start) }
        return editMode && tool == .none && handle(at: start) != nil
    }

    /// The map's own pan waits until our vertex drag has decided not to start.
    func gestureRecognizer(_ gesture: NSGestureRecognizer,
                           shouldBeRequiredToFailBy other: NSGestureRecognizer) -> Bool {
        gesture === dragRecognizer
    }

    @objc private func handleDrag(_ gesture: NSPanGestureRecognizer) {
        if planner.isActive || planner.isDragging { return planner.handleDrag(gesture) }
        let location = gesture.location(in: mapView)
        let coordinate = mapView.convert(location, toCoordinateFrom: mapView)
        switch gesture.state {
        case .began:
            let moved = gesture.translation(in: mapView)
            guard let id = selectedID, let t = store.trail(id: id),
                  let h = handle(at: NSPoint(x: location.x - moved.x, y: location.y - moved.y)) else { return }
            var coords = t.trail.coordinates
            var index = h.index
            if h.kind == .midpoint {
                index += 1
                coords.insert(h.coordinate, at: index)
            }
            drag = (id, index, coords, h)
            fallthrough
        case .changed:
            guard var d = drag else { return }
            d.coords[d.index] = coordinate
            drag = d
            d.handle.coordinate = coordinate
            // Only the moved point and its neighbors change shape.
            previewLine.dashed = false
            previewLine.coordinates = Array(d.coords[max(0, d.index - 1)...min(d.coords.count - 1, d.index + 1)])
        case .ended:
            guard let d = drag else { return }
            drag = nil
            previewLine.coordinates = []
            store.setCoordinates(d.id, d.coords)
            didEdit()
        default:
            drag = nil
            previewLine.coordinates = []
            updateHandles()
        }
    }

    private func deleteVertex(_ handle: VertexAnnotation) {
        guard let id = selectedID, let t = store.trail(id: id) else { return }
        var coords = t.trail.coordinates
        guard coords.count > 2 else {
            editPanel.setHint("A segment needs at least two points. Use Delete to remove the whole segment.")
            return
        }
        coords.remove(at: handle.index)
        store.setCoordinates(id, coords)
        didEdit()
    }

    // MARK: - Menu commands

    @objc func undoEdit(_ sender: Any?) {
        if planner.isActive { return planner.undo() }
        // While starting a new trail, undo takes back the first point.
        if tool == .draw, let p = pendingStart {
            mapView.removeAnnotation(p)
            pendingStart = nil
            return setTool(.draw)
        }
        guard store.undo() else { return }
        drag = nil
        didEdit(keepTool: tool == .extend)
    }

    @objc func revertAllEdits(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Revert all trail edits?"
        alert.informativeText = "This restores the original OpenStreetMap data. Your current edits are kept as a backup file next to edits.json, so nothing is lost for good."
        alert.addButton(withTitle: "Revert")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let backup = store.revertAll()
        selectedIDs = []
        didEdit()
        if let backup { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
    }

    @objc func showEditsInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([TrailStore.editsURL])
    }

    @objc func saveRoute(_ sender: Any?) { planner.panel.saveRoute() }
    @objc func exportRoute(_ sender: Any?) { planner.panel.exportRoute() }
    @objc func reverseRoute(_ sender: Any?) { planner.reverse() }
    @objc func clearRoute(_ sender: Any?) { planner.clear() }
    @objc func showPlannerFilesInFinder(_ sender: Any?) {
        let url = PlannerFiles.url(RouteStore.fileName)
        NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.fileExists(atPath: url.path) ? url : PlannerFiles.directory])
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undoEdit(_:)):
            if planner.isActive { item.title = "Undo Route Change"; return planner.canUndo }
            item.title = "Undo Trail Edit"
            return store.canUndo || pendingStart != nil
        case #selector(saveRoute(_:)), #selector(exportRoute(_:)), #selector(reverseRoute(_:)):
            return planner.isActive && planner.current != nil
        case #selector(clearRoute(_:)): return planner.isActive
        case #selector(toggleRoutePlanner(_:)):
            item.state = planner.isActive ? .on : .off
            return true
        case #selector(revertAllEdits(_:)), #selector(showEditsInFinder(_:)): return store.hasUserEdits
        case #selector(toggleEditMode(_:)):
            item.state = editMode ? .on : .off
            return true
        default: return true
        }
    }
}

/// Vertex handles are purely visual; the map's gesture recognizers handle all mouse input,
/// otherwise MapKit's annotation views swallow the drag.
final class HandleView: MKAnnotationView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
