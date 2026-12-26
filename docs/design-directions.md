# Stage 2: three directions

Three ways Reach could look, each built from something real in New York, each
rendered in the app against the one-year test history. Pick one and the other
two get deleted.

The screens are in `Reach/Design/`, debug builds only, reachable from
Settings → Test mode → Design directions. A Release build does not contain
them.

Light-mode renders are in `docs/design/stage2/`. Every number in them comes
from the one-year test preset — generated walks around Prospect Heights and
Midtown, fed through the real filter, tracer and store. None of it is real
recorded history.

| | Map | Borough |
| --- | --- | --- |
| Enamel | `design/stage2/enamel-map.png` | `design/stage2/enamel-borough.png` |
| Countdown | `design/stage2/countdown-map.png` | `design/stage2/countdown-borough.png` |
| Atlas | `design/stage2/atlas-map.png` | `design/stage2/atlas-borough.png` |

## What the references actually do

Looked at current App Store screenshots for each, not write-ups.

**Flighty.** Dark, near-black, one accent. The map is the wallpaper and the
information sits on it as a dense sheet of tabular rows — `SFO 11:00AM ✈
12:00PM JFK`, aligned on a column rule, tiny all-caps labels above the values.
Status is one word in one colour. The Passport screens are the opposite: a
full-bleed poster, one enormous number, and a dry one-line caption under it
("Not bad for someone who also had a life on the ground"). Two registers in
one app: instrument, then artwork.

**Tide Guide.** The whole app is made of its subject. The hero is one number
and one word — `3.8′ Rising Tide` — and the thing under it is the tide curve
itself, not a generic chart. Everything else is small and grey.

**Moonlitt.** One palette, end to end, taken from the night sky, and the
artwork *is* the subject rendered properly rather than an icon standing in
for it.

**Fog of World.** Apple's dark map with purple dots on it, and a chrome of
levels, divisions, stars and a QR code. The map is not styled at all; the
game furniture is doing all the work, and it looks ten years old.

**Wandrer.** Default light map, magenta lines, a system sheet of toggles. It
is a tool, and it looks like one.

**WalkMap** (the closest live product to Reach). Dark map, neon street lines
per neighbourhood, and a readout at the bottom: `Center City 76.1% — 2,570 /
3,379 blocks`. Honest and useful, but the explored layer is a generic neon
overlay: cover the logo and it could be any of a dozen apps.

The gap all three competitors leave: **nobody has made the explored area look
like a material.** It is always a coloured overlay. That is where Reach can
be recognisable in a screenshot with no logo, so each direction below paints
the same hexagons as a different physical thing.

## A — Enamel

> The streets you've walked, painted on a sign.

New York labels itself in white-on-green enamel. Explored ground is a solid
painted plate with a white keyline set in from its edge, and street names
still read faintly through the paint, so the map stays a map.

- **Colours.** Sign green `#0E4A38`, enamel cream `#F2EFE6`, white keyline,
  bus-stop yellow `#F2B705`. The yellow means one thing only: something new.
- **Type.** Overpass for display — the open descendant of the Highway Gothic
  those plates were cut in — and the system font for reading.
- **Map.** Full screen. Explored area is one painted mass; individual
  hexagons show at the edges and close up.
- **Structure.** No tab bar: navigation is a bolted sign post of three small
  plates in the bottom corner. The hero is a single plate stating one number.
  A smaller yellow plate above it is the latest discovery. Recording is a
  drilled lamp in a plate at the top.
- **Borough page.** One big sign, then one plate per neighbourhood with the
  progress painted across it as a stripe; places you have not been are quiet
  lines, not plates. A yellow plate at the foot points at the nearest blank.

## B — Countdown

> The city as an arrivals board.

Borrowed from the thing every New Yorker stares at twice a day: the amber
countdown clock on the platform. Numbers are the artwork. Explored hexagons
are lit dots that merge into a shape from a distance, so the map reads as a
display rather than as a map with paint on it.

- **Colours.** Board black `#0A0B0D`, amber `#FFB000`, signal white
  `#F1F3F6`, green `#39D98A` for new, red only for stopped. The board stays
  dark in both appearances, the way a real one does; the chrome around it
  changes.
