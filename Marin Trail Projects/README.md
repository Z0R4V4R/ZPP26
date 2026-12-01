# Marin Trail Project

Mountain bike trail map and route planner for Marin County, CA. Native macOS app on Apple Maps
(MapKit, no API key, no account).

## Build & run

```sh
./build.sh --run          # builds "build/Marin Trail Project.app" and opens it
./tools/update_data.sh --refresh   # re-download trail data; rebuilds Resources/trails.json and roads.json
```

Requires only the Xcode Command Line Tools.

## Map key

| Line | Meaning |
|---|---|
| Green / blue / black, solid | Bike-legal singletrack: easy / intermediate / hard |
| Green / blue / black, dotted | Singletrack, no bikes (hiking only, or informal/illegal) |
| Purple (dotted = no bikes) | Fire roads |
| Dark green | Paved bike paths |
| Teal (dotted = no bikes) | City trails: short paths and stairs that cut between streets through neighborhoods |
| Gray dotted (off by default) | Paved walkways |

**Color: Bike access / Foot access** (menu at the top of the legend) recolors every trail by
how sure we are you may ride or run it: green = confirmed by an OSM tag, blue = assumed open (no
tag, e.g. most fire roads), orange = uncertain, red dotted = not allowed (hiking only), gray dotted
= closed. Long dashes mean you set that access yourself in edit mode rather than OSM. Untick a
class to hide those trails. The trail card shows both classifications and the evidence for each.

## Controls

- Two-finger scroll: zoom in/out around the pointer
- Click and drag: pan
- Pinch: zoom
- Click a trail: name, legality, difficulty, length and elevation gain. Esc closes the card.
  Elevation gain is the climbing when the trail is ridden uphill (the harder direction).
- The ☰ button in the top-right corner lists every mouse and keyboard control.

## Route Planner

Click **Route Planner** (or press ⌘R). A sidebar opens on the right and an elevation profile along
the bottom. Planning never changes trails: the planner and edit mode can't be on at the same time.

**Plan tab**

- **Activity:** Mountain Bike (bike-legal lines only, i.e. the solid ones; never hiking-only or
  closed trails) or Run (everything open on foot, including city trails and neighborhood shortcuts).
- **Route type:** Point to point, Loop (back to the start), or Out & back.
- **Points:** click the map (first click = start, then stops / destination), or type an address,
  trail name, saved place or `lat, lon` into the search fields and press Return. The ◎ buttons
  make your next map click the start, a stop or the destination. Points snap to the nearest line
  you're allowed to use; the route always follows real trails and roads.
- **Change points:** drag a numbered point to move it; drag the route line to add a stop there;
  ⌥-click a point to remove it; ↑ ↓ ✕ in the list reorder and delete. The route recalculates
  after every change. ⌘Z undoes the last change. Right-click the map for "Start here", "Go here",
  "Generate loop from here" and "Save place here".
- **Generate Loop / Out & Back:** with just a start, finds up to three routes that fit your
  preferences, each with a one-line explanation (distance, climbing, terrain mix, repeats) and
  notes on anything it couldn't meet. Pick one, then drag its points to adjust it.
  **Fit to Target Distance** (point to point) lengthens an A→B route to your target distance.
- **Recalculate:** re-plans with your current preferences. If you've set a target distance, min/max
  distance or duration, it re-plans from the start (and destination) to fit it; stops in between
  are replaced, and ⌘Z brings them back. Without a target it re-routes through your points as they
  are. A point-to-point route can be lengthened to a target but not made shorter than the most
  direct way; the notes say when a target can't be met.
- **Describe a route:** type a request and press Return, e.g. "15-mile mountain bike loop starting
  at Home with around 2,000 feet of climbing", "flowy intermediate ride with minimal pavement",
  "45-minute recovery run with minimal elevation", "6 × 800 m intervals with 400 m recovery",
  "hill-repeat workout with a two-mile warm-up and cooldown", "ride from Fairfax to Mill Valley".
  The panel shows how it understood you. This runs entirely on your Mac (no AI service or account).
