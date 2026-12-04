# Marin Trail Project — notes for the next session

The app was originally called **Vertebrae**. User-visible names were changed to "Marin Trail Project" on 2026-10-12.
All internal names were changed on 2026-12-01:
- the executable is `MarinTrailProject`
- the bundle id is `com.marintrailproject.mtbmap`
- the Info.plist key is `MarinTrailProjectDir`
- the env vars are `MARINTRAIL_*`
- the Application Support fallback folder is `Marin Trail Project`
- the window autosave name is `MarinTrailMain` (the saved frame was copied over from the old bundle id's defaults)

The project folder is `~/Game Projects/ZPP26/Marin Trail Projects` (moved from `~/Desktop` on 2026-12-01; any app
built before the move still points at the old path, so rebuild). The path has spaces, so quote it in shell commands.
A trail the user named "vertebrae" in `data/edits.json` is user data. Leave it alone.

## Where we left off (2026-12-01) — read this first

- **Just built:** the Route Planner (see its section below). 150/150 self-test checks pass. The user has tried it
  and reported one bug, now fixed: **Recalculate** ignored the target distance (see the Recalculate bullet below).
- **The running app may be stale.** The `build/` app was built at 12:03, *before* the Recalculate fix. Ask the user
  to save any open route and quit, then `./build.sh --run`. Don't `pkill` it yourself: unsaved planner state
  (waypoints, unsaved routes) would be lost.
- **Not verified by eye yet. Ask the user, or check in a real window:**
  - Waypoint badges (S / 1 / F), mile markers, the "×6" repeat label and saved-place pins on the map. Annotation
    views don't show up in `cacheDisplay` snapshots, so these have never been seen, only tested by hit position.
  - Ordinary map panning while the planner is open: `gestureRecognizerShouldBegin` now defers to
    `planner.canBeginDrag`. Synthetic events can't test real panning.
  - Address search (`MKLocalSearch`) and reverse geocoding for pins (`CLGeocoder`). They need the network and
    aren't in the self-test.
  - The place editor popover, Save dialog and library ⋯ menus. They're built but never clicked through.
- **Open ideas, nothing promised:**
  - Service roads (parking-lot access) for trailheads.
  - Should editing a target distance in Preferences re-plan right away? Today it only happens on Recalculate or
    Generate.
  - GPX import.
  - An AI `RouteRequestInterpreter`.
- **Working with this user:**
  - They sometimes run a second Claude session on this project at the same time. On 2026-12-01 one was adding
    trail climbing while this one started. Before editing, check `ListAgents` and file mtimes. If another session
    is busy on the same files, stop and ask; there's no git to merge with.
  - They moved the project folder mid-session, and the working directory changed under us. If paths break,
    re-check where the project is.
  - The user's spec said "56 existing self-tests". The real count was 63 by then. Report real numbers.
- **Backup** of the sources from before the planner: `.build/backup-before-route-planner-20261201-105831/`
  (gitignored). There's no git repo, so make a backup like it before big changes.

Mountain bike trail map for Marin County, CA. Native **macOS AppKit + MapKit** app (Apple Maps,
no API key), written in Swift and built with `swiftc`. There is no Xcode project and no SwiftPM.
`README.md` is the user-facing guide (map key, controls, editing, route planner). This file covers how the
project works and why. The **Route Planner** (added 2026-12-01) has its own section below.

## Commands

```sh
./build.sh --run                   # build "build/Marin Trail Project.app" and open it
./tests/run_selftest.sh            # end-to-end self-test (opens a window ~15 s, prints PASS/FAIL)
./tools/update_data.sh [--refresh] # rebuild Resources/trails.json + roads.json (--refresh re-downloads OSM)
./tools/make_icon.sh               # regenerate Resources/AppIcon.icns from the contour image
```

Before relaunching, run `pkill -x MarinTrailProject; sleep 1`. Running `open` immediately after
`pkill` fails with error -600.

## Environment gotchas

- **Only Command Line Tools are installed, not Xcode.** `xcodebuild` doesn't work.
- **This CLT has a bug that breaks every `import Foundation`** (`redefinition of module 'SwiftBridging'`).
  Always compile through `tools/swiftc.sh`, which hides the duplicate modulemap with a VFS
  overlay. Never call `swiftc` directly, and never edit `/Library/Developer/CommandLineTools`.
- **There's no screen-recording permission,** so `screencapture` only captures the wallpaper. To see the UI:
  - Run the self-test with `MARINTRAIL_SNAPSHOT=/tmp/x.png ./tests/run_selftest.sh`. This renders the window, but map tiles come out blank.
  - `MARINTRAIL_PLANNER_SNAPSHOT=/tmp/x.png ./tests/run_selftest.sh` generates a ride with the planner open, waits
    4 s, then snapshots. Map tiles, trail overlays and the route line *do* render that way, but annotation views
    (badges, pins) don't. Read the PNG with the Read tool to look at it.
  - Or draw trails onto an `MKMapSnapshotter` image in a small throwaway tool.
  - For headless engine checks (timings, routes, parser), compile `Sources/*.swift` minus `main.swift` with a scratch
    `main.swift` in `.build/scratch/`. It loads trails.json/roads.json itself, since `Bundle.main` has no resources there.
- **Python 3.9 has no PIL or numpy.** Do image and pixel work in Swift (CoreGraphics/ImageIO).
- The user's Mac is in Dark Mode. The window is forced to `.aqua` so black (hard) trails stay readable.

## Layout

| Path | What it is |
|---|---|
| `Sources/main.swift` | NSApplication setup, window, menus (File/Edit/Window), `#if SELFTEST` hook |
| `Sources/MapViewController.swift` | Map, overlays, clicks, view-mode info card, **edit mode** (tools, vertex dragging), menu actions |
| `Sources/TrailData.swift` | `Trail` model, `LoadedTrail` (polyline + map points), `TrailStore` (queries, edits, undo, persistence) |
| `Sources/TrailStyle.swift` | Colors, dotted/solid, widths, draw order, legend layers |
| `Sources/TrailMapView.swift` | `MKMapView` subclass: scroll wheel = zoom around the cursor (Google Maps style) |
| `Sources/Panels.swift` | Legend, info card, `EditPanel`, `VertexAnnotation` handle images, `ControlsViewController` (☰ cheat sheet; **update it when adding a control**) |
| `tools/build_trail_data/main.swift` | OSM Overpass download, classification, grade-based difficulty → `Resources/trails.json` |
| `tools/make_icon.swift` | Turns `Resources/icon/topo-original.png` into the blue/green contour icon |
| `Sources/RouteModels.swift` | Planner model: activities, styles, `RoutePreferences`, access rules (`Trail.bikeAccess/footAccess`), `PlannedRoute`, `RouteAnalyzer` (stats + smoothed profile), `Fmt` units, `PlannerFiles` |
| `Sources/RoutingGraph.swift` | `Road`, `WayInfo`, graph build (nodes, edges, edit attachment, ≤8 m links), snapping, A*, Dijkstra trees, `CostModel` |
| `Sources/RouteGenerator.swift` | `RouteEngine` (background queue, graph lifecycle), manual routes, loops, out & back, stretch-to-target, scoring, explanations |
| `Sources/RouteRequestParser.swift` | `RouteRequestInterpreter` protocol + local `RuleBasedInterpreter` (natural language → constraints) |
| `Sources/WorkoutBuilder.swift` | `WorkoutPlan`/`WorkoutBlock`; intervals (lap or continuous), hill search, custom blocks |
| `Sources/RouteStore.swift` | Saved routes, collections, `PlannerSettings`, trail-change fingerprints (`TrailRef`) |
| `Sources/LocationStore.swift` | Saved places (`SavedLocation`, categories, symbols, colors) |
| `Sources/RouteExporter.swift` | GPX 1.1 export |
| `Sources/RoutePlanner.swift` | `RoutePlannerController`: planner state, map drawing (`RouteLine`, arrows renderer, markers, pins), clicks/drags/hover, search, NL, save/open |
| `Sources/RoutePlannerPanel.swift` | Sidebar (Plan / Workout / Saved / Places tabs) and the place editor popover |
| `Sources/ElevationProfileView.swift` | Interactive elevation profile |
| `tests/SelfTest.swift` | Synthetic-event end-to-end tests, compiled only with `-D SELFTEST` |
| `tests/RoutePlannerTests.swift` | Route planner tests (synthetic graph rules + real-data UI), chained after SelfTest |
| `Resources/roads.json` | Streets for routing (from the cached town query), written by the data builder |
| `data/routes.json`, `data/locations.json`, `data/route-preferences.json` | **The user's saved routes, places and planner settings. Never delete or overwrite.** |
| `data/edits.json` | **The user's trail edits. Never delete or overwrite.** |
| `data/merges.json` | Joins the data builder has made. Keep it next to edits.json; deleting it can strand edits on joined trails |
| `data/cache/` | Cached Overpass response and elevation tiles (gitignored) |

## Data pipeline (tools/build_trail_data/main.swift)

- **Source:** OSM Overpass, `highway ~ path|footway|bridleway|track|cycleway` inside the Marin County admin area.
  - Retries across mirrors, because overpass-api.de often returns 504.
  - The response is cached in `data/cache/overpass.json`.
- **Classification:**
  - `track` → fire road.
  - Paved `cycleway`, or a paved path with `bicycle=yes|designated|permissive` → paved bike path.
  - Other paved paths → walkway.
  - Unpaved path/footway/bridleway → singletrack.
  - **City trail** (teal): singletrack/walkway that is 30–600 m long, has both ends ≤20 m from a street, and either
    is ≥50% inside `landuse=residential` or stays ≤60 m from streets with one end on a residential street (names
    containing "Trail"/"Road" excluded from that branch). "SLP" names (Mill Valley Steps, Lanes & Paths) always count;
    names totalling >1.5 km never do. Streets + landuse come from a second query cached in `data/cache/overpass-town.json`.
    OSM residential landuse in Marin is patchy, hence the street-distance fallback. ~340 segments.
  - **Bike-legal only if `bicycle` is yes/designated/permissive and the trail isn't `informal=yes`.** A missing tag counts as no bikes, the safe default in Marin.
  - Dropped entirely: `access=private|no` (unless bike or foot is explicitly allowed), sidewalks and crossings.
- **Tidy (after classification):** never touches ids in `data/edits.json` (read-only there).
  1. Replays every join recorded in `data/merges.json` (merged id → OSM way ids). **Required:** otherwise
     editing a joined trail would protect its id next build, and its old pieces would reappear under the edit.
  2. A short (≤300 m) unnamed piece with the same named trail at both ends takes that name.
  3. Pieces with the same name, type and bike access that meet end to end are joined (lowest id, hardest rating,
     difficulty re-estimated from the whole line). Unnamed pieces join only at nodes where nothing else meets.
  4. Unnamed dead-end stubs under 25 m are dropped unless the open end is within 10 m of a street (trailhead access).
  - Result: 7,235 → ~4,975 segments. Endor went from 5 pieces to 1. Builds are stable from the second run on.
  - Node keys pack lat/lon into an Int64. Use `UInt32(bitPattern:)` for the negative longitude, or keys collide.
  - Don't rebuild data while the app is open with unsaved assumptions: the running app has the old ids. Quit it first.
- **Difficulty (singletrack only):**
  - Uses `mtb:scale:imba` or `mtb:scale` when present. Only about 70 ways have one.
  - Otherwise it's estimated from grade using AWS Terrarium tiles at z13: the 85th-percentile grade over 60 m windows. Under 8% (with a low average) is easy, under 16% is intermediate, anything steeper is hard.
  - `diffSrc` records the source: `rated`, `grade`, `default`, or `user`.
- **Climbing (all trails):** `up`/`down` = meters climbed/descended in the order the points are drawn,
  from `elevationChange` in `Sources/Elevation.swift`: 20 m samples, 2 m hysteresis against tile noise.
  - That file (LatLon, distance, resample, `ElevationSource`) is shared by the app and the builder. That's why the
    builder lives at `tools/build_trail_data/main.swift`: compiling two files needs the top-level code in main.swift.
  - The builder computes on the 5-decimal rounded points, so the app gets identical numbers for unchanged shapes.
  - Reversing a line swaps up/down within ~1% (samples land at different spots from each end).
- **Route planner fields (2026-12-01):** each trail also carries the raw OSM `bike` (bicycle=*), `foot`, `informal`,
  `oneway`, `onewayBike` (oneway:bicycle; 0 = exempt) and `bridge` (bridge/tunnel) tags, omitted when absent.
  Joined segments keep a one-way tag only if every piece agrees after chaining (pieces can be flipped).
  The builder also writes `Resources/roads.json` (9,318 streets from `overpass-town.json`, private/no-access dropped).
  Adding these changed no existing field and no id (verified by diffing the old and new trails.json).
- **Output:** about 4,975 segments. Coordinates are flattened `[lat, lon, …]` rounded to 5 decimals.

## Why AllTrails, Trailforks, RidePal and Strava aren't used

The user originally asked to pull trails from all four. Here's what was explained to them:

- AllTrails and Strava don't allow scraping and have no public trail API.
- Trailforks needs an approved API key.
- "RidePal" is unclear.

OSM is the only source. Adding Trailforks difficulty ratings is open if the user gets a key.

## Climbing in the app

- `Trail.coordinates`' setter clears `up`/`down`. `TrailStore.fillElevation()` (after load, commit and undo) computes
  missing ones on a background queue. Results aren't undo steps, and they're dropped if the shape changed meanwhile.
  Edits saved before climbing existed borrow the base numbers when `pts` are unchanged.
- Tiles come from `TrailStore.cacheURL`: the project's `data/cache` (or `MARINTRAIL_CACHE_DIR`, which the self-test
  sets), else `~/Library/Application Support/Marin Trail Project/cache`. Missing tiles download from AWS.
  Failures are remembered per shape, so an offline app doesn't retry after every edit.
