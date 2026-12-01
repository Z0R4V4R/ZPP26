import AppKit
import MapKit

/// Rounded translucent panel used for the legend and trail info card.
class FloatingPanel: NSVisualEffectView {
    let stack = NSStackView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 10
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Short line sample drawn in a trail style.
final class LineSwatch: NSView {
    let style: TrailStyle

    init(_ style: TrailStyle) {
        self.style = style
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 12))
        widthAnchor.constraint(equalToConstant: 26).isActive = true
        heightAnchor.constraint(equalToConstant: 12).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 3, y: bounds.midY))
        path.line(to: NSPoint(x: bounds.maxX - 3, y: bounds.midY))
        path.lineCapStyle = .round
        path.lineWidth = style.lineWidth
        if let dash = style.dashPattern?.map({ CGFloat($0.doubleValue) }) {
            path.setLineDash(dash, count: dash.count, phase: 0)
        }
        style.color.setStroke()
        path.stroke()
    }
}

/// How trail lines are colored: by trail type (the normal map) or by bike / foot access.
enum TrailColorMode: Int, CaseIterable {
    case type, bikeAccess, footAccess
    var label: String { self == .type ? "Trail type" : self == .bikeAccess ? "Bike access" : "Foot access" }
}

final class LegendView: FloatingPanel {
    var enabledLayers: Set<TrailLayer> = [] { didSet { rebuild() } }
    var colorMode = TrailColorMode.type { didSet { rebuild() } }
    var enabledAccess = Set(AccessLevel.allCases) { didSet { rebuild() } }
    var onToggle: ((TrailLayer, Bool) -> Void)?
    var onColorMode: ((TrailColorMode) -> Void)?
    var onAccessToggle: ((AccessLevel, Bool) -> Void)?
    private var layerForButton: [ObjectIdentifier: TrailLayer] = [:]
    private var accessForButton: [ObjectIdentifier: AccessLevel] = [:]

    private func rebuild() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        layerForButton.removeAll()
        accessForButton.removeAll()

        let title = NSTextField(labelWithString: "Marin Trail Project")
        title.font = .boldSystemFont(ofSize: 13)
        let mode = NSPopUpButton()
        mode.addItems(withTitles: TrailColorMode.allCases.map { "Color: " + $0.label })
        mode.selectItem(at: colorMode.rawValue)
        mode.controlSize = .small
        mode.font = .systemFont(ofSize: 11)
        mode.target = self
        mode.action = #selector(modeChanged(_:))
        mode.toolTip = "Color trails by type, or compare bike and foot access classifications"
        stack.addArrangedSubview(NSStackView(views: [title, NSView(), mode]))
        if colorMode != .type { return buildAccessLegend() }
        let hint = NSTextField(labelWithString: "Solid = bikes allowed · Dotted = no bikes")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        stack.addArrangedSubview(hint)
        stack.setCustomSpacing(10, after: hint)

        for layer in TrailLayer.allCases {
            let box = NSButton(checkboxWithTitle: layer.title, target: self, action: #selector(toggled(_:)))
            box.state = enabledLayers.contains(layer) ? .on : .off
            box.font = .systemFont(ofSize: 12, weight: .medium)
            layerForButton[ObjectIdentifier(box)] = layer
            stack.addArrangedSubview(box)

            let swatches = NSStackView()
            swatches.spacing = 4
            swatches.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
            for (style, label) in layer.legendSwatches {
                swatches.addArrangedSubview(LineSwatch(style))
                if !label.isEmpty {
                    let l = NSTextField(labelWithString: label)
                    l.font = .systemFont(ofSize: 11)
                    l.textColor = .secondaryLabelColor
                    swatches.addArrangedSubview(l)
                    swatches.setCustomSpacing(10, after: l)
                }
            }
            stack.addArrangedSubview(swatches)
            stack.setCustomSpacing(9, after: swatches)
        }
    }

