# Marin Trail Project — Complete Project Doc

*Snapshot as of 2026-12-01. It covers everything in the app right now and everything planned for later.*

Marin Trail Project is a native macOS app that maps every mountain bike, hiking, fire-road and neighborhood
trail in Marin County, CA on Apple Maps. You can see at a glance which trails are legal to ride and how hard
they are, and you can fix or add trails yourself. Your edits are saved for good.

- **Platform:** macOS (AppKit + MapKit), written in Swift, built with the Command Line Tools only (no Xcode).
- **Map:** Apple Maps. No API key and no account needed.
- **Trail data:** OpenStreetMap (OSM).
- **Elevation:** AWS Terrain Tiles, used to estimate difficulty.

**Contents**
1. [Trail types](#1-trail-types)
2. [Difficulty](#2-difficulty)
3. [Bike legality](#3-bike-legality)
4. [The map](#4-the-map)
5. [Legend and layers](#5-legend-and-layers)
6. [Navigating](#6-navigating)
7. [Trail info card](#7-trail-info-card)
8. [Edit mode](#8-edit-mode)
9. [Saving edits](#9-saving-edits)
10. [Menus and keyboard shortcuts](#10-menus-and-keyboard-shortcuts)
11. [Your edits so far](#11-your-edits-so-far)
12. [How the trail data is built](#12-how-the-trail-data-is-built)
13. [App icon](#13-app-icon)
14. [Testing](#14-testing)
15. [Everything that's been added](#15-everything-thats-been-added)
16. [Future features / roadmap](#16-future-features--roadmap)
17. [Project files](#17-project-files)

---

## 1. Trail types

The app has **5 trail types**. Each one can be bike-legal or not, and singletrack also has 3 difficulties.
That makes **12 line styles** on the map.

The general rule is **solid line = bikes allowed** and **dotted line = no bikes**.

### All 12 line styles

| # | Style | Color | Line | Width |
|---|---|---|---|---|
| 1 | Singletrack, easy, bikes allowed | Green | Solid + white casing | 3 |
| 2 | Singletrack, intermediate, bikes allowed | Blue | Solid + white casing | 3 |
| 3 | Singletrack, hard, bikes allowed | Black | Solid + white casing | 3 |
| 4 | Singletrack, easy, no bikes | Green | Dotted | 3 |
| 5 | Singletrack, intermediate, no bikes | Blue | Dotted | 3 |
| 6 | Singletrack, hard, no bikes | Black | Dotted | 3 |
| 7 | Fire road, bikes allowed | Purple | Solid + white casing | 3.5 |
| 8 | Fire road, no bikes | Purple | Dotted | 3.5 |
| 9 | Paved bike path | Dark green | Solid + white casing | 3.5 |
| 10 | City trail, bikes allowed | Teal | Solid + white casing | 3 |
| 11 | City trail, no bikes | Teal | Dotted | 3 |
| 12 | Paved walkway | Gray | Dotted (hidden by default) | 2 |

### Each trail type in detail

#### Singletrack
- **What it is:** a narrow dirt trail. It's the core of the map and the only type with a difficulty rating.
- **How it's detected:** an OSM `path`, `footway` or `bridleway` that isn't paved.
- **Base data:** 3,398 segments, about 725 mi. 183 segments (about 87 mi) are bike-legal.

#### Fire road
- **What it is:** a wide dirt or gravel road. Most of Marin's legal riding is on fire roads.
- **How it's detected:**
  - an OSM `track`
  - an unpaved `cycleway` (in Marin these are wide gravel multi-use paths)
- **Base data:** 603 segments, about 328 mi. 529 segments (about 303 mi) are bike-legal.

#### Paved bike path
- **What it is:** a paved multi-use bike path, such as the Mill Valley–Sausalito path.
- **How it's detected:**
  - a paved `cycleway`
  - a paved path or footway with bikes explicitly allowed
- **Base data:** 244 segments, about 53 mi. All of them are bike-legal.

#### City trail
- **What it is:** a short path, stairway or lane that cuts between streets through a neighborhood.
- **How it's detected:** see [section 12](#12-how-the-trail-data-is-built) for the exact rules. In short:
  - It's 30–600 m long, and both ends are within 20 m of a street.
  - It either runs mostly through residential land, or stays close to streets the whole way.
  - Mill Valley's official **Steps, Lanes & Paths** ("SLP" in the name) always count.
  - Long named trails, like the Dipsea, never count.
- **Base data:** 322 segments, about 23 mi. 17 segments are bike-legal.

#### Paved walkway
- **What it is:** a paved path where bikes aren't allowed, such as a park walkway or a promenade.
- **How it's detected:** a paved path or footway without bike permission.
- **Base data:** 407 segments, about 22 mi. It's hidden by default to reduce clutter.

#### Not on the map at all
- sidewalks, crosswalks, traffic islands and access aisles
- indoor paths and area outlines
- private or closed trails (`access=private|no`), unless bikes or walkers are explicitly allowed

#### Draw order (bottom to top)
1. Walkways
2. City trails (no bikes)
3. Hiking-only singletrack (easy, intermediate, hard)
4. Fire roads (no bikes)
5. Paved bike paths
6. City trails (bikes allowed)
7. Fire roads (bikes allowed)
8. Bike-legal singletrack (easy, intermediate, hard)

Rideable trails are always drawn on top.

---

## 2. Difficulty

Difficulty applies to **singletrack only**.

| Level | Color | From an OSM rating | From grade |
|---|---|---|---|
| Easy | Green | `mtb:scale` 0–1 | Steep sections under 8% and average under 6% |
| Intermediate | Blue | `mtb:scale` 2 | Steep sections under 16% |
| Hard | Black | `mtb:scale` 3+ | Steep sections 16% or more |

"Steep sections" means the 85th-percentile grade over 60 m stretches, measured from the elevation tiles.

**Where each rating comes from.** The info card shows the source.

| Source | Meaning | Segments |
|---|---|---|
| **rated** | A real OSM rating (`mtb:scale:imba` or `mtb:scale`) | 43 |
| **estimated from grade** | Calculated from elevation | 3,248 |
| **default** | No rating and no elevation, so it's set to intermediate | 107 |
| **set by you** | You changed it in edit mode | your edits |

**Base data totals:** 1,503 easy, 1,009 intermediate and 886 hard.

When several pieces are joined into one trail, the joined trail keeps the hardest rating and the difficulty is
re-estimated from the whole line.

---

## 3. Bike legality

- **Singletrack and city trails** are legal only if OSM says `bicycle=yes`, `designated` or `permissive`
  **and** the trail isn't tagged `informal=yes`.
- **A missing tag counts as no bikes.** That's the safe default in Marin, where most singletrack is closed to bikes.
- **Fire roads** are legal unless they're tagged `bicycle=no`, `dismount` or `private`, or `informal=yes`.
- **Paved bike paths** are always legal. **Walkways** are never legal.
- You can change legality for any trail with the "Bikes allowed" checkbox in edit mode.

**Base data:** 973 of 4,974 segments (about 444 mi) are bike-legal.

---

## 4. The map

- **Coverage:** all of Marin County. The base data has 4,974 trail segments, about 1,150 miles in total, and 1,184 segments have a name.
- **Base map styles** (top bar):
  - **Map:** Apple Maps in a muted style, so the trails stand out
  - **Satellite**
  - **Hybrid:** satellite with roads and labels
- **White casing** under solid lines keeps black trails readable on satellite imagery.
- **Round-dot dotted lines** for no-bike trails.
- **Always light mode.** The map stays light in Dark Mode so black trails stay visible.
- **Attribution** at the bottom: "© OpenStreetMap contributors (ODbL). Elevation: AWS Terrain Tiles."
- The **window remembers** its size and position between launches.

---

## 5. Legend and layers

The legend panel in the top-left corner has:

- the app title and the hint "Solid = bikes allowed · Dotted = no bikes"
- 6 layers, each with a checkbox and its color swatches:

| Layer | Swatches | Default |
|---|---|---|
| Bike-legal singletrack | Easy / Intermediate / Hard | On |
| Hiking-only singletrack | Easy / Intermediate / Hard | On |
| Fire roads | Bikes OK / No bikes | On |
| Paved bike paths | — | On |
| City trails (neighborhood shortcuts) | Bikes OK / No bikes | On |
| Paved walkways | — | **Off** |

---

## 6. Navigating

| Input | Action |
|---|---|
| Two-finger scroll | Zoom in and out **around the pointer** (Google Maps style) |
| Pinch | Zoom |
| Click and drag | Pan |
| Click a trail | Open the info card |
| Esc | Close the info card |
| ☰ button (top right) | Show the cheat sheet of every mouse and keyboard control |

---

## 7. Trail info card

Click any trail in view mode (the click target is 8 px wide). The card shows:

- **Name**, or "Unnamed trail"
- **Type and bike legality**, with a line swatch (e.g. "Singletrack · Bikes allowed")
- **Difficulty** and its source: rated, estimated from grade, set by you, or unrated
- **Steep sections:** about X% grade
- **Length** in miles, summed across every connected segment with the same name
- **Surface**, when OSM has it (dirt, gravel, asphalt and so on)
- **OSM way id**

Every segment of the same trail within 4 km is **highlighted in yellow**. Close the card with ✕ or Esc.

---

## 8. Edit mode

Turn it on with **⌘E** or the **Edit Trails** button (it changes to "Done Editing"). An edit panel opens,
and trails get easier to click: the target grows to 14 px.

### Selecting
- **Click** a segment to select it. It turns orange, and its point handles appear.
- **⇧-click** adds segments to the selection or removes them.
- With **several segments** selected, the panel shows "N segments selected · X mi". Type, difficulty,
  bike access, name and Delete apply to all of them as **one undo step**.
- **Esc** clears the selection.

### The edit panel
- **Name field.** Type and press Return to rename.
  - **"Rename all N connected segments"** is on by default and renames the rest of the trail too.
  - With several segments selected, the placeholder reads "Name all N segments".
- **Type** dropdown: Singletrack, Fire road, Paved bike path, Paved walkway or City trail.
- **Difficulty** dropdown: Easy, Intermediate or Hard.
- **Bikes allowed** checkbox.
- **Detail line:** length, number of points, and either "OSM way ####" or "created by you".
- **Hint text** that changes with the active tool.
- **Buttons:** Split, Join, Extend, New Trail and Delete, each with a tooltip.

### Reshaping a trail
| Action | Result |
|---|---|
| Drag a **white dot** | Move that point |
| Drag a **small half-transparent dot** (a midpoint) | Insert a new point there |
| **⌥-click** a dot | Remove that point. A segment must keep at least 2 points |
| **Orange dots** | Mark the segment's two endpoints |

Dragging a dot never pans the map. Dragging anywhere else pans as normal.

### Tools
| Tool | How it works |
|---|---|
| **Split** | Click a spot on the orange segment to cut it in two. It snaps to an existing point when you click right on one; otherwise it adds a new cut point |
| **Join** | Click another segment. The two connect at their closest pair of ends and the result keeps the first segment's name and settings. A gap of up to 500 m is bridged with a straight line; beyond that you're asked to move one closer |
| **Extend** | Click the map to add points to the end nearest your first click. Each click is one point. Return, Esc or **Done** finishes |
| **New Trail** | Click the first point, then keep clicking to draw. The trail is created on the second click as bike-legal intermediate singletrack. Return or **Done Drawing** finishes, and then the name field is focused for you |
| **Snapping** | While extending or drawing, a click near another trail lands exactly on it, so the two connect ("Connected to [trail]") |
| **Rubber band** | A dashed orange line follows the pointer to preview the next point |
| **Delete** | The button or the **Delete key** removes every selected segment. The key is ignored while you're typing in a text field |
| **Undo (⌘Z)** | Up to 100 steps. While extending or drawing, each ⌘Z removes one point |

---

## 9. Saving edits

- **Every edit saves right away** to `data/edits.json` in the project folder.
- **The file holds only your changes:**
  - changed segments
  - trails you created (these have negative ids)
  - the ids of deleted segments
- **On every launch** the app loads the trail data and then applies your edits on top. Your edits
  **survive data rebuilds and OSM refreshes**, and your version always wins over upstream changes.
- **File → Show Edited Trails in Finder** opens the folder that holds the file.
- **File → Revert All Trail Edits…** asks for confirmation, restores the original data, and moves your edits to
  `data/edits-backup-<timestamp>.json`. Nothing is ever deleted. To restore a backup, rename it back to `edits.json`.
- **If the project folder is moved,** edits go to `~/Library/Application Support/Marin Trail Project/edits.json`
  until you rebuild.
- **Undo history** is in memory only. It's lost when you quit, but the edits themselves stay saved.

---

## 10. Menus and keyboard shortcuts

| Menu | Items |
|---|---|
| **Marin Trail Project** | About, Hide (⌘H), Quit (⌘Q) |
| **File** | Show Edited Trails in Finder, Revert All Trail Edits… |
| **Edit** | Undo Trail Edit (⌘Z), Cut (⌘X), Copy (⌘C), Paste (⌘V), Select All (⌘A), Edit Trails (⌘E) |
| **Window** | Minimize (⌘M), Close (⌘W) |

| Key | Action |
|---|---|
| ⌘E | Edit mode on or off |
| ⌘Z | Undo |
| Return | Rename (in the name field), or finish Extend or New Trail |
| Esc | Close the card, cancel Split or Join, finish Extend or New Trail, or clear the selection |
| Delete | Delete the selected segments |
| ⇧-click | Add a segment to the selection or remove it |
| ⌥-click | Remove a point |

---

## 11. Your edits so far

Taken from `data/edits.json`, last updated 2026-12-01.

| | Count |
|---|---|
| Segments changed or created | **112** |
| Brand-new trails you drew | **4** |
| Existing segments you edited | **108** |
| Segments deleted | **154** |

**New trails you drew:**
- Miwok double track (fire road)
- Solstice Extension
- cake boss
- one unnamed trail

**Names you gave to unnamed trails:**
- vertebrae
- happy ending
- hidden stairs
- marks gate
- tapan trail
- to the truck
- top loma to 680
- triple hallow
- wrap around
- zipline
- Unnamed fireroad

You also renamed Miwok Trail to "Miwok double track".

**Other named trails you've worked on:**
- 680 Trail
- Abbotts Lagoon
- Alchemist
- Broken Dam
- CCC Ranch
- Chaparral Lane
- Cowboy Rock
- Dead Heifer Fire Road
- Eclipse
- Endor
- Equinox
- Hobo Camp
- Kent
- Liile Yomi Way
- Marin Open Space Trust Trail
- Myrtle Place
- Red Hill
- Serpentine
- Solstice
- Split Rock
- Truck
- Wagon Wheel

**What kinds of changes:**
- **59 segments** changed from no bikes to **bikes allowed**.
- **25 difficulty changes:**
  - 10 hard → intermediate
  - 9 hard → easy
  - 5 intermediate → easy
  - 1 unrated → easy
- **40 type changes:**
  - 39 to city trail (34 singletrack, 3 fire road, 2 paved bike path)
  - 1 singletrack → fire road
- **20 segments** reshaped.
- **154 deleted**, mostly unnamed singletrack (110), plus some city, fire road and paved pieces, and a few
  named ones such as parts of 680 Trail, Broken Dam, Serpentine, B-17, Vineyard Road and Second Street Cycletrack.

There's also a backup from before the Hobo Camp edits: `data/edits-backup-20261201-101259-before-hobo.json`.

---

## 12. How the trail data is built

Run `./tools/update_data.sh` to rebuild, or add `--refresh` to re-download. This runs
`tools/build_trail_data.swift` and writes `Resources/trails.json`.

1. **Download.**
   - Every `path`, `footway`, `bridleway`, `track` and `cycleway` inside the Marin County boundary, from the OSM Overpass API.
   - A second query gets streets and residential land, which are used to detect city trails.
   - It retries across mirrors, because the main server often times out.
   - Responses are cached in `data/cache/`.
2. **Classify.** Each way gets a type and bike legality, as described in [sections 1](#1-trail-types) and [3](#3-bike-legality).
   - These surfaces count as paved: asphalt, concrete, paved, paving stones, sett, bricks, metal, wood and chipseal.
3. **Find city trails.** All of these must be true:
   - It's a singletrack or walkway that's 30–600 m long.
   - Both ends are within 20 m of a street.
   - It's at least 50% inside residential land, **or** it stays within 60 m of streets and starts on a
     neighborhood street. Names with "Trail" or "Road" are excluded from that second test.
   - Names containing "SLP" (Mill Valley Steps, Lanes & Paths) always count. Names whose segments add up to more than 1.5 km never count.
4. **Estimate difficulty** from elevation (AWS Terrarium tiles at zoom 13), unless the trail is rated.
5. **Tidy:**
   1. Replay every join recorded in `data/merges.json`, so ids stay the same on every rebuild.
   2. A short (≤300 m) unnamed piece with the same named trail at both ends takes that name.
   3. Pieces with the same name, type and bike access that meet end to end are joined into one segment.
      For example, Endor went from 5 pieces to 1. Overall, 7,235 raw pieces became about 4,975.
   4. Unnamed dead-end stubs under 25 m are dropped, unless the open end is within 10 m of a street (a trailhead).
   5. **Segments you've edited are never touched.**
6. **Write** `Resources/trails.json`. Coordinates are rounded to 5 decimals (about 1 m).

---

## 13. App icon

- The icon is made from your topographic contour image, `Resources/icon/topo-original.png`.
- The contour lines use a sky-blue → seafoam → mint gradient.
- The background is ocean blue → teal → forest green, with a soft glow in the top-left corner.
- It's a rounded square with a drop shadow, on the standard macOS icon grid.
- Regenerate it with `./tools/make_icon.sh`. The colors are at the top of `tools/make_icon.swift`.
- The old floral "V" emblem (`logo-original.png`) is still in `Resources/icon` but isn't used.

---

## 14. Testing

- `./tests/run_selftest.sh` builds a separate test copy of the app and runs **56 end-to-end checks** using
  synthetic clicks, drags and key presses. All of them passed as of 2026-12-01.
- The checks cover:
  - click selection, ⇧-click multi-select, the Delete key, and one-step undo
  - dragging, adding and removing points
  - the map not panning while you drag a point
  - scroll-wheel zoom
  - split, join and undo
  - Extend and New Trail by real clicks, including snapping, Return to finish, name-field focus and per-point undo
  - saving, persistence across a relaunch, and the revert backup
  - city trail styling
- The test copy uses its own edits file and never touches your real edits.
- Normal map panning can't be tested automatically, so check it by hand after any gesture changes.

---

## 15. Everything that's been added

Roughly in the order it was built:

1. **Base app:** native Mac app on Apple Maps, with OSM trail data for all of Marin.
2. **Trail styles:**
   - color by difficulty (green, blue, black)
   - solid = bikes allowed, dotted = no bikes
   - fire roads in purple, paved bike paths in dark green, walkways in gray
3. **Bike legality** from OSM tags, with a safe default of no bikes.
4. **Difficulty from grade** using elevation tiles, for trails without a real rating.
5. **Legend** with checkboxes for each layer. Walkways are off by default.
6. **Map / Satellite / Hybrid** switch, a muted base map, and a forced light appearance.
7. **Google Maps-style scroll zoom** around the pointer.
8. **Trail info card,** with a yellow highlight on the whole trail.
9. **Edit mode:** rename (with rename-all), type, difficulty, bike access, reshaping (drag, add and remove points), split, join, delete and undo.
10. **Permanent edits** saved to `data/edits.json`, which survive data rebuilds, plus Revert All with a backup and Show in Finder.
11. **Renamed from "Vertebrae" to "Marin Trail Project"**, with the new contour app icon (2026-10-12).
12. **Data tidy:**
    - fragmented trails joined
    - short gaps given the trail's name
    - tiny stubs removed
    - `merges.json` keeps ids stable
13. **City trails** (teal): automatic detection of neighborhood shortcuts and Mill Valley SLPs.
14. **Multi-select** with ⇧-click, the Delete key, and bulk changes as one undo step.
15. **Extend** and **New Trail** tools, with snapping to other trails, a rubber-band preview and per-point undo.
16. **Controls cheat sheet** (☰ button).
17. **Internal rename** of the executable, bundle id, settings and environment variables to Marin Trail Project (2026-12-01).
18. **Self-test suite,** grown to 56 checks.
19. **Climbing and descent** for every trail (shared `Elevation.swift`), shown on the trail card and in edit mode.
20. **Route Planner** (2026-12-01): a sidebar for planning mountain bike rides and runs on the real trail and street
    network.
    - **Route types:** point to point, loop, out & back.
    - **Points:** map clicks, address / trail / saved place / coordinate search, dragging, inserting by dragging
      the route line, reordering, deleting, and undo.
    - **Generated routes:** loops and out-and-backs (up to three explained options) and A→B fitted to a target
      distance.
    - **Natural-language requests:** a local rule-based parser, so no AI service or account is needed.
    - **Preferences:** mountain bike and running styles and constraints.
    - **Access:** bike and pedestrian access rules, an access view in the legend, and a "Temporarily closed" flag
      in edit mode.
    - **Statistics:** live statistics and an interactive elevation profile, with hover synced to the map.
    - **Route drawing:** casing, arrows, distance markers, gradient colors and climb highlights.
    - **Running workout builder:** intervals, hill repeats and custom blocks.
    - **Saved route library:** collections, search, favorites, duplicate, reverse, rename, GPX export and
      trail-change warnings.
    - **Saved places:** custom pins with categories, icons, colors and addresses.
    - **Self-tests:** grown to 150 checks.

---

## 16. Future features / roadmap

Nothing in this section is built yet.

### Quick wins
- **Search:** find a trail by name and zoom to it.
- **Trail-name labels** on the map at higher zoom levels.
- **Undo history that survives quitting.**
- **Export:** trails or your edits as GPX/GeoJSON, or back up `edits.json` from inside the app.

### Bigger features
- **Elevation profile for a single trail** (routes already have one in the Route Planner).
- **Service roads** (parking-lot access) in the routing network, via one more Overpass query.
- **AI request interpreter:** plug a model into `RouteRequestInterpreter` for freer-form requests.
- **Import GPX** into the route library.
- **Better difficulty:** add technical features, not just grade. Trailforks ratings would do this, but need an approved API key.
- **Fill OSM gaps:** for example, Tamarancho's "Flying Y" isn't mapped. Draw it with New Trail, or contribute it to OSM.
- **Split and join on the same segment in one step.**

### New platforms and areas
- **iPhone app.** Most of the MapKit code carries over.
- **GPS / current location** on the map.
- **Expand beyond Marin.** That means a new Overpass area and a new starting map region (both hardcoded now).

### Before any public release
- Check the license on the icon source images (they may be stock images from the web).
- Keep the OpenStreetMap (ODbL) attribution.

### Data sources considered
- **AllTrails and Strava** don't allow scraping and have no public trail API.
- **Trailforks** needs an approved API key, so it's still possible later.
- **"RidePal"** was unclear.
- OpenStreetMap is the only source today.

---

## 17. Project files

| Path | Purpose |
|---|---|
| `Sources/main.swift` | App setup, window, menus |
| `Sources/MapViewController.swift` | Map, overlays, clicks, info card, edit mode and every tool |
| `Sources/TrailData.swift` | Trail model, types, difficulty, store, edits, undo, saving |
| `Sources/TrailStyle.swift` | Colors, solid vs. dotted, widths, draw order, legend layers |
| `Sources/TrailMapView.swift` | Scroll-to-zoom around the cursor |
| `Sources/Panels.swift` | Legend, info card, edit panel, point handles, controls cheat sheet |
| `Sources/Elevation.swift` | Elevation tiles, distance and resampling (shared with the data builder) |
| `Sources/RouteModels.swift` | Route planner model, access rules, statistics, units, planner files |
| `Sources/RoutingGraph.swift` | Routing network, snapping, A*, costs |
| `Sources/RouteGenerator.swift` | Background route engine: manual routes, loops, out & back, explanations |
| `Sources/RouteRequestParser.swift` | Natural-language request parser |
| `Sources/WorkoutBuilder.swift` | Running workouts |
| `Sources/RouteStore.swift`, `LocationStore.swift` | Saved routes, planner settings, saved places |
| `Sources/RouteExporter.swift` | GPX export |
| `Sources/RoutePlanner.swift`, `RoutePlannerPanel.swift`, `ElevationProfileView.swift` | Planner controller, sidebar, elevation profile |
| `tools/build_trail_data/main.swift` | OSM download, classification, difficulty, tidy → `Resources/trails.json` and `roads.json` |
| `tools/update_data.sh` | Runs the data builder |
| `tools/make_icon.swift`, `make_icon.sh` | Icon generator |
| `tools/swiftc.sh` | Compiler wrapper that works around a Command Line Tools bug |
| `build.sh` | Builds the app (`--run` builds and opens it) |
| `tests/SelfTest.swift`, `RoutePlannerTests.swift`, `run_selftest.sh` | End-to-end self-test (150 checks) |
| `Resources/roads.json` | Streets used for routing (9,318) |
| `data/routes.json`, `locations.json`, `route-preferences.json` | **Your saved routes, places and planner settings. Back these up.** |
| `Resources/trails.json` | Built trail data (4,974 segments) |
| `data/edits.json` | **Your trail edits. Back this up.** |
| `data/merges.json` | Joins made by the data builder. Keep it with edits.json |
| `data/edits-backup-*.json` | Backups from Revert All or manual saves |
| `data/cache/` | Cached OSM and elevation downloads |
| `README.md` | User guide |
| `CLAUDE.md` | Developer notes: how things work and why |
