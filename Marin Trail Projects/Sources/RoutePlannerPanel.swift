// The Route Planner sidebar: Plan, Workout, Saved routes and Places tabs, plus the place editor.
// Every control calls straight into RoutePlannerController; the panel holds no route state itself.
import AppKit
import MapKit

/// Target/action for a closure.
final class ControlAction: NSObject {
    let block: (NSControl) -> Void
    init(_ block: @escaping (NSControl) -> Void) { self.block = block }
    @objc func fire(_ sender: NSControl) { block(sender) }
}

/// Scroll view content that lays out top-down.
final class FlippedView: NSView { override var isFlipped: Bool { true } }

final class RoutePlannerPanel: FloatingPanel {
    enum Tab: Int, CaseIterable { case plan, workout, library, places }

    weak var planner: RoutePlannerController?
    private(set) var tab = Tab.plan
    private var collapsed = false
    static let contentWidth: CGFloat = 316

    private let tabControl = NSSegmentedControl(labels: ["Plan", "Workout", "Saved", "Places"], trackingMode: .selectOne,
                                                target: nil, action: nil)
    private let unitsPopup = NSPopUpButton()
    private let collapseButton = NSButton(title: "", target: nil, action: nil)
    private let scroll = NSScrollView()
    private let body = NSStackView()
    private let footer = NSStackView()
    private var widthConstraint: NSLayoutConstraint!
    private var staticHandlers: [AnyObject] = []
    private var dynamicHandlers: [AnyObject] = []
    /// Containers rebuilt by refresh().
    private var dynamicBoxes: [(NSStackView, () -> [NSView])] = []
    private var prefsOpen = false
    private var displayOpen = false