    @objc private func toggled(_ sender: NSButton) {
        guard let layer = layerForButton[ObjectIdentifier(sender)] else { return }
        onToggle?(layer, sender.state == .on)
    }

    @objc private func modeChanged(_ sender: NSPopUpButton) {
        onColorMode?(TrailColorMode(rawValue: sender.indexOfSelectedItem) ?? .type)
    }

    @objc private func accessToggled(_ sender: NSButton) {
        guard let level = accessForButton[ObjectIdentifier(sender)] else { return }
        onAccessToggle?(level, sender.state == .on)
    }

    /// Access classes with their evidence; untick one to hide those trails. Long dashes = set by you.
    private func buildAccessLegend() {
        let bike = colorMode == .bikeAccess
        let hint = NSTextField(wrappingLabelWithString: bike
            ? "Bike access for every mapped trail. Long dashes = access you set in edit mode, not OSM data."
            : "Access on foot for every mapped trail. Long dashes = set by you.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = 300
        stack.addArrangedSubview(hint)
        let rows: [(AccessLevel, String)] = bike ? [
            (.confirmed, "Confirmed: OSM bicycle=yes/designated/permissive"),
            (.assumed, "Assumed open: no bicycle tag (fire roads)"),
            (.uncertain, "Uncertain: no bicycle tag (map treats as no bikes)"),
            (.prohibited, "Hiking only: bicycle=no, or informal trail"),
            (.closed, "Temporarily closed (marked by you)"),
        ] : [
            (.confirmed, "Confirmed: OSM foot=yes/designated"),
            (.assumed, "Open by default: no foot tag"),
            (.uncertain, "Uncertain: informal (unofficial) trail"),
            (.prohibited, "Not allowed: foot=no/private"),
            (.closed, "Temporarily closed (marked by you)"),
        ]
        for (level, text) in rows {
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(accessToggled(_:)))
            box.state = enabledAccess.contains(level) ? .on : .off
            accessForButton[ObjectIdentifier(box)] = level
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 11)
            let row = NSStackView(views: [box, LineSwatch(.access(level, byUser: false)), label])
            row.spacing = 5
            stack.addArrangedSubview(row)
        }
        let user = NSStackView(views: [LineSwatch(.access(.confirmed, byUser: true)), {
            let l = NSTextField(labelWithString: "Set by you in edit mode (any color)")
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            return l
        }()])
        user.edgeInsets = NSEdgeInsets(top: 2, left: 22, bottom: 0, right: 0)
        stack.addArrangedSubview(user)
        let note = NSTextField(wrappingLabelWithString: "Trail-type layer switches still apply. Switch back to “Color: Trail type” to change them.")
        note.font = .systemFont(ofSize: 10.5)
        note.textColor = .tertiaryLabelColor
        note.preferredMaxLayoutWidth = 300
        stack.addArrangedSubview(note)
    }
}

final class TrailInfoCard: FloatingPanel {
    var trail: LoadedTrail?
    var onClose: (() -> Void)?