- **Preferences:** ride style (cross-country, flow, enduro, long distance, technical, climbing,
  descending, fire road, gravel, mixed, easy) or run type (trail, road, mixed, easy, recovery,
  long, tempo, intervals, hills, cross-country, flat, climbing); target / min / max distance and
  climbing; duration; max and preferred difficulty; surface; minimum singletrack and fire-road
  share; maximum pavement; maximum climbing grade; avoid repeating trails; confirmed bike access
  only; allow informal trails (runs); and your pace for time estimates.
  *Flow* is estimated from how smoothly the grade changes, and *technical* only counts OSM
  `mtb:scale` ratings. Steepness alone is never treated as technical difficulty.
- **Statistics:** distance, climbing and descent, lowest and highest point, average and steepest
  (200 m) gradient, estimated moving time, surface and line-type breakdown, difficulty breakdown,
  access breakdown, the trails and roads used, and any repeated distance. Units: mi/ft or km/m
  (menu at the top of the sidebar).
- **Map display:** route on/off, direction arrows, mile/km markers, color by gradient,
  highlight significant climbs (red) and descents (blue), show saved places.

**Elevation profile.** Elevation against distance, with the biggest climbs labeled, waypoints
(S, 1, 2… F), and workout sections underneath. Hover over it to see distance, elevation, grade,
the trail and the workout section, and a marker moves along the route on the map. Hovering over
the route on the map marks the same spot on the profile. Heights are smoothed (100 m average, 2 m
threshold) so tile noise doesn't add fake climbing.

**Workout tab** (running)

- **Distance intervals:** interval distance (200 m, 400 m, 800 m, 1 km, 1 mile or custom),
  repetitions, recovery as a jog distance or a rest time, warm-up and cool-down, gradient,
  surface, and where: on a loop about the interval's length (one lap per rep) or laid along one
  continuous route.
- **Hill repeats:** hill length, average grade, repetitions, jog or walk back down, warm-up and
  cool-down. It searches nearby lines for a hill of that length with a steady grade that you may
  run in both directions, and offers up to three.
- **Custom:** build a list of blocks (warm-up, work, recovery, tempo, cool-down) with a distance or
  a time each, and "Repeat previous N blocks × M".
- The map colors each section (warm-up blue, work red, recovery green, tempo orange, cool-down
  purple) and marks repeated laps or hills with "×6". Distance and climbing count every repeat.
  You never have to give a pace; times are sized at default paces and say so.

**Saved tab.** Your route library: search, favorites (★), and collections (Favorite MTB Rides, Long
Runs, XC Workouts, Hill Repeats and Weekend Rides to start; add your own). Each route keeps its name,
description, activity, type, dates, waypoints, full geometry, statistics, preferences and workout.
**Open** shows it exactly as saved; the ⋯ menu duplicates, saves a reversed copy, renames, edits the
description, files it in a collection, exports GPX or deletes. If a trail a saved route uses has
since been reshaped, removed, closed or had its access changed, the route shows ⚠︎ with the details;
**Recalculate** re-plans it on today's data (Save then updates it or saves a new copy).

**Places tab.** Pins you keep: Home, School, Trailhead, Parking, Water, Restroom, Meeting point or
Custom, each with a name, icon, color, position, street address (looked up automatically),
description and favorite flag. Drop one with **Drop Pin on Map**, **Pin at Map Center**, or
right-click → "Save place here". Click a pin on the map to start, stop or finish a route there,
or edit it. Drag a pin (while the planner is open) to move it.

**Save…** (⌘S), **Clear**, **Reverse** and **Export GPX…** (⇧⌘E) sit at the bottom of the sidebar.
GPX files include the full track with elevations and your waypoints.

Saved routes, places and planner settings live in `data/routes.json`, `data/locations.json` and
`data/route-preferences.json`, separate from trail edits. They're saved immediately and atomically,
and survive restarts, data rebuilds and Revert All Trail Edits. **File → Show Saved Routes and
Places in Finder** opens the folder. Back these up along with `edits.json`.

## Editing trails

Click **Edit Trails** (or press ⌘E), then click a segment to edit it. Trails are easier to
click in edit mode (the click target is wider).

- **Select several.** ⇧-click segments to add or remove them from the selection. Press
  **Delete** to remove them all at once, or change their type, difficulty or bike access
  together in the panel. Reshape, Split and Join work on one segment at a time.

- **Rename.** Type a name and press Return. "Rename all N connected segments" applies
  the name to the rest of the trail too.