    // Fields kept across rebuilds so typing isn't lost.
    private let requestField = NSTextField()
    private let librarySearch = NSSearchField()
    private let placesSearch = NSSearchField()
    private var libraryFilter: String? = nil   // nil = all, "★" = favorites, else a collection

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)

        let title = NSTextField(labelWithString: "Route Planner")
        title.font = .boldSystemFont(ofSize: 14)
        unitsPopup.addItems(withTitles: Units.allCases.map(\.label))
        unitsPopup.controlSize = .small
        unitsPopup.target = self
        unitsPopup.action = #selector(unitsChanged)
        unitsPopup.toolTip = "Units"
        collapseButton.bezelStyle = .inline
        collapseButton.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Collapse")
        collapseButton.target = self
        collapseButton.action = #selector(toggleCollapsed)
        collapseButton.toolTip = "Collapse or expand the planner (the route stays on the map)"
        let header = NSStackView(views: [title, NSView(), unitsPopup, collapseButton])
        header.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(header)

        tabControl.target = self
        tabControl.action = #selector(tabChanged)
        tabControl.selectedSegment = 0
        tabControl.segmentDistribution = .fillEqually
        tabControl.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(tabControl)

        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 8
        body.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(body)
        scroll.documentView = doc
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(scroll)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            body.topAnchor.constraint(equalTo: doc.topAnchor),
            body.widthAnchor.constraint(equalToConstant: Self.contentWidth),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            doc.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: 8),
            scroll.widthAnchor.constraint(equalToConstant: Self.contentWidth + 14),
        ])
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        scroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        footer.spacing = 6
        stack.addArrangedSubview(footer)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        tabControl.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true

        requestField.placeholderString = "e.g. “15-mile loop from Home with about 2,000 ft of climbing” or “6 × 800 m intervals”"
        requestField.lineBreakMode = .byWordWrapping
        requestField.usesSingleLineMode = false
        requestField.cell?.wraps = true
        requestField.cell?.isScrollable = false
        requestField.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        requestField.heightAnchor.constraint(equalToConstant: 48).isActive = true
        requestField.target = self
        requestField.action = #selector(requestEntered)

        librarySearch.placeholderString = "Search saved routes"
        librarySearch.sendsSearchStringImmediately = true
        librarySearch.target = self
        librarySearch.action = #selector(searchChanged)
        placesSearch.placeholderString = "Search places"
        placesSearch.sendsSearchStringImmediately = true
        placesSearch.target = self
        placesSearch.action = #selector(searchChanged)
        for f in [librarySearch, placesSearch] { f.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true }
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Building blocks

    private func act(_ list: inout [AnyObject], _ control: NSControl, _ block: @escaping (NSControl) -> Void) {
        let a = ControlAction(block)
        control.target = a
        control.action = #selector(ControlAction.fire(_:))
        list.append(a)
    }

    private func label(_ s: String, size: CGFloat = 12, color: NSColor = .labelColor, weight: NSFont.Weight = .regular,
                       wrap: Bool = false) -> NSTextField {
        let l = wrap ? NSTextField(wrappingLabelWithString: s) : NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        if wrap { l.preferredMaxLayoutWidth = Self.contentWidth; l.isSelectable = true }
        return l
    }

    private func sectionHeader(_ s: String) -> NSTextField {
        label(s.uppercased(), size: 10.5, color: .secondaryLabelColor, weight: .semibold)
    }

    private func button(_ title: String, _ list: inout [AnyObject], small: Bool = false, _ block: @escaping () -> Void) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.bezelStyle = .rounded
        if small { b.controlSize = .small; b.font = .systemFont(ofSize: 11) }
        act(&list, b) { _ in block() }
        return b
    }

    private func iconButton(_ symbol: String, _ tip: String, _ list: inout [AnyObject], _ block: @escaping () -> Void) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!, target: nil, action: nil)
        b.bezelStyle = .inline
        b.isBordered = false
        b.toolTip = tip
        act(&list, b) { _ in block() }
        return b
    }

    private func popup(_ items: [String], _ selected: Int, _ list: inout [AnyObject], _ block: @escaping (Int) -> Void) -> NSPopUpButton {
        let p = NSPopUpButton()
        p.addItems(withTitles: items)
        p.selectItem(at: selected)
        p.controlSize = .small
        p.font = .systemFont(ofSize: 11)
        act(&list, p) { c in block((c as! NSPopUpButton).indexOfSelectedItem) }
        return p
    }

    private func checkbox(_ title: String, _ on: Bool, _ list: inout [AnyObject], _ block: @escaping (Bool) -> Void) -> NSButton {
        let b = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        b.state = on ? .on : .off
        b.font = .systemFont(ofSize: 12)
        act(&list, b) { c in block((c as! NSButton).state == .on) }
        return b
    }

    /// A text field that commits on Return or when focus leaves.
    private func field(_ value: String, placeholder: String, width: CGFloat = 70, _ list: inout [AnyObject],
                       _ commit: @escaping (String) -> Void) -> NSTextField {
        let f = NSTextField(string: value)
        f.placeholderString = placeholder
        f.font = .systemFont(ofSize: 12)
        f.controlSize = .small
        f.cell?.sendsActionOnEndEditing = true
        f.widthAnchor.constraint(equalToConstant: width).isActive = true
        // Only text you changed is committed: values shown in display units don't round-trip exactly.
        act(&list, f) { c in
            let s = (c as! NSTextField).stringValue
            if s != value { commit(s) }
        }
        return f
    }

    private func row(_ title: String, _ views: [NSView], labelWidth: CGFloat = 112) -> NSStackView {
        let l = label(title, size: 12)
        l.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
        let r = NSStackView(views: [l] + views)
        r.spacing = 6
        return r
    }

    private func hstack(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
        let s = NSStackView(views: views)
        s.spacing = spacing
        return s
    }

    private func dynamicBox(_ build: @escaping () -> [NSView]) -> NSStackView {
        let s = NSStackView()
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 6
        dynamicBoxes.append((s, build))
        return s
    }

    private func separator() -> NSView {
        let b = NSBox()
        b.boxType = .separator
        b.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        return b
    }

    // MARK: Search fields

    /// A place search: Return runs the search, and results appear in a menu under the field.
    private func placeSearch(_ placeholder: String, _ list: inout [AnyObject],
                             _ chosen: @escaping (Waypoint) -> Void) -> NSSearchField {
        let f = NSSearchField()
        f.placeholderString = placeholder
        f.sendsWholeSearchString = true
        f.sendsSearchStringImmediately = false
        f.font = .systemFont(ofSize: 12)
        f.widthAnchor.constraint(equalToConstant: Self.contentWidth - 30).isActive = true
        act(&list, f) { [weak self] c in
            guard let self, let planner, !(c as! NSSearchField).stringValue.isEmpty else { return }
            let q = (c as! NSSearchField).stringValue
            planner.search(q) { [weak self, weak f] results in
                guard let self, let f else { return }
                showResults(results, under: f) { r in
                    f.stringValue = ""
                    chosen(Waypoint(r.coordinate, name: r.title, locationID: r.locationID))
                }
            }
        }
        return f
    }

    private var resultActions: [AnyObject] = []

    private func showResults(_ results: [SearchResult], under view: NSView, _ pick: @escaping (SearchResult) -> Void) {
        let menu = NSMenu()
        resultActions = []
        if results.isEmpty {
            let none = NSMenuItem(title: "No matches. Try an address, trail name, saved place, or “lat, lon”.", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for r in results {
            let item = NSMenuItem(title: r.title, action: #selector(MenuAction.run), keyEquivalent: "")
            let a = MenuAction { pick(r) }
            item.target = a
            resultActions.append(a)
            item.attributedTitle = {
                let s = NSMutableAttributedString(string: r.title, attributes: [.font: NSFont.systemFont(ofSize: 13)])
                s.append(NSAttributedString(string: "   " + r.subtitle, attributes: [.font: NSFont.systemFont(ofSize: 11),
                                                                                     .foregroundColor: NSColor.secondaryLabelColor]))
                return s
            }()
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    // MARK: Tabs

    func selectTab(_ t: Tab) {
        tab = t
        tabControl.selectedSegment = t.rawValue
        reloadAll()
    }

    @objc private func tabChanged() { selectTab(Tab(rawValue: tabControl.selectedSegment) ?? .plan) }

    @objc private func unitsChanged() { planner?.setUnits(Units.allCases[unitsPopup.indexOfSelectedItem]) }

    @objc private func toggleCollapsed() {
        collapsed.toggle()
        tabControl.isHidden = collapsed
        scroll.isHidden = collapsed
        footer.isHidden = collapsed
        collapseButton.image = NSImage(systemSymbolName: collapsed ? "sidebar.left" : "sidebar.right", accessibilityDescription: "Expand")
    }

    @objc private func requestEntered() {
        let text = requestField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        planner?.generate(fromText: text)
    }

    @objc private func searchChanged() { refresh() }

    /// Rebuilds the whole tab (after switching tabs, activity or route type).
    func reloadAll() {
        guard let planner else { return }
        unitsPopup.selectItem(at: Units.allCases.firstIndex(of: planner.settings.units)!)
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        staticHandlers = []
        dynamicBoxes = []
        pickButtons = []
        let views: [NSView]
        switch tab {
        case .plan: views = planTab(planner)
        case .workout: views = workoutTab(planner)
        case .library: views = libraryTab(planner)
        case .places: views = placesTab(planner)
        }
        views.forEach(body.addArrangedSubview)
        buildFooter(planner)
        refresh()
    }

    /// Rebuilds the parts that change as routes are planned (lists, stats, status). Text fields stay put.
    func refresh() {
        guard planner != nil else { return }
        dynamicHandlers = []
        for (box, build) in dynamicBoxes {
            box.arrangedSubviews.forEach { $0.removeFromSuperview() }
            build().forEach(box.addArrangedSubview)
        }
        buildFooter(planner!)
    }

    private func buildFooter(_ p: RoutePlannerController) {
        footer.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var list: [AnyObject] = []
        let save = button("Save…", &list) { [weak self] in self?.saveRoute() }
        let clear = button("Clear", &list) { [weak p] in p?.clear() }
        let reverse = button("Reverse", &list) { [weak p] in p?.reverse() }
        let export = button("Export GPX…", &list) { [weak self] in self?.exportRoute() }
        save.isEnabled = p.current != nil
        reverse.isEnabled = p.current != nil
        export.isEnabled = p.current != nil
        clear.isEnabled = !p.waypoints.isEmpty || p.current != nil
        save.toolTip = "Save this route to your library (⌘S)"
        export.toolTip = "Export the route as a GPX file (⇧⌘E)"
        [save, clear, reverse, export].forEach(footer.addArrangedSubview)
        footerHandlers = list
    }
    private var footerHandlers: [AnyObject] = []

    // MARK: Plan tab

    private func planTab(_ p: RoutePlannerController) -> [NSView] {
        var h: [AnyObject] = []
        var v: [NSView] = []
        let activity = NSSegmentedControl(labels: Activity.allCases.map(\.label), trackingMode: .selectOne, target: nil, action: nil)
        activity.selectedSegment = Activity.allCases.firstIndex(of: p.activity)!
        activity.segmentDistribution = .fillEqually
        activity.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        act(&h, activity) { [weak p] c in p?.setActivity(Activity.allCases[(c as! NSSegmentedControl).selectedSegment]) }
        let type = NSSegmentedControl(labels: RouteType.allCases.map(\.label), trackingMode: .selectOne, target: nil, action: nil)
        type.selectedSegment = RouteType.allCases.firstIndex(of: p.routeType)!
        type.segmentDistribution = .fillEqually
        type.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        act(&h, type) { [weak p] c in p?.setRouteType(RouteType.allCases[(c as! NSSegmentedControl).selectedSegment]) }
        v += [activity, type]

        v.append(sectionHeader("Describe a route"))
        v.append(requestField)
        let go = button("Generate From Description", &h) { [weak self] in self?.requestEntered() }
        go.keyEquivalent = ""
        v.append(go)
        if !p.interpretation.isEmpty {
            v.append(label("Understood: " + p.interpretation.joined(separator: " · "), size: 11, color: .secondaryLabelColor, wrap: true))
        }
        v.append(separator())

        v.append(sectionHeader(p.routeType == .loop ? "Start and stops" : p.routeType == .outAndBack ? "Start and turnaround" : "Start, stops and destination"))
        v.append(hstack([placeSearch("Start: address, trail, saved place, or lat, lon", &h) { [weak p] w in p?.setStart(w) },
                         pickButton(.start, "Click the map to set the start", &h)]))
        v.append(dynamicBox { [weak self] in self?.waypointRows() ?? [] })
        v.append(hstack([placeSearch("Add a stop…", &h) { [weak p] w in p?.addStop(w) },
                         pickButton(.stop, "Click the map to add a stop", &h)]))
        if p.routeType != .loop {
            v.append(hstack([placeSearch(p.routeType == .outAndBack ? "Turnaround point…" : "Destination…", &h) { [weak p] w in p?.setDestination(w) },
                             pickButton(.destination, "Click the map to set the \(p.routeType == .outAndBack ? "turnaround" : "destination")", &h)]))
        }
        if p.routeType == .outAndBack {
            v.append(row("Turnaround after", [field(Fmt.distanceField(p.prefs.turnaroundDistance), placeholder: Fmt.distanceUnit, &h) { [weak p] s in
                p?.updatePrefs { $0.turnaroundDistance = Fmt.parseDistance(s) }
            }, label(Fmt.distanceUnit, color: .secondaryLabelColor)]))
        }
        v.append(label("Click the map to add points · drag a point to move it · drag the route line to add a stop there · ⌥-click a point to remove it · right-click for more", size: 11, color: .secondaryLabelColor, wrap: true))
        let generateTitle = p.routeType == .loop ? "Generate Loop" : p.routeType == .outAndBack ? "Generate Out & Back" : "Fit to Target Distance"
        let gen = button(generateTitle, &h) { [weak p] in p?.generate() }
        gen.toolTip = p.routeType == .pointToPoint ? "Lengthen the route between start and destination to your target distance"
            : "Find up to three routes from the start that match your preferences"
        let recalc = button("Recalculate", &h) { [weak p] in p?.recalculateToPreferences() }
        recalc.toolTip = "Re-plan with your preferences. With a target distance or time, the route is re-planned from the start to fit it."
        v.append(hstack([gen, recalc,
                         button("Zoom", &h) { [weak p] in p?.zoomToRoute() }]))

        v.append(dynamicBox { [weak self] in self?.resultViews() ?? [] })
        v.append(separator())
        v += preferenceViews(p, &h)
        v.append(separator())
        v += displayViews(p, &h)
        staticHandlers += h
        return v
    }

    private func pickButton(_ mode: RoutePlannerController.PickMode, _ tip: String, _ h: inout [AnyObject]) -> NSButton {
        let b = iconButton("scope", tip, &h) { [weak self] in self?.planner?.setPickMode(mode) }
        b.contentTintColor = planner?.pickMode == mode ? .controlAccentColor : .secondaryLabelColor
        pickButtons.append((b, mode))
        return b
    }
    private var pickButtons: [(NSButton, RoutePlannerController.PickMode)] = []

    private func waypointRows() -> [NSView] {
        guard let p = planner else { return [] }
        for (b, m) in pickButtons { b.contentTintColor = p.pickMode == m ? .controlAccentColor : .secondaryLabelColor }
        var h: [AnyObject] = []
        var rows: [NSView] = []
        if p.pickMode != .none {
            let what = ["", "the start", "a stop", p.routeType == .outAndBack ? "the turnaround" : "the destination", "a new place"]
            rows.append(label("Click the map to set \(what[[RoutePlannerController.PickMode.none, .start, .stop, .destination, .dropPin].firstIndex(of: p.pickMode)!]). Esc cancels.",
                              size: 11, color: .controlAccentColor, wrap: true))
        }
        if p.waypoints.isEmpty {
            rows.append(label("No points yet. Click the map, search above, or pick a saved place.", size: 11, color: .secondaryLabelColor, wrap: true))
        }
        let n = p.waypoints.count
        for (i, w) in p.waypoints.enumerated() {
            let tag = i == 0 ? "S" : i == n - 1 && p.routeType != .loop ? (p.routeType == .outAndBack ? "T" : "F") : "\(i)"
            let badge = label(tag, size: 10, color: .white, weight: .bold)
            badge.alignment = .center
            badge.wantsLayer = true
            badge.layer?.cornerRadius = 8
            badge.layer?.backgroundColor = (i == 0 ? NSColor.systemGreen : i == n - 1 && p.routeType != .loop ? NSColor.systemRed : NSColor.darkGray).cgColor
            badge.widthAnchor.constraint(equalToConstant: 18).isActive = true
            let name = label(w.name ?? String(format: "%.5f, %.5f", w.lat, w.lon), size: 12)
            name.lineBreakMode = .byTruncatingTail
            name.widthAnchor.constraint(equalToConstant: 200).isActive = true
            let up = iconButton("chevron.up", "Move earlier", &h) { [weak p] in p?.moveWaypoint(i, by: -1) }
            let down = iconButton("chevron.down", "Move later", &h) { [weak p] in p?.moveWaypoint(i, by: 1) }
            let del = iconButton("xmark.circle.fill", "Remove", &h) { [weak p] in p?.removeWaypoint(i) }
            up.isEnabled = i > 0
            down.isEnabled = i < n - 1
            rows.append(hstack([badge, name, up, down, del], spacing: 4))
        }
        dynamicHandlers += h
        return rows
    }

    /// Status, alternatives, notes and statistics for the route on screen.
    private func resultViews() -> [NSView] {
        guard let p = planner else { return [] }
        var h: [AnyObject] = []
        var v: [NSView] = []
        if p.isBusy {
            let spin = NSProgressIndicator()
            spin.style = .spinning
            spin.controlSize = .small
            spin.startAnimation(nil)
            v.append(hstack([spin, label(p.status, size: 12, color: .secondaryLabelColor)]))
        } else if !p.status.isEmpty {
            v.append(label(p.status, size: 12, color: p.statusIsError ? .systemRed : .secondaryLabelColor, wrap: true))
        }
        if let status = p.openRouteStatus, status.needsAttention {
            v.append(label("⚠︎ " + status.message, size: 11, color: .systemOrange, wrap: true))
            v.append(button("Recalculate on Current Data", &h, small: true) { [weak p] in p?.recalculateOpened() })
        }
        if p.candidates.count > 1 {
            v.append(sectionHeader("Options"))
            for (i, c) in p.candidates.enumerated() {
                let b = NSButton(radioButtonWithTitle: c.title, target: nil, action: nil)
                b.state = i == p.selected ? .on : .off
                b.font = .systemFont(ofSize: 12, weight: .semibold)
                act(&h, b) { [weak p] _ in p?.selectCandidate(i) }
                v.append(b)
                v.append(label(c.explanation, size: 11, color: .secondaryLabelColor, wrap: true))
            }
        }
        if let c = p.current {
            if p.candidates.count == 1 && !c.explanation.isEmpty {
                v.append(label(c.explanation, size: 11, color: .secondaryLabelColor, wrap: true))
            }
            for n in c.route.notes { v.append(label("• " + n, size: 11, color: .secondaryLabelColor, wrap: true)) }
            v.append(sectionHeader("Statistics"))
            v += statsViews(c.stats, activity: p.showingWorkout ? .run : p.activity, speed: p.prefs.speed)
            if !c.route.sections.isEmpty {
                v.append(sectionHeader("Workout sections"))
                for s in c.route.sections {
                    let sw = NSView()
                    sw.wantsLayer = true
                    sw.layer?.backgroundColor = s.role.color.cgColor
                    sw.layer?.cornerRadius = 2
                    sw.widthAnchor.constraint(equalToConstant: 12).isActive = true
                    sw.heightAnchor.constraint(equalToConstant: 8).isActive = true
                    let len = s.end - s.start
                    v.append(hstack([sw, label(s.label, size: 11), label(len > 1 ? Fmt.distance(len) : "—", size: 11, color: .secondaryLabelColor)]))
                }
            }
        }
        dynamicHandlers += h
        return v
    }

    private func statsViews(_ s: RouteStats, activity: Activity, speed: SpeedLevel) -> [NSView] {
        func breakdown<K>(_ dict: [K: Double], _ name: (K) -> String) -> String {
            dict.filter { $0.value > 1 }.sorted { $0.value > $1.value }
                .map { "\(name($0.key)) \(Fmt.percent(s.share($0.value)))" }.joined(separator: " · ")
        }
        var rows: [(String, String)] = [("Distance", Fmt.distance(s.distance))]
        if let g = s.gain, let l = s.loss {
            rows.append(("Climbing", "↑ \(Fmt.elevation(g))   ↓ \(Fmt.elevation(l))"))
            if let lo = s.minElevation, let hi = s.maxElevation { rows.append(("Elevation", "\(Fmt.elevation(lo)) – \(Fmt.elevation(hi))")) }
            if let a = s.averageGrade { rows.append(("Avg gradient", Fmt.grade(a) + " (climbs and descents)")) }
            if let m = s.maxSustainedGrade { rows.append(("Steepest 200 m", "\(Fmt.grade(abs(m))) \(m >= 0 ? "climb" : "descent")")) }
        } else {
            rows.append(("Climbing", "Calculating or unavailable"))
        }
        rows.append(("Moving time", "\(Fmt.duration(s.movingTime)) (\(speed.label.lowercased()) \(activity == .bike ? "riding" : "running"), estimated)"))
        if !s.bySurface.isEmpty { rows.append(("Surface", breakdown(s.bySurface) { $0.label })) }
        if !s.byKind.isEmpty { rows.append(("Line types", breakdown(s.byKind) { $0.label })) }
        if !s.byDifficulty.isEmpty {
            let st = s.byDifficulty.values.reduce(0, +)
            rows.append(("Difficulty", s.byDifficulty.sorted { $0.value > $1.value }
                .map { "\($0.key) \(Fmt.percent($0.value / st * 100))" }.joined(separator: " · ") + " of singletrack"))
        }
        if !s.byAccess.isEmpty {
            var a = breakdown(s.byAccess) { $0.label }
            if s.userAccessLength > 1 { a += " · \(Fmt.distance(s.userAccessLength)) set by you" }
            rows.append((activity == .bike ? "Bike access" : "Foot access", a))
        }
        if !s.trailNames.isEmpty { rows.append(("Trails", s.trailNames.joined(separator: ", "))) }
        if !s.roadNames.isEmpty { rows.append(("Roads", s.roadNames.prefix(8).joined(separator: ", ") + (s.roadNames.count > 8 ? "…" : ""))) }
        if s.repeatedLength > 20 { rows.append(("Repeated", Fmt.distance(s.repeatedLength))) }
        return rows.map { k, val in
            let key = label(k, size: 11, color: .secondaryLabelColor)
            key.widthAnchor.constraint(equalToConstant: 92).isActive = true
            let value = label(val, size: 11, wrap: true)
            value.preferredMaxLayoutWidth = Self.contentWidth - 100
            let r = NSStackView(views: [key, value])
            r.alignment = .firstBaseline
            return r
        }
    }

    // MARK: Preferences

    private func preferenceViews(_ p: RoutePlannerController, _ h: inout [AnyObject]) -> [NSView] {
        let toggle = NSButton(title: (prefsOpen ? "▾ " : "▸ ") + "Preferences", target: nil, action: nil)
        toggle.isBordered = false
        toggle.font = .systemFont(ofSize: 12, weight: .semibold)
        act(&h, toggle) { [weak self] _ in self?.prefsOpen.toggle(); self?.reloadAll() }
        guard prefsOpen else { return [toggle] }
        let pr = p.prefs
        var v: [NSView] = [toggle]
        let du = Fmt.distanceUnit, eu = Fmt.elevationUnit
        func upd(_ c: @escaping (inout RoutePreferences, String) -> Void) -> (String) -> Void {
            { [weak p] s in p?.updatePrefs { c(&$0, s) } }
        }
        if p.activity == .bike {
            v.append(row("Ride style", [popup(BikeStyle.allCases.map(\.label), BikeStyle.allCases.firstIndex(of: pr.bikeStyle)!, &h) { [weak p] i in
                p?.updatePrefs { $0.bikeStyle = BikeStyle.allCases[i] } }]))
        } else {
            v.append(row("Run type", [popup(RunStyle.allCases.map(\.label), RunStyle.allCases.firstIndex(of: pr.runStyle)!, &h) { [weak p] i in
                p?.updatePrefs { $0.runStyle = RunStyle.allCases[i] } }]))
        }
        v.append(row("Target distance", [field(Fmt.distanceField(pr.targetDistance), placeholder: "auto", &h, upd { $0.targetDistance = Fmt.parseDistance($1) }), label(du, color: .secondaryLabelColor)]))
        v.append(row("Min / max", [field(Fmt.distanceField(pr.minDistance), placeholder: "min", width: 55, &h, upd { $0.minDistance = Fmt.parseDistance($1) }),
                                   field(Fmt.distanceField(pr.maxDistance), placeholder: "max", width: 55, &h, upd { $0.maxDistance = Fmt.parseDistance($1) }),
                                   label(du, color: .secondaryLabelColor)]))
        v.append(row("Target climbing", [field(Fmt.elevationField(pr.targetGain), placeholder: "any", &h, upd { $0.targetGain = Fmt.parseElevation($1) }), label(eu, color: .secondaryLabelColor)]))
        v.append(row("Min / max", [field(Fmt.elevationField(pr.minGain), placeholder: "min", width: 55, &h, upd { $0.minGain = Fmt.parseElevation($1) }),
                                   field(Fmt.elevationField(pr.maxGain), placeholder: "max", width: 55, &h, upd { $0.maxGain = Fmt.parseElevation($1) }),
                                   label(eu, color: .secondaryLabelColor)]))
        v.append(row("Duration", [field(pr.targetDuration.map { String(Int($0 / 60)) } ?? "", placeholder: "any", &h, upd { p, s in
            p.targetDuration = Double(s.trimmingCharacters(in: .whitespaces)).map { $0 * 60 } }), label("min", color: .secondaryLabelColor)]))
        let diffs = ["Any"] + Difficulty.allCases.map(\.label)
        v.append(row("Max difficulty", [popup(diffs, pr.maxDifficulty.map { Difficulty.allCases.firstIndex(of: $0)! + 1 } ?? 0, &h) { [weak p] i in
            p?.updatePrefs { $0.maxDifficulty = i == 0 ? nil : Difficulty.allCases[i - 1] } }]))
        v.append(row("Preferred difficulty", [popup(diffs, pr.preferredDifficulty.map { Difficulty.allCases.firstIndex(of: $0)! + 1 } ?? 0, &h) { [weak p] i in
            p?.updatePrefs { $0.preferredDifficulty = i == 0 ? nil : Difficulty.allCases[i - 1] } }]))
        v.append(row("Surface", [popup(SurfacePreference.allCases.map(\.label), SurfacePreference.allCases.firstIndex(of: pr.surface)!, &h) { [weak p] i in
            p?.updatePrefs { $0.surface = SurfacePreference.allCases[i] } }]))
        func pct(_ value: Double?, _ set: @escaping (inout RoutePreferences, Double?) -> Void) -> NSView {
            hstack([field(value.map { String(Int($0)) } ?? "", placeholder: "any", width: 55, &h, upd { set(&$0, Double($1.trimmingCharacters(in: CharacterSet(charactersIn: " %")))) }),
                    label("%", color: .secondaryLabelColor)])
        }
        v.append(row("Min singletrack", [pct(pr.minSingletrackPct) { $0.minSingletrackPct = $1 }]))
        v.append(row("Min fire road", [pct(pr.minFireRoadPct) { $0.minFireRoadPct = $1 }]))
        v.append(row("Max pavement", [pct(pr.maxPavementPct) { $0.maxPavementPct = $1 }]))
        v.append(row("Max climb grade", [pct(pr.maxGradientPct) { $0.maxGradientPct = $1 }]))
        v.append(checkbox("Avoid repeating trails", pr.avoidRepeats, &h) { [weak p] on in p?.updatePrefs { $0.avoidRepeats = on } })
        if p.activity == .bike {
            v.append(checkbox("Confirmed bike access only (skip fire roads with no bike tag)", pr.confirmedAccessOnly, &h) { [weak p] on in
                p?.updatePrefs { $0.confirmedAccessOnly = on } })
        } else {
            v.append(checkbox("Allow informal (unofficial) trails", pr.allowInformal, &h) { [weak p] on in p?.updatePrefs { $0.allowInformal = on } })
        }
        v.append(row("Pace for time estimates", [popup(SpeedLevel.allCases.map(\.label), SpeedLevel.allCases.firstIndex(of: pr.speed)!, &h) { [weak p] i in
            p?.updatePrefs { $0.speed = SpeedLevel.allCases[i] } }], labelWidth: 150))
        v.append(label(p.activity == .bike
            ? "Routes for bikes use only lines the map shows as bike-legal (solid), never hiking-only or closed trails. Flow and technical styles are estimates; see the notes under each route."
            : "Runs use pedestrian access: every trail and city path open on foot, never ones tagged foot=no or that you've marked closed.",
            size: 11, color: .secondaryLabelColor, wrap: true))
        return v
    }

    private func displayViews(_ p: RoutePlannerController, _ h: inout [AnyObject]) -> [NSView] {
        let toggle = NSButton(title: (displayOpen ? "▾ " : "▸ ") + "Map display", target: nil, action: nil)
        toggle.isBordered = false
        toggle.font = .systemFont(ofSize: 12, weight: .semibold)
        act(&h, toggle) { [weak self] _ in self?.displayOpen.toggle(); self?.reloadAll() }
        guard displayOpen else { return [toggle] }
        let s = p.settings
        return [toggle,
                checkbox("Show route", s.showRoute, &h) { [weak p] on in p?.updateDisplay { $0.showRoute = on } },
                checkbox("Direction arrows", s.arrows, &h) { [weak p] on in p?.updateDisplay { $0.arrows = on } },
                checkbox("\(s.units == .metric ? "Kilometer" : "Mile") markers", s.distanceMarkers, &h) { [weak p] on in p?.updateDisplay { $0.distanceMarkers = on } },
                checkbox("Color by gradient (blue descent · gray flat · red climb)", s.gradientColors, &h) { [weak p] on in p?.updateDisplay { $0.gradientColors = on } },
                checkbox("Highlight significant climbs and descents", s.highlightClimbs, &h) { [weak p] on in p?.updateDisplay { $0.highlightClimbs = on } },
                checkbox("Show saved places", s.showPlaces, &h) { [weak p] on in p?.updateDisplay { $0.showPlaces = on } },
                label("Hiding the route never changes the trail layers underneath.", size: 11, color: .secondaryLabelColor, wrap: true)]
    }

    // MARK: Workout tab

    private func workoutTab(_ p: RoutePlannerController) -> [NSView] {
        var h: [AnyObject] = []
        var v: [NSView] = []
        let w = p.workout
        v.append(label("Running workouts on real routes. Repeats are counted in the total distance and climbing. Pace is never required.",
                       size: 11, color: .secondaryLabelColor, wrap: true))
        v.append(hstack([placeSearch("Start: address, trail, saved place, or lat, lon", &h) { [weak p] w in p?.setStart(w) },
                         pickButton(.start, "Click the map to set the start", &h)]))
        v.append(dynamicBox { [weak self] in
            guard let p = self?.planner else { return [] }
            return [self!.label("Start: " + (p.waypoints.first.map { $0.name ?? String(format: "%.5f, %.5f", $0.lat, $0.lon) } ?? "not set — click the map or search"), size: 12)]
        })
        let kind = NSSegmentedControl(labels: WorkoutKind.allCases.map(\.label), trackingMode: .selectOne, target: nil, action: nil)
        kind.selectedSegment = WorkoutKind.allCases.firstIndex(of: w.kind)!
        kind.segmentDistribution = .fillEqually
        kind.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        act(&h, kind) { [weak self, weak p] c in
            p?.updateWorkout { $0.kind = WorkoutKind.allCases[(c as! NSSegmentedControl).selectedSegment] }
            self?.reloadAll()
        }
        v.append(kind)
        func upd(_ c: @escaping (inout WorkoutPlan, String) -> Void) -> (String) -> Void { { [weak p] s in p?.updateWorkout { c(&$0, s) } } }
        let du = Fmt.distanceUnit
        func distanceRow(_ title: String, _ value: Double, _ set: @escaping (inout WorkoutPlan, Double) -> Void) -> NSView {
            row(title, [field(Fmt.distanceField(value), placeholder: du, &h, upd { if let d = Fmt.parseDistance($1) { set(&$0, d) } }),
                        label(du + " (or “800 m”)", size: 11, color: .secondaryLabelColor)])
        }
        func repsRow(_ value: Int, _ set: @escaping (inout WorkoutPlan, Int) -> Void) -> NSView {
            row("Repetitions", [field(String(value), placeholder: "6", width: 50, &h, upd { if let n = Int($1), n > 0, n <= 50 { set(&$0, n) } })])
        }
        switch w.kind {
        case .intervals:
            let presets: [(String, Double)] = [("200 m", 200), ("400 m", 400), ("800 m", 800), ("1 km", 1000), ("1 mile", 1609.344)]
            let idx = presets.firstIndex { abs($0.1 - w.intervalDistance) < 1 } ?? presets.count
            v.append(row("Interval", [popup(presets.map(\.0) + ["Custom"], idx, &h) { [weak self, weak p] i in
                if i < presets.count { p?.updateWorkout { $0.intervalDistance = presets[i].1 } }
                self?.reloadAll()
            }, field(idx == presets.count ? Fmt.distanceField(w.intervalDistance) : "", placeholder: "custom", width: 60, &h,
                     upd { if let d = Fmt.parseDistance($1) { $0.intervalDistance = d } })]))
            v.append(repsRow(w.reps) { $0.reps = $1 })
            let timed = w.recoveryTime != nil
            v.append(row("Recovery", [popup(["Jog distance", "Rest time"], timed ? 1 : 0, &h) { [weak self, weak p] i in
                p?.updateWorkout { i == 1 ? ($0.recoveryTime = $0.recoveryTime ?? 90) : ($0.recoveryTime = nil); if i == 0 && $0.recoveryDistance == nil { $0.recoveryDistance = 400 } }
                self?.reloadAll()
            }, timed ? field(String(Int(w.recoveryTime ?? 90)), placeholder: "s", width: 50, &h, upd { $0.recoveryTime = Double($1) ?? 90 })
                     : field(Fmt.distanceField(w.recoveryDistance), placeholder: du, width: 60, &h, upd { $0.recoveryDistance = Fmt.parseDistance($1) }),
               label(timed ? "s" : du, color: .secondaryLabelColor)]))
            v.append(distanceRow("Warm-up", w.warmup) { $0.warmup = $1 })
            v.append(distanceRow("Cool-down", w.cooldown) { $0.cooldown = $1 })
            v.append(row("Gradient", [popup(GradientPreference.allCases.map(\.label), GradientPreference.allCases.firstIndex(of: w.gradient)!, &h) { [weak p] i in
                p?.updateWorkout { $0.gradient = GradientPreference.allCases[i] } }]))
            v.append(row("Surface", [popup(SurfacePreference.allCases.map(\.label), SurfacePreference.allCases.firstIndex(of: w.surface)!, &h) { [weak p] i in
                p?.updateWorkout { $0.surface = SurfacePreference.allCases[i] } }]))
            v.append(row("Where", [popup(IntervalVenue.allCases.map(\.label), IntervalVenue.allCases.firstIndex(of: w.venue)!, &h) { [weak p] i in
                p?.updateWorkout { $0.venue = IntervalVenue.allCases[i] } }]))
        case .hills:
            v.append(distanceRow("Hill length", w.hillLength) { $0.hillLength = $1 })
            v.append(row("Average grade", [field(String(format: "%g", w.hillGrade), placeholder: "%", width: 50, &h, upd {
                if let g = Double($1.trimmingCharacters(in: CharacterSet(charactersIn: " %"))), g > 0, g < 40 { $0.hillGrade = g } }),
                label("%", color: .secondaryLabelColor)]))
            v.append(repsRow(w.reps) { $0.reps = $1 })
            v.append(row("Recovery", [popup(HillRecovery.allCases.map(\.label), HillRecovery.allCases.firstIndex(of: w.hillRecovery)!, &h) { [weak p] i in
                p?.updateWorkout { $0.hillRecovery = HillRecovery.allCases[i] } }]))
            v.append(distanceRow("Warm-up", w.warmup) { $0.warmup = $1 })
            v.append(distanceRow("Cool-down", w.cooldown) { $0.cooldown = $1 })
        case .custom:
            v.append(sectionHeader("Blocks"))
            for (i, b) in w.blocks.enumerated() {
                let del = iconButton("xmark.circle.fill", "Remove block", &h) { [weak self, weak p] in
                    p?.updateWorkout { $0.blocks.remove(at: i) }; self?.reloadAll() }
                let up = iconButton("chevron.up", "Move up", &h) { [weak self, weak p] in
                    guard i > 0 else { return }
                    p?.updateWorkout { $0.blocks.swapAt(i, i - 1) }; self?.reloadAll() }
                if b.kind == .repeatBlock {
                    v.append(hstack([label("Repeat previous", size: 12),
                                     field(String(b.span), placeholder: "2", width: 30, &h, upd { if let n = Int($1), n > 0 { $0.blocks[i].span = n } }),
                                     label("blocks ×", size: 12),
                                     field(String(b.count), placeholder: "4", width: 34, &h, upd { if let n = Int($1), n > 0, n <= 50 { $0.blocks[i].count = n } }),
                                     up, del], spacing: 4))
                } else {
                    let kindPopup = popup(WorkoutBlock.Kind.allCases.filter { $0 != .repeatBlock }.map(\.label),
                                          WorkoutBlock.Kind.allCases.firstIndex(of: b.kind)!, &h) { [weak p] k in
                        p?.updateWorkout { $0.blocks[i].kind = WorkoutBlock.Kind.allCases[k] } }
                    v.append(hstack([kindPopup,
                                     field(Fmt.distanceField(b.distance), placeholder: du, width: 52, &h, upd {
                                        $0.blocks[i].distance = Fmt.parseDistance($1); if $0.blocks[i].distance != nil { $0.blocks[i].duration = nil } }),
                                     label("or", size: 11, color: .secondaryLabelColor),
                                     field(b.duration.map { String(format: "%g", $0 / 60) } ?? "", placeholder: "min", width: 40, &h, upd {
                                        $0.blocks[i].duration = Double($1).map { $0 * 60 }; if $0.blocks[i].duration != nil { $0.blocks[i].distance = nil } }),
                                     label("min", size: 11, color: .secondaryLabelColor), up, del], spacing: 4))
                }
            }
            let adds = WorkoutBlock.Kind.allCases.map { k in
                button("+ " + (k == .repeatBlock ? "Repeat" : k.label), &h, small: true) { [weak self, weak p] in
                    p?.updateWorkout { $0.blocks.append(k == .repeatBlock ? WorkoutBlock(kind: k, count: 4, span: 2)
                                                        : WorkoutBlock(kind: k, distance: k == .work ? 400 : 1000)) }
                    self?.reloadAll()
                }
            }
            v.append(hstack(Array(adds.prefix(3)), spacing: 4))
            v.append(hstack(Array(adds.dropFirst(3)), spacing: 4))
            v.append(label("Each block takes a distance or a time. Times are laid out at default paces only to size the route.",
                           size: 11, color: .secondaryLabelColor, wrap: true))
        }
        v.append(dynamicBox { [weak self] in
            guard let p = self?.planner else { return [] }
            return [self!.label(p.workout.summary, size: 11, color: .secondaryLabelColor, wrap: true)]
        })
        v.append(button("Build Workout", &h) { [weak p] in p?.buildWorkout() })
        v.append(dynamicBox { [weak self] in self?.resultViews() ?? [] })
        staticHandlers += h
        return v
    }

    // MARK: Saved routes

    private func libraryTab(_ p: RoutePlannerController) -> [NSView] {
        var h: [AnyObject] = []
        let filters = ["All routes", "★ Favorites"] + p.routes.collections
        let selected = libraryFilter == nil ? 0 : libraryFilter == "★" ? 1 : (p.routes.collections.firstIndex(of: libraryFilter!) ?? -2) + 2
        let filter = popup(filters, max(0, selected), &h) { [weak self] i in
            self?.libraryFilter = i == 0 ? nil : i == 1 ? "★" : p.routes.collections[i - 2]
            self?.refresh()
        }
        let newCollection = button("New Collection…", &h, small: true) { [weak self, weak p] in
            guard let name = self?.ask("New collection", "Name", "") else { return }
            p?.routes.addCollection(name)
            self?.libraryFilter = name
            self?.reloadAll()
        }
        let removeCollection = button("Delete", &h, small: true) { [weak self, weak p] in
            guard let self, let p, let c = libraryFilter, c != "★" else { return }
            guard confirm("Delete the collection “\(c)”?", "Its routes stay in your library, unfiled.") else { return }
            p.routes.removeCollection(c)
            libraryFilter = nil
            reloadAll()
        }
        removeCollection.isEnabled = libraryFilter != nil && libraryFilter != "★"
        staticHandlers += h
        return [librarySearch, hstack([filter, newCollection, removeCollection]),
                dynamicBox { [weak self] in self?.libraryRows() ?? [] }]
    }

    private func libraryRows() -> [NSView] {
        guard let p = planner else { return [] }
        var h: [AnyObject] = []
        let list = p.routes.search(librarySearch.stringValue,
                                   collection: libraryFilter == "★" ? nil : libraryFilter,
                                   favoritesOnly: libraryFilter == "★")
        var v: [NSView] = []
        if list.isEmpty {
            v.append(label(p.routes.routes.isEmpty ? "No saved routes yet. Plan a route, then press Save."
                           : "No routes match.", size: 12, color: .secondaryLabelColor, wrap: true))
        }
        for r in list {
            let star = iconButton(r.favorite ? "star.fill" : "star", r.favorite ? "Unfavorite" : "Favorite", &h) { [weak self, weak p] in
                p?.routes.update(r.id) { $0.favorite.toggle() }; self?.refresh() }
            star.contentTintColor = r.favorite ? .systemYellow : .tertiaryLabelColor
            let name = label(r.name, size: 12, weight: .semibold)
            name.lineBreakMode = .byTruncatingTail
            name.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
            let status = RouteStore.status(r, trails: p.trails)
            let open = button("Open", &h, small: true) { [weak p] in p?.open(r.id) }
            let more = iconButton("ellipsis.circle", "More", &h) { [weak self] in self?.routeMenu(r) }
            var titleRow: [NSView] = [star, name]
            if status.needsAttention {
                let warn = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Trail data changed")!)
                warn.contentTintColor = .systemOrange
                warn.toolTip = status.message
                titleRow.append(warn)
            }
            titleRow += [NSView(), open, more]
            let top = hstack(titleRow, spacing: 4)
            top.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
            v.append(top)
            var detail = r.detail
            if let c = r.collection { detail += " · \(c)" }
            v.append(label(detail, size: 11, color: .secondaryLabelColor))
            if !r.notes.isEmpty { v.append(label(r.notes, size: 11, color: .secondaryLabelColor, wrap: true)) }
            if status.needsAttention { v.append(label(status.message, size: 10.5, color: .systemOrange, wrap: true)) }
        }
        dynamicHandlers += h
        return v
    }

    private var menuActions: [AnyObject] = []

    private func routeMenu(_ r: SavedRoute) {
        guard let p = planner else { return }
        let menu = NSMenu()
        menuActions = []
        func item(_ title: String, in m: NSMenu = menu, _ block: @escaping () -> Void) {
            let i = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
            let a = MenuAction(block)
            i.target = a
            menuActions.append(a)
            m.addItem(i)
        }
        item("Open") { [weak p] in p?.open(r.id) }
        item("Duplicate") { [weak self, weak p] in p?.routes.duplicate(r.id); self?.refresh() }
        item("Save Reversed Copy") { [weak self, weak p] in p?.routes.reversedCopy(r.id); self?.refresh() }
        item("Rename…") { [weak self, weak p] in
            guard let name = self?.ask("Rename route", "Name", r.name), !name.isEmpty else { return }
            p?.routes.update(r.id) { $0.name = name }; self?.refresh()
        }
        item("Edit Description…") { [weak self, weak p] in
            guard let notes = self?.ask("Description", "Description", r.notes) else { return }
            p?.routes.update(r.id) { $0.notes = notes }; self?.refresh()
        }
        let move = NSMenuItem(title: "Move to Collection", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        item("None", in: sub) { [weak self, weak p] in p?.routes.update(r.id) { $0.collection = nil }; self?.refresh() }
        for c in p.routes.collections {
            item((r.collection == c ? "✓ " : "") + c, in: sub) { [weak self, weak p] in p?.routes.update(r.id) { $0.collection = c }; self?.refresh() }
        }
        move.submenu = sub
        menu.addItem(move)
        item("Export GPX…") { [weak self, weak p] in
            guard let url = self?.chooseGPX(r.name) else { return }
            do { try p?.exportSaved(r.id, to: url) } catch { self?.alert("Couldn't export", error.localizedDescription) }
        }
        menu.addItem(.separator())
        item("Delete…") { [weak self, weak p] in
            guard self?.confirm("Delete “\(r.name)”?", "This can't be undone.") == true else { return }
            p?.routes.delete(r.id); self?.refresh()
        }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.width - 40, y: bounds.height / 2), in: self)
    }

    // MARK: Places

    private func placesTab(_ p: RoutePlannerController) -> [NSView] {
        var h: [AnyObject] = []
        let drop = button("Drop Pin on Map", &h, small: true) { [weak p] in p?.setPickMode(.dropPin) }
        let center = button("Pin at Map Center", &h, small: true) { [weak p] in
            guard let p else { return }
            p.addPlace(at: p.mapView.centerCoordinate)
        }
        let show = checkbox("Show on map", p.settings.showPlaces, &h) { [weak p] on in p?.updateDisplay { $0.showPlaces = on } }
        staticHandlers += h
        return [placesSearch, hstack([drop, center, show]),
                label("Places are saved on this Mac only (data/locations.json). Use them as starts, stops and destinations; drag a pin to move it while the planner is open.",
                      size: 11, color: .secondaryLabelColor, wrap: true),
                dynamicBox { [weak self] in self?.placeRows() ?? [] }]
    }

    private func placeRows() -> [NSView] {
        guard let p = planner else { return [] }
        var h: [AnyObject] = []
        var v: [NSView] = []
        if p.pickMode == .dropPin { v.append(label("Click the map to drop the pin. Esc cancels.", size: 11, color: .controlAccentColor)) }
        let list = p.places.search(placesSearch.stringValue)
        if list.isEmpty { v.append(label("No saved places yet.", size: 12, color: .secondaryLabelColor)) }
        var lastCategory: PlaceCategory?
        for l in list {
            if l.category != lastCategory && !l.favorite { v.append(sectionHeader(l.category.label)); lastCategory = l.category }
            let icon = NSImageView(image: NSImage(systemSymbolName: l.symbol, accessibilityDescription: nil) ?? NSImage())
            icon.contentTintColor = l.nsColor
            icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
            let name = label((l.favorite ? "★ " : "") + l.name, size: 12, weight: .medium)
            name.lineBreakMode = .byTruncatingTail
            name.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true
            let start = button("Start", &h, small: true) { [weak p] in p?.setStart(p!.waypoint(for: l)) }
            let more = iconButton("ellipsis.circle", "More", &h) { [weak self] in self?.placeMenu(l) }
            let r = hstack([icon, name, NSView(), start, more], spacing: 4)
            r.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
            v.append(r)
            if let a = l.address { v.append(label(a, size: 10.5, color: .secondaryLabelColor)) }
        }
        dynamicHandlers += h
        return v
    }

    private func placeMenu(_ l: SavedLocation) {
        guard let p = planner else { return }
        let menu = NSMenu()
        menuActions = []
        func item(_ title: String, _ block: @escaping () -> Void) {
            let i = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
            let a = MenuAction(block)
            i.target = a
            menuActions.append(a)
            menu.addItem(i)
        }
        item("Start Here") { [weak p] in p?.setStart(p!.waypoint(for: l)) }
        item("Add as Stop") { [weak p] in p?.addStop(p!.waypoint(for: l)) }
        item("Use as Destination") { [weak p] in p?.setDestination(p!.waypoint(for: l)) }
        menu.addItem(.separator())
        item(l.favorite ? "Remove from Favorites" : "Add to Favorites") { [weak p] in p?.places.update(l.id) { $0.favorite.toggle() } }
        item("Edit…") { [weak p] in p?.editPlace(l.id) }
        item("Show on Map") { [weak p] in p?.showPlace(l.id) }
        item("Move to Map Center") { [weak p] in
            guard let p else { return }
            p.places.move(l.id, to: p.mapView.centerCoordinate); p.lookUpAddress(l.id)
        }
        menu.addItem(.separator())
        item("Delete…") { [weak self, weak p] in
            guard self?.confirm("Delete “\(l.name)”?", "Routes that start there keep their points.") == true else { return }
            p?.places.delete(l.id)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.width - 40, y: bounds.height / 2), in: self)
    }

    // MARK: Save, export, dialogs

    func saveRoute() {
        guard let p = planner, p.current != nil else { return }
        let existing = p.openRouteID.flatMap { p.routes.route($0) }
        let name = NSTextField(string: existing?.name ?? defaultName(p))
        let notes = NSTextField(string: existing?.notes ?? p.current?.explanation ?? "")
        let collection = NSPopUpButton()
        collection.addItems(withTitles: ["No collection"] + p.routes.collections)
        if let c = existing?.collection, let i = p.routes.collections.firstIndex(of: c) { collection.selectItem(at: i + 1) }
        for f in [name, notes] { f.widthAnchor.constraint(equalToConstant: 300).isActive = true }
        let grid = NSGridView(views: [[NSTextField(labelWithString: "Name"), name],
                                      [NSTextField(labelWithString: "Description"), notes],
                                      [NSTextField(labelWithString: "Collection"), collection]])
        grid.rowSpacing = 8
        grid.frame = NSRect(x: 0, y: 0, width: 400, height: 90)
        let alert = NSAlert()
        alert.messageText = existing == nil ? "Save route" : "Save changes to “\(existing!.name)”?"
        alert.accessoryView = grid
        alert.addButton(withTitle: existing == nil ? "Save" : "Update")
        if existing != nil { alert.addButton(withTitle: "Save as New") }
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name
        let response = alert.runModal()
        let asNew: Bool
        switch response {
        case .alertFirstButtonReturn: asNew = existing == nil
        case .alertSecondButtonReturn where existing != nil: asNew = true
        default: return
        }
        let c = collection.indexOfSelectedItem > 0 ? p.routes.collections[collection.indexOfSelectedItem - 1] : nil
        let n = name.stringValue.trimmingCharacters(in: .whitespaces)
        p.saveCurrent(name: n.isEmpty ? defaultName(p) : n, notes: notes.stringValue, collection: c, asNew: asNew)
    }

    private func defaultName(_ p: RoutePlannerController) -> String {
        let start = p.waypoints.first?.name.map { " from \($0)" } ?? ""
        let what = p.showingWorkout ? p.workout.kind.label : p.activity == .bike ? "Ride" : "Run"
        return "\(what)\(start) · \(Fmt.distance(p.current?.stats.distance ?? 0))"
    }

    func exportRoute() {
        guard let p = planner, p.current != nil else { return }
        let name = p.openRouteID.flatMap { p.routes.route($0)?.name } ?? defaultName(p)
        guard let url = chooseGPX(name) else { return }
        do { try p.exportGPX(to: url, name: name) } catch { alert("Couldn't export the route", error.localizedDescription) }
    }

    private func chooseGPX(_ name: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = RouteExporter.fileName(name)
        panel.allowedContentTypes = [.init(filenameExtension: "gpx") ?? .xml]
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func ask(_ title: String, _ prompt: String, _ value: String) -> String? {
        let f = NSTextField(string: value)
        f.placeholderString = prompt
        f.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        let a = NSAlert()
        a.messageText = title
        a.accessoryView = f
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        return a.runModal() == .alertFirstButtonReturn ? f.stringValue.trimmingCharacters(in: .whitespaces) : nil
    }

    private func confirm(_ title: String, _ text: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        a.buttons[0].hasDestructiveAction = true
        return a.runModal() == .alertFirstButtonReturn
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}

// MARK: - Place editor

/// Popover form for a saved place: name, category, icon, color, position, address, notes, favorite.
final class PlaceEditorViewController: NSViewController {
    private var location: SavedLocation
    private weak var planner: RoutePlannerController?
    private let name = NSTextField()
    private let category = NSPopUpButton()
    private let icon = NSPopUpButton()
    private let color = NSColorWell()
    private let lat = NSTextField()
    private let lon = NSTextField()
    private let address = NSTextField()
    private let notes = NSTextField()
    private let favorite = NSButton(checkboxWithTitle: "Favorite", target: nil, action: nil)

    init(location: SavedLocation, planner: RoutePlannerController) {
        self.location = location
        self.planner = planner
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        name.stringValue = location.name
        category.addItems(withTitles: PlaceCategory.allCases.map(\.label))
        category.selectItem(at: PlaceCategory.allCases.firstIndex(of: location.category)!)
        category.target = self
        category.action = #selector(categoryChanged)
        for s in placeSymbols {
            icon.addItem(withTitle: "")
            icon.lastItem?.image = NSImage(systemSymbolName: s, accessibilityDescription: s)
            icon.lastItem?.representedObject = s
        }
        icon.selectItem(at: placeSymbols.firstIndex(of: location.symbol) ?? 0)
        color.color = location.nsColor
        lat.stringValue = String(format: "%.6f", location.lat)
        lon.stringValue = String(format: "%.6f", location.lon)
        address.stringValue = location.address ?? ""
        address.placeholderString = "Street address (looked up automatically)"
        notes.stringValue = location.notes
        notes.placeholderString = "Description"
        favorite.state = location.favorite ? .on : .off
        for f in [name, address, notes] { f.widthAnchor.constraint(equalToConstant: 240).isActive = true }
        for f in [lat, lon] { f.widthAnchor.constraint(equalToConstant: 110).isActive = true }

        let lookup = NSButton(title: "Look Up", target: self, action: #selector(lookUp))
        lookup.controlSize = .small
        let done = NSButton(title: "Done", target: self, action: #selector(done))
        done.keyEquivalent = "\r"
        let delete = NSButton(title: "Delete", target: self, action: #selector(deletePlace))
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Name"), name],
            [NSTextField(labelWithString: "Category"), category],
            [NSTextField(labelWithString: "Icon"), NSStackView(views: [icon, color])],
            [NSTextField(labelWithString: "Position"), NSStackView(views: [lat, lon])],
            [NSTextField(labelWithString: "Address"), address],
            [NSGridCell.emptyContentView, lookup],
            [NSTextField(labelWithString: "Notes"), notes],
            [NSGridCell.emptyContentView, favorite],
            [delete, done],
        ])
        grid.rowSpacing = 6
        grid.columnSpacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            grid.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            grid.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            grid.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),
        ])
        view = container
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(name)
        name.currentEditor()?.selectAll(nil)
    }

    @objc private func categoryChanged() {
        let c = PlaceCategory.allCases[category.indexOfSelectedItem]
        // Follow the category's look unless you'd picked your own.
        if location.symbol == location.category.symbol { icon.selectItem(at: placeSymbols.firstIndex(of: c.symbol) ?? 0) }
        if location.color == location.category.color { color.color = NSColor(hex: c.color)! }
        if name.stringValue == "New place" || name.stringValue == location.category.label { name.stringValue = c.label }
        location.category = c
        location.symbol = icon.selectedItem?.representedObject as? String ?? c.symbol
        location.color = color.color.hexString
    }

    @objc private func lookUp() {
        guard let p = planner else { return }
        apply()
        p.places.update(location.id) { $0.address = nil }
        p.lookUpAddress(location.id)
    }

    private func apply() {
        guard let p = planner else { return }
        let n = name.stringValue.trimmingCharacters(in: .whitespaces)
        let la = Double(lat.stringValue), lo = Double(lon.stringValue)
        p.places.update(location.id) { l in
            l.name = n.isEmpty ? "Unnamed place" : n
            l.category = PlaceCategory.allCases[category.indexOfSelectedItem]
            l.symbol = icon.selectedItem?.representedObject as? String ?? l.symbol
            l.color = color.color.hexString
            if let la, let lo, abs(la) <= 90, abs(lo) <= 180, la != l.lat || lo != l.lon {
                l.lat = la; l.lon = lo
            }
            let a = address.stringValue.trimmingCharacters(in: .whitespaces)
            l.address = a.isEmpty ? nil : a
            l.notes = notes.stringValue
            l.favorite = favorite.state == .on
        }
    }

    @objc private func done() {
        apply()
        view.window?.performClose(nil)
        dismiss(nil)
    }

    @objc private func deletePlace() {
        planner?.places.delete(location.id)
        dismiss(nil)
        view.window?.performClose(nil)
    }
}