    func show(_ trail: LoadedTrail, segments: [LoadedTrail]) {
        self.trail = trail
        isHidden = false
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let t = trail.trail

        let name = NSTextField(labelWithString: t.name ?? "Unnamed trail")
        name.font = .boldSystemFont(ofSize: 15)
        name.lineBreakMode = .byTruncatingTail
        let close = NSButton(title: "✕", target: self, action: #selector(closeTapped))
        close.isBordered = false
        let header = NSStackView(views: [name, NSView(), close])
        header.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        let typeRow = NSStackView(views: [LineSwatch(t.style), label(t.style.description, size: 12)])
        typeRow.spacing = 6
        stack.addArrangedSubview(typeRow)
        let bike = t.bikeAccess, foot = t.footAccess
        let access = NSTextField(wrappingLabelWithString: "Bikes: \(bike.level.label) — \(bike.reason)\nOn foot: \(foot.level.label) — \(foot.reason)")
        access.font = .systemFont(ofSize: 11)
        access.textColor = .secondaryLabelColor
        access.preferredMaxLayoutWidth = 270
        stack.addArrangedSubview(access)

        if t.cat == .singletrack, let diff = t.diff {
            var text = "Difficulty: \(diff.label)"
            switch t.diffSrc {
            case "rated": text += " (rated)"
            case "grade": text += " (estimated from grade)"
            case "user": text += " (set by you)"
            default: text += " (unrated)"
            }
            stack.addArrangedSubview(label(text, size: 12))
            if let g = t.grade {
                stack.addArrangedSubview(label("Steep sections: ~\(Int(g.rounded()))% grade", size: 12))
            }
        }

        let meters = segments.reduce(0) { $0 + $1.trail.len }
        let miles = Double(meters) / 1609.34
        stack.addArrangedSubview(label(String(format: "Length: %.2f mi", miles), size: 12))
        stack.addArrangedSubview(label(TrailStore.climb(segments)?.summary ?? "Elevation gain: calculating…", size: 12))
        if let surface = t.surface {
            stack.addArrangedSubview(label("Surface: \(surface.replacingOccurrences(of: "_", with: " "))", size: 12))
        }
        let osm = label("OSM way \(t.id)", size: 10)
        osm.textColor = .tertiaryLabelColor
        stack.addArrangedSubview(osm)
    }

    private func label(_ s: String, size: CGFloat) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: size)
        return l
    }

    @objc private func closeTapped() { onClose?() }
}

/// Edit-mode panel: attributes and tools for the selected segment.
final class EditPanel: FloatingPanel, NSTextFieldDelegate {
    var onRename: ((String?, _ wholeTrail: Bool) -> Void)?
    var onCategory: ((TrailCategory) -> Void)?
    var onDifficulty: ((Difficulty) -> Void)?
    var onLegal: ((Bool) -> Void)?
    var onClosed: ((Bool) -> Void)?
    var onSplit: (() -> Void)?
    var onJoin: (() -> Void)?
    var onExtend: (() -> Void)?
    var onNewTrail: (() -> Void)?
    var onDelete: (() -> Void)?

    private let nameField = NSTextField()
    private let renameAll = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let categoryPopup = NSPopUpButton()
    private let difficultyPopup = NSPopUpButton()
    private let legalBox = NSButton(checkboxWithTitle: "Bikes allowed", target: nil, action: nil)
    private let closedBox = NSButton(checkboxWithTitle: "Temporarily closed", target: nil, action: nil)
    private let splitButton = NSButton(title: "Split", target: nil, action: nil)
    private let joinButton = NSButton(title: "Join", target: nil, action: nil)
    private let extendButton = NSButton(title: "Extend", target: nil, action: nil)
    private let deleteButton = NSButton(title: "Delete", target: nil, action: nil)
    private let newTrailButton = NSButton(title: "New Trail", target: nil, action: nil)
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let climbLabel = NSTextField(labelWithString: "")
    private var editorRows: [NSView] = []
    private var shownName: String?

    static let defaultHint = "Drag dots to reshape · drag a small dot to add a point · ⌥-click a dot to remove it · ⇧-click to select more · ⌘Z undo"
    static let multiHint = "⇧-click to add or remove segments · Delete key removes them all · ⌘Z undo"
    static let emptyHint = "Click any trail segment to edit it. ⇧-click to select several. New Trail draws one from scratch."
    static let extendHint = "Click the map to add points to the nearer end. Clicks on another trail connect to it. ⌘Z removes the last point · Return or Esc when done."
    static let drawHint = "Click the map to place the new trail's first point. Clicks on another trail connect to it. Esc cancels."