- **Type, difficulty, bikes allowed.** Set them in the panel. Bike access you set here is
  recorded as yours, and the access view and route statistics show it as "set by you".
- **Temporarily closed.** Tick it for a closed trail. The route planner never uses closed trails.
- **Reshape.** Drag the white dots. Drag a small half-transparent dot to add a point.
  ⌥-click a dot to remove it. Orange dots are the segment's endpoints.
- **Split.** Click Split, then click where to cut the orange segment.
- **Join.** Click Join, then click another segment. The two connect at their closest ends.
  A gap of up to 500 m is bridged with a straight line.
- **Extend.** Click Extend, then click the map to add points to the end of the segment
  nearest your first click. Each click adds one point. Press Return or Esc, or click
  Done, when you're finished.
- **New Trail.** Draws a trail that isn't on the map. Click New Trail, then click point by
  point along the route. Press Return when done, then type its name. A new trail starts
  as bike-legal intermediate singletrack. Change that in the panel if needed.
- While extending or drawing, a click on another trail snaps onto it so the two connect.
  A dashed orange line previews the next point. ⌘Z removes the last point.
- **Delete.** Removes the segment.
- **⌘Z** undoes. Esc cancels Split or Join and finishes Extend or New Trail.

Edits are permanent. Every change saves right away to `data/edits.json` in this project
folder. That file holds only your changes (renamed, re-rated, reshaped, split, joined and
deleted segments), and the app re-applies them on top of the downloaded trail data at
every launch. They survive rebuilds and `tools/update_data.sh --refresh`. If OpenStreetMap
later changes a segment you edited, your version wins.

**File → Revert All Trail Edits…** restores the original data. It moves your edits to
`data/edits-backup-<date>.json` instead of deleting them. To restore a backup, rename it
back to `edits.json`. Back up or version-control `data/edits.json`; it's your work.

## App icon

`Resources/icon/topo-original.png` (topographic contour lines) is turned into a blue and green
icon by `./tools/make_icon.sh`, which writes `Resources/AppIcon.icns`. Tweak the colors at the
top of `tools/make_icon.swift`.

## Tests

```sh
./tests/run_selftest.sh   # opens a test window briefly; drives edit mode and the route planner (150 checks)
MARINTRAIL_PLANNER_SNAPSHOT=/tmp/planner.png ./tests/run_selftest.sh   # also saves a picture of the planner
```

## Data

Trails come from OpenStreetMap (Overpass API), which is what the trail apps
largely build on. Bike legality uses OSM `bicycle=*` tags. A path with no bike tag
is treated as no bikes, which is the safe default in Marin.

Difficulty uses `mtb:scale` / `mtb:scale:imba` when a trail has been rated. Otherwise
it is estimated from grade (AWS Terrain Tiles elevation): under 8% steep sections is
easy, under 16% is intermediate, and anything steeper is hard. The info card shows
whether a rating is real or estimated.

The builder also tidies OpenStreetMap's data. Trails OSM splits into many pieces (Endor
was 5) are joined into one segment, short unnamed gaps inside a named trail get its name,
and tiny unnamed dead-end stubs are removed. Segments you've edited or deleted are never
touched. Joins are recorded in `data/merges.json` so they stay the same on every rebuild.
Keep that file with `edits.json`.

Climbing and descent come from the same elevation tiles, sampled every 20 m, for every trail.
Trails you draw, extend, split, join or reshape are recalculated automatically in the background.
The tiles are about 15 m per pixel, so short, steep rollers are smoothed out; expect totals a bit
under what a GPS ride log shows.

Streets (`Resources/roads.json`) come from the same OpenStreetMap download. They aren't drawn
(Apple Maps shows them); the route planner uses them to connect addresses and trailheads. Lines
connect only where OpenStreetMap joins them, so a trail crossing a road on a bridge isn't connected
to it. Where an OSM trail stops a few meters short of the line it meets, the planner adds a short
link of at most 8 m and lists it in the route's notes. Nothing longer is ever bridged.

City trails are detected automatically. A path or walkway counts as one when it's 30–600 m
long, both ends meet a street, and it either runs mostly through residential land or never
gets more than 60 m from a street (starting on a neighborhood street). Mill Valley's
official Steps, Lanes & Paths ("SLP" in the name) always count. Long named trails like the
Dipsea don't. If one is wrong, change its Type in edit mode.