- **Type.** IBM Plex Mono throughout, tabular figures, right-aligned on a
  column rule, so no digit ever moves.
- **Map.** A window inside the instrument, about 55% of the screen, between
  the readout and the rows.
- **Structure.** Readout, map, then board rows: `LAST  Park Slope  +3`,
  `NEXT  Brooklyn Heights  3.0 KM NORTH-WEST`. Navigation is three words on a
  rule with one lit.
- **Borough page.** No map at all: a full board. Big amber percentage, then a
  ranked table with a thin amber bar under each row.

## C — Atlas

> A paper map sheet you fill in by walking.

Before anyone had a phone, New Yorkers found their way with a folded Hagstrom
sheet. Explored ground is printed on it: a red ink wash with 45° hatching,
the way a surveyor marks off a surveyed block.

- **Colours.** Paper `#F0E7D4`, ink `#1C1A16`, stamp red `#B23A2B`, ochre
  `#A8762C`. Dark mode is a night press: ink-navy paper `#141821` with warm
  cream printing.
- **Type.** Zilla Slab for display, letterpress-ish, with the system font for
  reading.
- **Map.** Full screen, washed to paper so Apple's colours sink into it.
- **Structure.** There is no card anywhere: the chrome is map furniture — a
  legend box bottom left, a scale bar, a rubber stamp for recording state,
  register marks. Navigation is index tabs along the bottom edge, like the
  panels of a folded map.
- **Borough page.** Not map tiles: a printed plate. The borough's explored
  cells drawn as ink on paper inside register marks, a title block
  (`BROOKLYN / KINGS COUNTY / SHEET 2 OF 5`), and an index with dotted
  leaders running each neighbourhood out to its number.

## Shared across all three

- One colour per borough, used identically everywhere, and never on its own:
  a borough always carries its name or its initials too.
- Two decimals below 10%, one above, so a 1 km walk still moves the number.
- Buttons respond on touch-down with a spring and a haptic; three haptics are
  defined (tap, new hexagon, new title).
- Hero numerals stop growing at the largest non-accessibility size; labels
  and prose keep scaling. Layouts rearrange rather than truncate: the Enamel
  sign post lies down, the Countdown table drops its raw-count column, the
  Atlas index drops its leaders.
- Empty states are written, not zeroed: "Walk out the door. The map fills in
  behind you."

## Fonts

All three display faces are under the SIL Open Font License, which permits
embedding in an app. The licences are in `docs/licenses/`, and the files in
`Reach/Resources/Fonts/`. Whichever direction wins, the other two families
get deleted.

| Direction | Face | Licence |
| --- | --- | --- |
| Enamel | Overpass | `docs/licenses/Overpass-OFL.txt` |
| Countdown | IBM Plex Mono | `docs/licenses/IBMPlexMono-OFL.txt` |
| Atlas | Zilla Slab | `docs/licenses/ZillaSlab-OFL.txt` |

## The recommendation: A, Enamel

**Why.**

1. It is the only one of the three that is unmistakably *New York* rather
   than unmistakably *well designed*. Countdown could be an airline or a
   parking app; Atlas could be a hiking app. Nothing else is green-and-white
   enamel.
2. It satisfies the first rule hardest. The map is genuinely full screen, and
   the explored area is a material: a painted plate with a keyline, with
   street names reading through it. Cover the logo and you still know what
   app it is.
3. It carries the rest of the app. Street Names in Stage 4 want twenty small
   pieces of artwork in one system, and a sign plate is a system: same field,
   same keyline, different words. Borough colours become plate variants. The
   shareable image is a plate.
4. Contrast holds up in sunlight. Sign green against cream, or against a dark
   map, is the highest-contrast of the three; Atlas's red ink on paper is the
   weakest.

**What I would take from the other two.** Countdown's discipline with
numbers — tabular figures right-aligned on a column rule, tiny caps labels —
for every dense list in the app. Atlas's printed figure, the explored cells
drawn as a shape with no map under them, for the borough artwork and the
shareable image, where the brief says to show shapes and totals rather than
streets.

**The case against A, honestly.** At heavy coverage the green mass is large
and the city underneath goes quiet; and green is a colour already spoken for
on a map by parks. The keyline and the show-through are what keep it legible,
and both would need testing against a year of data in bright sun, not just in
a simulator.