- `TrailStore.climb(segments)` chains a trail's segments into one direction (nearest-end walk, two passes so it
  starts at a true end; Matt Davis has a 630 m gap at Pantoll) and returns `gain = max(up, down)`.
  The card shows just "Elevation gain: N ft". On 2026-12-01 the user rejected a two-direction line with
  compass headings as confusing, so keep it to one number.
- **Units gotcha:** `MKMapPoint.distance(to:)` returns meters; map-point tolerances must be converted.
  Split's vertex snap had this wrong until 2026-12-01.

## Route planner (2026-12-01)

The user asked for a full route planner, workout builder and saved routes/places. Decisions that matter:

- **Separate from editing.** `toggleRoutePlanner` turns edit mode off and vice versa. The planner only reads
  `TrailStore`: `RouteEngine.update(trails:)` snapshots `store.trails` and rebuilds the graph on the
  `route-planner` queue whenever `TrailStore.revision` changes (bumped in `setTrails`, not by background climbing).
  A self-test asserts the trails are identical after all planner tests.
- **Graph (RoutingGraph.build, ~90 ms):** 21k nodes, 26k edges. Nodes are vertices shared by ≥2 lines (key =
  lat/lon ×1e5, same trick as the builder) plus line ends, so mid-segment junctions work and lines that merely
  cross (bridges, tunnels) never connect. Your edited/new trails (`edited == true` or id < 0) attach where a point
  is ≤3 m from another line (edit mode snaps by projection, which shares no vertex). Dangling trail ends ≤8 m
  from a non-bridge line get a `connector` edge (721 in the data). Measured: 91% of trail length connects with
  shared vertices alone, 93% with ≤8 m links; longer thresholds add little and risk false links.