    override init(frame: NSRect) {
        super.init(frame: frame)
        let title = NSTextField(labelWithString: "Edit Trails")
        title.font = .boldSystemFont(ofSize: 14)
        stack.addArrangedSubview(title)

        nameField.placeholderString = "Trail name"
        nameField.delegate = self
        nameField.target = self
        nameField.action = #selector(nameCommitted)
        renameAll.font = .systemFont(ofSize: 11)

        categoryPopup.addItems(withTitles: TrailCategory.allCases.map(\.label))
        categoryPopup.target = self
        categoryPopup.action = #selector(categoryChanged)
        difficultyPopup.addItems(withTitles: Difficulty.allCases.map(\.label))
        difficultyPopup.target = self
        difficultyPopup.action = #selector(difficultyChanged)
        legalBox.target = self
        legalBox.action = #selector(legalChanged)
        closedBox.target = self
        closedBox.action = #selector(closedChanged)
        closedBox.toolTip = "Closed trails are drawn gray in the access view and never used by the route planner"

        for (button, action) in [(splitButton, #selector(splitTapped)), (joinButton, #selector(joinTapped)),
                                 (extendButton, #selector(extendTapped)), (deleteButton, #selector(deleteTapped)),
                                 (newTrailButton, #selector(newTrailTapped))] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
        }
        splitButton.toolTip = "Then click a point on the highlighted segment to cut it in two"
        joinButton.toolTip = "Then click another segment to connect it to this one"
        extendButton.toolTip = "Then click the map to add points to the nearer end of this segment"
        newTrailButton.toolTip = "Click the map point by point to draw a trail that isn't on the map"

        for l in [detailLabel, climbLabel] {
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
        }
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.preferredMaxLayoutWidth = 232

        editorRows = [
            nameField, renameAll,
            row("Type", categoryPopup),
            row("Difficulty", difficultyPopup),
            NSStackView(views: [legalBox, closedBox]),
            NSStackView(views: [splitButton, joinButton, extendButton]),
            detailLabel,
            climbLabel,
        ]
        editorRows.forEach(stack.addArrangedSubview)
        // Delete sits next to New Trail, which stays visible when nothing is selected.
        stack.addArrangedSubview(NSStackView(views: [newTrailButton, deleteButton]))
        stack.addArrangedSubview(hintLabel)
        nameField.widthAnchor.constraint(equalToConstant: 232).isActive = true
        show([])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func row(_ title: String, _ control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12)
        label.widthAnchor.constraint(equalToConstant: 64).isActive = true
        return NSStackView(views: [label, control])
    }

    /// Shows the selected segments. Changes made in the panel apply to all of them.
    func show(_ trails: [Trail], sameNameCount: Int = 0) {
        (editorRows + [deleteButton]).forEach { $0.isHidden = trails.isEmpty }
        guard let t = trails.first else {
            setHint(Self.emptyHint)
            return
        }
        let single = trails.count == 1
        /// The value shared by every selected segment, or nil if they differ.
        func common<T: Equatable>(_ value: (Trail) -> T) -> T? {
            trails.allSatisfy { value($0) == value(t) } ? value(t) : nil
        }
        shownName = common { $0.name } ?? nil
        nameField.stringValue = shownName ?? ""
        nameField.placeholderString = single ? "Trail name" : "Name all \(trails.count) segments"
        renameAll.title = "Rename all \(sameNameCount + 1) connected segments"
        renameAll.isHidden = !single || sameNameCount == 0
        renameAll.state = .on
        categoryPopup.selectItem(at: common(\.cat).flatMap { TrailCategory.allCases.firstIndex(of: $0) } ?? -1)
        difficultyPopup.selectItem(at: Difficulty.allCases.firstIndex(of: common { $0.diff ?? .intermediate } ?? .intermediate)!)
        difficultyPopup.isEnabled = trails.allSatisfy { $0.cat == .singletrack }
        legalBox.allowsMixedState = !single
        legalBox.state = common(\.legal).map { $0 ? .on : .off } ?? .mixed
        legalBox.isEnabled = trails.contains { $0.cat != .walkway }
        closedBox.allowsMixedState = !single
        closedBox.state = common { $0.closed ?? false }.map { $0 ? .on : .off } ?? .mixed
        splitButton.isEnabled = single
        joinButton.isEnabled = single
        extendButton.isEnabled = single
        let miles = Double(trails.reduce(0) { $0 + $1.len }) / 1609.34
        if single {
            detailLabel.stringValue = String(format: "%.2f mi · %d points · ", miles, t.pts.count / 2)
                + (t.isOSM ? "OSM way \(t.id)" : "created by you")
        } else {
            detailLabel.stringValue = String(format: "%d segments selected · %.2f mi", trails.count, miles)
        }
        setHint(single ? Self.defaultHint : Self.multiHint)
    }

    /// The selected segment's climbing. Updated on its own so a name being typed isn't disturbed.
    func setClimb(_ climb: Climb?, single: Bool) {
        climbLabel.isHidden = !single
        climbLabel.stringValue = climb?.summary ?? "Elevation gain: calculating…"
    }

    func setHint(_ text: String) { hintLabel.stringValue = text }

    /// While adding points, the active tool's button becomes "Done".
    func setToolState(extending: Bool, drawing: Bool) {
        extendButton.title = extending && !drawing ? "Done" : "Extend"
        newTrailButton.title = drawing ? "Done Drawing" : "New Trail"
    }

    func focusName() { window?.makeFirstResponder(nameField) }

    @objc private func nameCommitted() {
        let new = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        let name = new.isEmpty ? nil : new
        guard name != shownName else { return }
        shownName = name
        onRename?(name, !renameAll.isHidden && renameAll.state == .on)
    }

    func controlTextDidEndEditing(_ obj: Notification) { nameCommitted() }

    @objc private func categoryChanged() { onCategory?(TrailCategory.allCases[categoryPopup.indexOfSelectedItem]) }
    @objc private func difficultyChanged() { onDifficulty?(Difficulty.allCases[difficultyPopup.indexOfSelectedItem]) }
    @objc private func legalChanged() {
        if legalBox.state == .mixed { legalBox.state = .on }
        onLegal?(legalBox.state == .on)
    }
    @objc private func closedChanged() {
        if closedBox.state == .mixed { closedBox.state = .on }
        onClosed?(closedBox.state == .on)
    }
    @objc private func splitTapped() { onSplit?() }
    @objc private func joinTapped() { onJoin?() }
    @objc private func extendTapped() { onExtend?() }
    @objc private func newTrailTapped() { onNewTrail?() }
    @objc private func deleteTapped() { onDelete?() }
}

/// A draggable point on the segment being edited.
final class VertexAnnotation: NSObject, MKAnnotation {
    enum Kind { case vertex, endpoint, midpoint }
    @objc dynamic var coordinate: CLLocationCoordinate2D
    let kind: Kind
    /// Vertex index, or for a midpoint the index of the vertex before it. Updated when a handle is reused.
    var index: Int

    init(_ coordinate: CLLocationCoordinate2D, kind: Kind, index: Int) {
        self.coordinate = coordinate
        self.kind = kind
        self.index = index
    }

    static func image(for kind: Kind) -> NSImage {
        let size: CGFloat = kind == .endpoint ? 13 : kind == .vertex ? 10 : 8
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            switch kind {
            case .endpoint: NSColor.systemOrange.setFill()
            case .vertex: NSColor.white.setFill()
            case .midpoint: NSColor.white.withAlphaComponent(0.55).setFill()
            }
            circle.fill()
            NSColor.black.withAlphaComponent(kind == .midpoint ? 0.4 : 0.85).setStroke()
            circle.lineWidth = 1.5
            circle.stroke()
            return true
        }
    }
}

/// Cheat sheet of every mouse and keyboard control, shown from the ☰ button.
final class ControlsViewController: NSViewController {
    static let sections: [(String, [(String, String)])] = [
        ("Moving around", [
            ("Two-finger scroll", "Zoom in/out around the pointer"),
            ("Pinch", "Zoom"),
            ("Click and drag", "Pan the map"),
            ("Click a trail", "Show name, legality, difficulty, length"),
            ("Esc", "Close the trail card"),
        ]),
        ("Editing", [
            ("⌘E", "Turn edit mode on or off"),
            ("Click a trail", "Select that segment"),
            ("⇧-click", "Add or remove segments from the selection"),
            ("Delete", "Delete the selected segments"),
            ("Drag a white dot", "Move a point"),
            ("Drag a small dot", "Add a point"),
            ("⌥-click a dot", "Remove a point"),
            ("Return", "Rename (in the name field)"),
            ("Split, then click", "Cut the segment at that spot"),
            ("Join, then click", "Connect another segment"),
            ("Extend, then click", "Add points to the nearer end"),
            ("New Trail, then click", "Draw a new trail point by point"),
            ("Return", "Finish Extend or New Trail"),
            ("Esc", "Cancel or finish a tool, or clear the selection"),
            ("⌘Z", "Undo"),
        ]),
        ("Route planner", [
            ("⌘R", "Open or close the Route Planner"),
            ("Click the map", "Set the start, then add stops / destination"),
            ("◎, then click", "Set the start, a stop or the destination there"),
            ("Drag a numbered point", "Move it; the route recalculates"),
            ("Drag the route line", "Add a stop there"),
            ("⌥-click a point", "Remove it"),
            ("Right-click the map", "Start / stop / destination here, save a place"),
            ("Click a saved place", "Use it in the route, or edit it"),
            ("Drag a saved place", "Move it (while planning)"),
            ("Hover the route", "Show that spot on the elevation profile"),
            ("Hover the profile", "Show that spot on the map"),
            ("Return in the description", "Generate routes from it"),
            ("⌘S / ⇧⌘E", "Save the route / export GPX"),
            ("⌘Z", "Undo the last route change"),
            ("Esc", "Stop picking a point on the map"),
        ]),
    ]

    override func loadView() {
        let grid = NSGridView(numberOfColumns: 2, rows: 0)
        grid.columnSpacing = 14
        grid.rowSpacing = 4
        for (title, rows) in Self.sections {
            let header = NSTextField(labelWithString: title)
            header.font = .boldSystemFont(ofSize: 13)
            let headerRow = grid.addRow(with: [header])
            headerRow.mergeCells(in: NSRange(location: 0, length: 2))
            headerRow.topPadding = grid.numberOfRows > 1 ? 12 : 0
            headerRow.bottomPadding = 2
            for (keys, action) in rows {
                let k = NSTextField(labelWithString: keys)
                k.font = .systemFont(ofSize: 12, weight: .medium)
                let a = NSTextField(labelWithString: action)
                a.font = .systemFont(ofSize: 12)
                a.textColor = NSColor(white: 0.35, alpha: 1)
                grid.addRow(with: [k, a])
            }
        }
        grid.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            grid.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            grid.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            grid.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),
        ])
        view = container
    }
}

/// Lines drawn in screen space over the map: the dashed next-point preview and the vertex-drag preview.
/// Adding or removing a MapKit overlay re-renders map tiles, which is far too slow to do on every mouse move.
final class PreviewLineView: NSView {
    weak var mapView: MKMapView?
    var coordinates: [CLLocationCoordinate2D] = [] { didSet { needsDisplay = true } }
    var dashed = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let mapView, coordinates.count >= 2 else { return }
        let path = NSBezierPath()
        for (i, c) in coordinates.enumerated() {
            let p = convert(mapView.convert(c, toPointTo: mapView), from: mapView)
            if i == 0 { path.move(to: p) } else { path.line(to: p) }
        }
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        if dashed {
            NSColor.systemOrange.setStroke()
            path.lineWidth = 2.5
            path.setLineDash([6, 4], count: 2, phase: 0)
        } else {
            NSColor.systemRed.setStroke()
            path.lineWidth = 3
        }
        path.stroke()
    }
}
