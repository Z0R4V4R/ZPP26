# Marin Trail Project

Mountain bike trail map for Marin County, CA. Native macOS app on Apple Maps (MapKit, no API key).

## Build & run

```sh
./build.sh --run          # builds "build/Marin Trail Project.app" and opens it
./tools/update_data.sh --refresh   # re-download trail data and rebuild Resources/trails.json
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

## Controls

- Two-finger scroll: zoom in/out around the pointer
- Click and drag: pan
- Pinch: zoom
- Click a trail: name, legality, difficulty, length and elevation gain. Esc closes the card.
  Elevation gain is the climbing when the trail is ridden uphill (the harder direction).
- The ☰ button in the top-right corner lists every mouse and keyboard control.

## Editing trails

Click **Edit Trails** (or press ⌘E), then click a segment to edit it. Trails are easier to
click in edit mode (the click target is wider).

- **Select several.** ⇧-click segments to add or remove them from the selection. Press
  **Delete** to remove them all at once, or change their type, difficulty or bike access
  together in the panel. Reshape, Split and Join work on one segment at a time.

- **Rename.** Type a name and press Return. "Rename all N connected segments" applies
  the name to the rest of the trail too.
- **Type, difficulty, bikes allowed.** Set them in the panel.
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
./tests/run_selftest.sh   # opens a test window briefly, drives edit mode with synthetic clicks/drags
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

City trails are detected automatically. A path or walkway counts as one when it's 30–600 m
long, both ends meet a street, and it either runs mostly through residential land or never
gets more than 60 m from a street (starting on a neighborhood street). Mill Valley's
official Steps, Lanes & Paths ("SLP" in the name) always count. Long named trails like the
Dipsea don't. If one is wrong, change its Type in edit mode.