- **Elevation per edge:** ~20 m samples from the same Terrarium tiles (own `ElevationSource` on the routing queue,
  since it isn't thread-safe). First cold run downloaded the missing street tiles (~8 s); warm it's ~0.2 s.
  Heights are cached by edge shape so rebuilding after an edit only samples new edges.
- **Access (RouteModels.swift):** `Trail.bikeAccess` / `footAccess` → confirmed / assumed / uncertain / prohibited /
  closed with a reason and `byUser`. Bikes may use confirmed + assumed (= the map's solid lines; "Confirmed only"
  drops assumed); runs use everything except prohibited/closed (informal = uncertain, opt-in). `legalSrc = "user"`
  marks edit-panel bike access; old edits whose `legal` differs from base get it at load. `closed` is user-set.
  Roads: confirmed unless tagged no; one-way applies to bikes only.
- **Costs (`CostModel.make`):** per-meter multipliers by line kind and style, climb cost per meter, uphill/downhill
  multipliers (enduro/descending), surface, difficulty (×20 over max), flow (edge "roughness" = grade change between
  20 m steps; an estimate, labeled as such), technical (only `diffSrc == "rated"` hard — never steepness),
  ×6 over max grade, reuse penalties. All positive; `floor` keeps the A* heuristic admissible.
- **Generation:** loops = start → A → B → start (or start → A → start) with A/B placed on a circle sized for the
  target in 12 directions, edges already used ×6 (avoid repeats) or ×1.5; the best 5 are re-sized twice; top 3 with
  <70% shared edges are kept. Recalculating a generated loop reproduces it because manual loops use the same
  sequential penalties. Out & back = best node per 30° sector at ≥85% of the turnaround, path cut at exactly the
  turnaround. `stretch` (warm-ups, A→B to a target) = via node from two Dijkstra trees with least retracing.
  Timings on real data: A* 2–9 ms, three loops 60–130 ms.
- **Stats:** `RouteAnalyzer.analyze` resamples the *route geometry* every 20 m, 5-sample (100 m) moving average, then
  the same 2 m hysteresis as trail climbing. Repeats are expanded into the track, so workouts count every rep.
- **Workout colors** are the dataviz reference categorical hues, validated (adjacent CVD ΔE ≥ 10). Sections are
  always labeled (contrast relief rule). Route line is magenta `#D6247A` with white casing; gradient coloring is
  diverging blue–gray–red.
- **Map objects:** route overlays are `RouteLine` at `.aboveLabels` (above every trail); `RouteLineRenderer` draws
  chevrons. Waypoints/markers/pins are annotations shown by `MarkerView` (hitTest nil, like `HandleView`); all
  clicks/drags go through the VC's two recognizers, forwarded to the planner while it's active. Drag previews
  reuse `PreviewLineView`. Hover uses the VC's existing tracking area.
- **Panel:** static controls are built in `reloadAll()`; lists/stats/status in `dynamicBox`es rebuilt by `refresh()`
  so typing isn't interrupted. **Gotcha:** text fields only commit text you changed — values shown in display units
  don't round-trip (2000 m → "1.24" mi → 1995.6 m) and a stray commit used to trigger a recalculation that
  superseded a workout build. `buildWorkout` also sets `showingWorkout` up front for the same reason.
- **Recalculate** (`recalculateToPreferences`) fits a target: with any distance/duration target it calls `generate()`
  (loops/out & back from the start, A→B stretched); otherwise it re-routes through the current points. The user
  reported Recalculate ignoring the target (it used to be manual-only). `generate()` pushes the old points on the
  undo stack. "Recalculate on Current Data" (saved routes) stays manual: same points, today's trails.
- **Natural language:** `RuleBasedInterpreter` (regex rules; workout numbers are removed before reading the route
  distance). Start: named place → saved place match → trail name → `MKLocalSearch`; none → current start → Home
  place → map center (with a note). Swap in an AI interpreter by implementing `RouteRequestInterpreter`.
- **Files:** `PlannerFiles` = `MARINTRAIL_DATA_DIR` (self-test) → `<project>/data` → Application Support.
  Versioned JSON, atomic writes; an unreadable file is moved aside to `*.unreadable-<date>.json` before any save.
  Saved routes keep full geometry plus `TrailRef` fingerprints (FNV hash; Swift's `Hasher` is per-launch random)
  of each trail's shape and access, so the library flags reshaped/removed/closed/access-changed trails.
- **Address search / reverse geocoding** use Apple's `MKLocalSearch` / `CLGeocoder` (no key; needs network).

## Rendering

- **Overlays are culled and incremental** (`syncOverlays` / `applyOverlays` in MapViewController). This was rewritten on 2026-12-01
  because editing while zoomed in was laggy: every edit re-added all ~5k trails, so MapKit re-rendered every tile.
  - Trails are grouped by (style, grid cell); a trail's cell is the one holding its bounds' center.
    Cell size is a power-of-two fraction of the world, kept between 1× and 4× the view width.
  - Only cells with a trail reaching within half a screen of the view are on the map (~100 trails at 1.3 km wide).
    `mapViewDidChangeVisibleRegion` reloads once the view leaves `loadedRect` or the zoom leaves the cell range.
  - Each group's `MKMultiPolyline` is reused while its member polylines are identical. `TrailStore.setTrails` keeps
    the `LoadedTrail` of every unchanged trail, so unchanged groups keep their polylines.
  - `applyOverlays` diffs the wanted list against the map and inserts at draw-order indices. It never removes everything.
  - In edit mode the selected segments are "pinned": overlays of their own, drawn on top. An added point replaces
    3 overlays (line, casing, highlight). The self-test checks this.
  - Solid styles get a white casing overlay underneath. Dotted lines use `lineDashPattern = [0.1, width*1.9]` with round caps.
- **Previews aren't overlays:** the Extend/New Trail dashed line and the vertex-drag line are drawn by `PreviewLineView`,
  a screen-space view over the map. Adding or removing an overlay per mouse move re-renders tiles.
- **Vertex handles** are culled to half a screen around the view and reused by (kind, coordinate) in `updateHandles`.
- Measured on 2026-12-01: an Extend click takes ~3.5 ms on the main thread, and a store edit with save ~2 ms, so saving isn't debounced.
- **Highlights:** view mode highlights all same-named segments within 4 km in yellow. Edit mode highlights the single selected segment in orange.
- **Base map:** `MKStandardMapConfiguration(emphasisStyle: .muted)`. Satellite and Hybrid are available from the segmented control.

## Edit mode (decisions that matter)

- **Selection is per segment** (an OSM way, or a piece you created). `selectedIDs` holds the selection;
  ⇧-click toggles segments in it. `selectedID` is non-nil only for a single selection, and only then are
  handles, Split and Join available. Panel changes and Delete apply to every selected segment (one undo step).
  The Delete key is caught by a local `keyDown` monitor, skipped while a text field is being edited.
- **Click target:** `hitTolerance` is 14 px in edit mode, 8 px in view mode.
- **Rename:** the "Rename all N connected segments" checkbox defaults to on.
- **Vertex handles** are `VertexAnnotation`s shown by `HandleView`, which overrides `hitTest` to return nil.
  - **Required:** without this, MapKit's annotation views swallow the drag events.
  - All mouse input goes through two recognizers on the map view:
    - `NSClickGestureRecognizer`: select, split or join clicks, option-click to delete a vertex.
    - `NSPanGestureRecognizer` (`dragRecognizer`): `gestureRecognizerShouldBegin` returns true only when the drag starts on a handle, and `shouldBeRequiredToFailBy` makes MapKit's own pan wait for it. Drags anywhere else pan the map as normal.
- **Midpoint handles:** dragging one inserts a new point.
- **Split:** snaps to an existing point when the click is right on one; otherwise it inserts the cut point. The second half gets a new negative id.
- **Extend / New Trail** (`Tool.extend`, `Tool.draw`): each click is one commit, so ⌘Z removes one point.
  - Extend locks onto the end nearest the first click (`extendAtStart`).
  - New Trail keeps the first click in `pendingStart` (an annotation only), creates the trail on the second
    click (`TrailStore.create`: negative id, bike-legal intermediate singletrack), then switches to `.extend`.
    `drawingID` marks it, so finishing focuses the name field.
  - Clicks within `hitTolerance` of another trail snap onto it by projection, so new trails connect.
  - `didEdit(keepTool: true)` keeps the tool across commits; a plain `didEdit()` ends it.
  - The rubber band is driven by an `NSTrackingArea` (owner: the view controller). Return goes through the keyDown monitor.
- **Join:** connects at the closest pair of ends and keeps the first segment's attributes. Gaps under 500 m are bridged with a straight line.
- **Undo:** `TrailStore.undoStack`, up to 100 snapshots, in memory only. It's lost on quit.

## Persistence: edits are permanent (user explicitly asked for this)

- **`data/edits.json` is an overlay, not a full copy:**
  - `{version, updated, changed: [Trail], deleted: [Int]}`.
  - `save()` writes the diff of the current trails against the bundled base data after every edit.
- **On launch:** start from the base data, drop `deleted`, replace or append `changed`. Edits therefore survive rebuilds and `--refresh`, and the user's version wins over upstream changes.
- **Locating the file:** `build.sh` writes the project path into Info.plist as `MarinTrailProjectDir`, and the app saves to `<project>/data/edits.json`.
  - If the project folder is moved, the app falls back to `~/Library/Application Support/Marin Trail Project/edits.json`. Rebuild after moving it.
  - The env var `MARINTRAIL_EDITS_PATH` overrides the location. The self-test uses it so it never touches the real file.
- **Revert All:** moves the file to `data/edits-backup-<timestamp>.json`. It never deletes.
- **Status on 2026-10-12:** the user has real edits saved (15 deleted segments).

## Testing notes

- `tests/run_selftest.sh` builds a separate `.build/MarinTrailSelfTest.app` from `Sources/*.swift tests/*.swift` and
  runs 150 checks (63 edit-mode/climbing + 87 route planner). All passed as of 2026-12-01, twice in a row. It sets
  `MARINTRAIL_DATA_DIR` to a temp folder so saved routes/places are never touched. The planner checks cover graph
  rules on a synthetic network (mid-segment junctions, bridges, edit attachment, ≤8 m links, hiking-only, one-way,
  closed), the parser, real clicks/drags (add, move, insert by dragging the line, reorder, ⌥-click delete, undo),
  hover sync, bike vs. foot access, elevation smoothing, loops, out & back, all three workout kinds, places, saved
  routes, GPX, change detection, revert safety and settings. `MARINTRAIL_PLANNER_SNAPSHOT=/tmp/x.png` saves a picture
  of the planner (annotation views — waypoint badges, pins — don't show up in `cacheDisplay` snapshots).
  The original checks cover:
  - click selection and vertex, midpoint and option-click edits
  - the map not panning during a vertex drag
  - scroll zoom
  - split, join and undo
  - saving, relaunch persistence and the revert backup
  - city trail styling, shift-click multi-select, Delete key and one-step undo
  - Extend and New Trail by real clicks: snapping, Return to finish, name focus, per-point undo, persistence
- **Synthetic drags:** build them with `NSEvent.mouseEvent(... windowNumber:)`, then set delta fields through `.cgEvent`. Events built directly from `CGEvent` get windowNumber 0 and land at the wrong spot.
- **Ordinary map panning can't be tested synthetically,** because MapKit reads the real mouse. It was confirmed once by a real trackpad drag during a test run. Ask the user to sanity-check panning after any gesture changes.
- The self-test window appears on the user's screen, and the user may be using the machine at the time. Their real input can leak into a run.

## App icon

Since 2026-10-12 the icon comes from the user's topographic-contour image, `Resources/icon/topo-original.png`
(white lines on black inside a black frame). `make_icon.swift`:
- crops to the square spanned by the lines
- uses the line brightness as a mask for a sky-blue → seafoam → mint gradient
- draws it over an ocean-blue → teal → forest-green background with a soft top-left glow
- puts everything on a 824 px rounded square (radius 185) with a drop shadow, on the 1024 macOS grid

Both palettes are at the top of the file. The old floral "V" emblem (`logo-original.png`) is still in
`Resources/icon` but unused. Both source images may be stock images found on the web, so check the
license before any public release.

## Known limitations / ideas for next steps

- **OSM gaps:** Tamarancho's "Flying Y" isn't mapped. Many trails have no name or rating.
- **Difficulty only reflects grade,** not technical features. Trailforks ratings would improve it.
- **No trail-name labels on the map.** Trail search exists only inside the route planner's search fields.
- **Route planner:** the cache has no `highway=service` roads (parking-lot access), so a few trailheads are only
  reachable via ≤8 m links or not at all; a service-road query would help. Temporary closures are user-set only
  (OSM rarely tags them). Undo history for route changes is per session.
- **Undo history is lost on quit.** Joins and splits on the same segment can't be done in one step.
- **The app is Marin-only** (the area and the initial region are hardcoded). Expanding means changing the
  Overpass area and the initial region in `MapViewController`.
- **Possible future platforms:** an iPhone version (MapKit code would mostly carry over), or GPS/location.