## Chosen: Enamel, with six changes

Enamel was picked on 2025-12-26. Six things were wrong with it as shown, and
all six are fixed in this commit.

**1. The paint hid the city.** The first version was a flat sheet of green:
Flatbush Avenue disappeared under it. The obvious fix — a blend mode, so the
green multiplies with the streets below — does not work. MapKit draws
overlays into their own layer and composites that over the map, so a blend
mode blends against the other overlays, not against the city, and the result
is an opaque sheet with no streets at all. Straight alpha is the only thing
that composites against the map.

So the paint is now **tiles and grout**. Each hexagon is drawn a little
smaller than it is, leaving a hairline of city between every pair: the street
grid, the street names and the water read straight through the lattice, and a
regular hexagonal weave cannot be mistaken for the soft blob of a park. A
union keyline runs round the whole explored area, drawn by stroking the
outline and then clearing the inside, so only the outer half of the stroke
survives. Deep green by day, cream by night — a white keyline is invisible on
a light map, whatever it does on the sign itself.

**2. Yellow means new, and nothing else.** It was also on the selected Map
button, on the recording lamp and on the nearest blank. Now: the recording
lamp is a white bulb, filled and glowing while recording, hollow when
stopped. The selected rail plate is a reverse cut — cream field, green
letters — which is how a real sign marks the one you are on. The nearest
blank is the same reverse cut, since it is a destination, not news. Yellow is
left with two jobs: the "NEW · n IN X" plate, and wet paint on the map.

**3. Apple's logo and Legal link.** The bottom bar measures itself with a
preference key and hands its height to the map as `layoutMargins.bottom`, so
MapKit moves its own furniture above the sign instead of being covered by it.

**4. The borough page leads with a picture.** The stack of plates is gone.
The page is now one drawing of the ground you have covered — the same enamel
tiles, no map under them — then one number, then one table. `ExploredShape`
takes an optional borough outline; when Stage 3 brings the real NTA
boundaries, the tiles sit inside the true shape of the borough and the
silhouette does the framing.

**5. Countdown's alignment, in the list.** Neighbourhood left in the reading
face, hexagons and percentage right-aligned on fixed columns in tabular
figures, under a ruled header. Nothing shifts as the numbers change.

**6. Touch.** Sign plates sink: scale down, shadow collapses, top edge
darkens, with a rigid tap on touch-down rather than on release — the knock
of metal going into its fixing. And new ground paints itself in: each cell
arrives as a fleck of yellow that grows to full size and cools to green,
staggered in the order you walked them, so the paint runs along your path.
The run is capped at a second and a half however many cells arrive at once,
and Reduce Motion turns the stagger off entirely.

## The explored layer: A or B

The hexagon mesh is gone from the map. Hexagons are still the counting
system, unchanged — same resolution, same tracer, same stored cells — they
are just not what gets drawn any more. Two ways of drawing instead, both
built, both in the app behind Test mode → Design directions → Explored
layer.

**A, "Colour comes back".** A pale veil over the whole city, with smooth
holes cut in it where you have been, so the real map shows through in full
colour. Plain transparency throughout: the holes are erased inside the
overlay's own layer, nothing is blended against the map, and the map
underneath is Apple's full-colour style.

**B, "Painted streets".** A see-through green band along the paths you
walked, soft-edged, as wide on screen as a street and never wider on the
ground than one hexagon across.

Both obey the same rules. Soft edges, no honeycomb anywhere. New ground
flows in along the path as it is walked. Neither joins up a GPS gap: both
are built from the tracer's own `CoverageTracer.Configuration` — 120 seconds,
500 metres, 40 metres of accuracy — so the paint covers exactly the legs the
counter counted along, and nothing claims ground that was not counted.

### What the two look like

| | A, colour comes back | B, painted streets |
| --- | --- | --- |
| Street zoom | Holes read clearly; street names crisp | Reads as walked streets, one per line |
| Neighbourhood | Weak: the hole is hard to find | Clear shape, names still readable |
| Whole city | The worked area is a faint pale smudge | Two solid dark-green masses |
| One short walk at city zoom | Essentially invisible | Small but findable |
| Brand new user | **The whole city is washed out** | New York in full colour |
| Panning, one year of data | 10 drags in 10.3 s | 10 drags in 9.8 s |

### The recommendation: B, painted streets

Three reasons, in order of weight.

**A has almost nothing to reveal.** "Colour comes back" assumes the map
underneath is colourful. In the dense parts of Brooklyn and Manhattan — the
parts anyone will actually have walked — Apple's map is white buildings,
grey streets and a little yellow. Lift a veil off that and what comes back
is white. The only place A really sings is the edge of Prospect Park, where
there is green to restore. The whole idea works where you need it least.

**A makes the city worse before you have done anything.** On a new install,
A veils the entire city: street names go faint, the map goes flat, and the
app's first impression is of New York with the lights turned down. That is
the same complaint that got us here — a busy layer making place names hard
to read — arriving from the other direction. B's new user sees New York as
it is, with one line inviting them out of the door.

**B says the true thing.** Reach records streets walked. B draws streets
walked. You can look at it and recognise the route home. A draws a region,
which is a claim about area rather than about going somewhere, and a region
is also the easier thing to confuse with a park.

A is genuinely better at night, and this is worth saying plainly. The dark
map has real colour and structure of its own, so veiling it and then cutting
it back open does reveal something. If Reach were a night-time app, A would
be a closer call. By day it is not close.

A's other advantage is that it never hides the map: it only ever
removes. B does lay paint over the city, and in the densest block of a year's
commuting it builds into a mass. That is held in check three ways — the band
is sized like a street rather than like a hexagon, it is 46% opaque, and it
sits below Apple's labels, so street names and place names stay crisp on top
of it at every zoom.

### How it is drawn, and why that shape

Worth writing down, because it was not obvious and it will matter again.

- **MapKit stops asking a renderer that drew nothing the first time.** The
  map must not be shown until the overlay it needs exists.
- **MapKit abandons a tile whose draw takes too long, silently.** Asking
  Core Graphics to stroke a year of walking — fifty thousand points, round
  joins, wide line — is such a draw. It never finishes and nothing appears.
- So the ribbon is not a stroke. It is round marks placed every 25 metres
  along the route, deduplicated on a grid, bucketed by position so a tile
  pays only for the ground it shows, each mark drawn opaque in batches of
  256 with the transparency applied to the overlay layer as a whole. Drawn
  mark by mark at 46% each, every overlap would darken the one beneath it;
  unioned into one path, Core Graphics would not finish. The busiest tile
  went from "never" to 134 ms in a Debug build this way.
- Close in, where the band is thinner than the gap between marks, the real
  lines are stroked instead: few are in view that far in, so it is cheap.
- The same fix was needed on the borough page, twice over: its drawing
  stroked every point too, and its placing function was recomputing the
  bounds of six thousand coordinates on every call.

### Also in this round

- **Units.** Miles and square miles where the phone's region uses them
  (`Locale.measurementSystem` is `.us` or `.uk`), kilometres otherwise.
  Short distances drop to feet or metres. `ReachCore/Format/Units.swift`,
  six tests.
- **Borough default.** The page opens on the borough the phone says you are
  in, worked out on the device. Outside the city, or with no location, it
  shows all five and lets you choose, and says which of the two it is. It
  never defaults to Manhattan — with nothing walked and no location, there
  is no default at all, only the chooser. The containment test is still
  provisional (within 12 km of a borough centre); Stage 3's real boundaries
  replace it.
- The borough page's drawing follows whichever style wins.

## Not done yet

- The borough numbers are provisional. `PreviewGeography` divides a borough's
  published land area by one hexagon's area and treats each neighbourhood as
  a circle. Stage 3 replaces all of it with the 2020 Neighborhood Tabulation
  Areas, water and airports and cemeteries excluded.
- Only Map and the borough page are drawn. You, Settings, onboarding and the
  app icon follow once a direction is chosen.
- Hexagons filling in along the path you walked is built; a borough lifting
  out of the city is not.
- Countdown and Atlas are still in the tree. They come out once the
  explored layer is picked.
- VoiceOver labels are written on every element in all three, but have not
  been driven end to end with VoiceOver running.
