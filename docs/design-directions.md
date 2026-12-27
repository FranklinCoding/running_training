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
| Street zoom | The opening follows the street | Reads as the street itself |
| Neighbourhood | A warm, open shape in a cool wash | Separate streets, map between them |
| Whole city | An outlined pale shape | A green network |
| One short walk at city zoom | Findable, by its outline | Findable, as a line |
| Brand new user | The city cools, but keeps its colour | New York untouched |
| Panning, one year of data | 10 drags in 10.3 s | 10 drags in 9.8 s |

### A correction to the first round

Four things in the first set of pictures were wrong, and the conclusions
drawn from two of them were wrong with them.

- **The whole-city pictures showed no layer at all.** Not a faint smudge:
  nothing. The harness took them five seconds after launch, before MapKit
  had finished, and at that zoom the veil's erasing was built as one path
  per tile holding every cell in view — five and a half seconds of work,
  which MapKit abandons without a word. Both were fixed: the erasing is
  batched like everything else, and the captures wait. The note calling
  A's city view "a faint pale smudge" was describing an empty map.
- **"One short walk" was not one walk.** It loaded every saved batch that
  overlapped the last day, and a batch can hold several days. It is now
  one outing — everything between two twenty-minute quiets — and the sign
  beside it quotes that walk's own distance and hexagons, counted by the
  same tracer the app records with.
- **The ribbon was built one stored batch at a time,** so a walk saved
  across a seam showed a gap that never happened. The fixes are sorted
  into one list first and split once, by the tracer's rules.
- **The walks cut across buildings,** because the generated presets lay
  routes on an invented grid. There is now a Real streets preset: a
  fortnight of walks along Prospect Park West, Ninth Street, Seventh
  Avenue, Flatbush, Atlantic and Vanderbilt. The A-versus-B pictures are
  taken on those.

**And the two borough numbers did not come from the same data.** Brooklyn
read 3,084 hexagons in one picture and 2,042 in another, with the map
still saying 5,937. The presets generate against today's date, and the
generators branch on whether a day is a weekend. Rebuild on a different
weekday and the first branch differs, the random stream diverges, and
every route after it is re-rolled — a third of a year's coverage moved.
The 5,937 picture was from a store built days earlier; the 2,042 one from
a store rebuilt that afternoon. Nothing was lost or miscounted; two
different generated years were being compared. Each day now draws from a
generator keyed to its own date, so a day's walks are the same whenever
the preset is built and only the ends of the window move.

### Chosen: B, painted streets

A is gone. The note below is kept because the reason it lost is worth
remembering: A said what it said by contrast with its own veil, so the two
things asked of it — let the city keep its colour, make the walks obvious —
were the same dial turned opposite ways, and the rim was a third element
brought in to hold them apart. B needed no such help.

#### What changed when it was chosen

- **The line is stroked, not beaded.** It used to be round marks laid
  along the route, which is why it looked beaded at neighbourhood zoom. It
  is now a real stroke with round caps and joins, so a corner is a corner.
  What makes that affordable is reducing the walking to the stretches of
  street it covers, each kept once however many times it was walked: a
  year of the same commute is one stroke, not three hundred. Jitter used
  to cut a repeated pass into dozens of fragments, each with a bead at
  both ends, so a run now carries on through a few repeated stretches
  before it is cut.
- **A cream edge**, the way lettering on an enamel sign is outlined. It is
  what lets the ribbon be seen over a park, where green on green
  disappeared.
- **Slightly bolder**: thirteen metres either side on the ground, between
  1.9 and 4.6 points on screen.
- **Proof that busy areas do not fill in**: a year of the same real
  Brooklyn walks is 226 hexagons and reads as the same handful of streets,
  because each stretch is drawn once. The generated one-year preset *does*
  come out as a mass, and that is the preset's doing rather than the
  layer's: its walks are laid on an invented grid and cut across blocks,
  so there are no streets there to read.

### Why it was recommended

Three reasons, in order of weight.

**A has little to reveal, so it has to be helped.** "Colour comes back"
assumes the map underneath is colourful. In the dense parts of Brooklyn
and Manhattan — the parts anyone will actually have walked — Apple's map
is white buildings, grey streets and a little yellow. Lift a cream veil
off that and what comes back is cream. Two changes make A work at all:
the veil is a cool grey rather than a warm one, so the warm ground inside
the opening reads against it; and once the cells are smaller than a few
points on screen the opening grows a rim, which is what makes one walk
findable from across the city. Both are the layer compensating for the
idea rather than the idea carrying the layer.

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

### The tuning, second round

- **A is much lighter** — 46% of a cool grey rather than 90% of a warm
  cream — so the unexplored city keeps its yellow avenues, its parks and
  its water, and a new install looks like New York rather than New York
  with the lights off.

  Lightening it alone did not work: at 46% the opening all but vanished,
  because A says what it says by contrast with the veil, and a light veil
  has less to say. So the edge now carries what the fill no longer does.
  A thin dark-green rim is painted around the opening at every zoom and
  grows as the cells shrink, which is what makes the walked corridors read
  as drawn shapes close in and a single walk findable from across the
  city. The opening is cut at the cell's circumscribed circle rather than
  its inscribed one, so neighbouring cells merge instead of leaving
  diamonds of veil between them — otherwise that rim would trace every
  cell and the honeycomb would be back.

  **This is the honest cost of A.** Each of the two things asked of it —
  keep the city's colour, make the walks obvious — takes the other away,
  and the rim is a third element brought in to hold them apart. B needs no
  such help.
- **B is half a street wide on the ground** — eleven metres either side,
  well inside the hexagon it stands for — instead of a whole hexagon.
  That is what stops a year of the same few blocks filling in as one
  mass: at neighbourhood zoom you can see the map between the streets.
  At night it is a quieter green (`#2FA97E` at 42%, down from a mint
  `#3FD69E`), which stops it glowing.
- **Both are drawn by batched round marks**, 256 to a fill, every mark
  opaque with the transparency on the renderer instead. That is what makes
  overlapping paint stop compounding, and what brought a whole-city tile
  down from five and a half seconds to a third of one.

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
- **Both layers stay.** The pick is being made on a real walk, not on
  these pictures, so Countdown and Atlas are gone but A and B are both
  still in the app.
- **Your own walks, read-only.** Test mode → Design directions → *Draw my
  own walks* opens the real database with SwiftData's `allowsSave: false`,
  so a write is refused by the framework rather than merely not attempted.
  It is off at every launch. No screenshot of it belongs in this repo.
- **You, Settings, onboarding and the app icon** are drawn. The You card
  has no geometry in it at all, so it cannot show a street, a route or
  where anybody lives, and it is the only thing the share sheet is handed.

## Enamel is the app now

The design folder was debug-only while three directions were on the table,
so a Release binary stayed byte for byte the app already on the phone.
Enamel won, so it ships: `Reach/Enamel/` is the app's own look and is not
behind `#if DEBUG`. What stayed behind it is the harness that compared the
directions, the borough pages, and test mode — verified by building for a
device in Release and reading the binary: no test-mode symbols, no unlock
code, none of the launch-argument names.

The old tab bar is gone. The rail is the navigation: Map and You, with
Settings behind You.

- **Map.** Opens on the ground you have walked rather than a fixed point
  in the city. A year of walking is read off the main actor and the ribbon
  arrives when it is ready — 358 ms for a year of real-street walks on the
  simulator — so the map is up and usable first. The overlay is only added
  once it has something to draw, because MapKit stops asking a renderer
  whose first draw produced nothing.
- **New walks appear as you walk them.** The lines are brought up to date
  from the store every three seconds while the map is on screen, and the
  fixes still waiting to be written are included, so a walk is drawn as it
  happens. It reads; it never writes, and the recorder was not changed —
  which also means it cannot announce a fix, and waiting on the hexagon
  count instead would leave the line short every time you walk a street
  you have walked before. Only the fixes after the last drawn one are
  added, and only the new lines are reduced, so walking with a year behind
  you does not re-reduce the year every three seconds.
- **Settings** keeps every control the Settings and Recording tabs had
  between them: the recording switch, the permission states and both
  buttons, the live recorder rows, today's figures, today's raw track, and
  the whole battery log with its times and percentages. The log shows the
  last 500 entries — the Recording tab showed 300, and a day of the GPS
  waking and sleeping writes a few hundred, so a log that stops before
  the morning cannot answer the question it exists for.
- **Onboarding** is the same four pages, word for word, drawn as signs.

### Six things found after it shipped

- **The overlay was not thread-safe.** MapKit draws tiles on its own
  threads while catching up adds lines on the main one, and the only
  thing between them was luck. `HexOverlay` had a lock for exactly this
  and the new one had none. Everything mutable now sits behind an
  `NSLock`, `isAnimating` included — it reads as a question but it is a
  writer, because settling folds the finished paint into the cached
  stretches. Checked under Thread Sanitizer with a year of history, lines
  arriving every fraction of a millisecond and four threads asking for
  different parts of the city: clean. With the lock taken out again the
  same test reports the race and fails, which is how we know the test
  can see one.
- **Stretches could collide and go missing.** A stretch sits in every
  bucket its bounds touch, so a tile spanning two meets some twice and
  has to recognise the repeat. It recognised them by point count and
  first x-coordinate, which two different stretches can share — and when
  they did the second was dropped and a street was silently not drawn.
  Each stretch now carries a number handed out once. An hour of live
  three-second updates, 1,200 of them, now proves every stretch made is
  still found, both from one query and tile by tile.
- **A new user's first walk would not have appeared.** `load()` hands
  back an empty overlay, the map puts it up, MapKit asks the renderer
  once, nothing is drawn — and MapKit never asks again. The walk was in
  the overlay and no tile was ever redrawn to show it. The first lines
  now arrive in a *new* overlay object, which makes the map drop the old
  renderer and build one whose first draw has the walk in it. Only the
  first: swapping every three seconds would throw away every tile
  already drawn.
- **Zoomed all the way out, a tile asked for the whole world** — and the
  lookup walked a bucket grid 16,384 cells across, a quarter of a billion
  of them, to find a few hundred. It now goes through the buckets that
  exist whenever the grid is bigger than their number.
- **Catching up got slower the longer the history.** The stroke point
  count was recomputed by walking every bucket after every add, so the
  three-second poll did work proportional to the whole year. It is
  counted as stretches are made.
- **The test map could show the last preset.** Test mode replaces its
  store object whenever the data is cleared, so the model reading it was
  reading a store nothing writes to any more. The test lines are now
  rebuilt whenever the test store's contents change — a preset built, a
  path drawn, the data cleared.

### The map's own controls

The blue dot and a way back to it are on the map again, as they were
before the restyle: a sign-shaped button in the top right, once location
has been allowed and not before, because a find-me button you cannot use
is worse than none. Pressed once it follows you, pressed again it turns
with you, and panning lets go — which MapKit does by itself and reports,
so the button never claims to be following when it is not.

### What is deliberately not shown

Boroughs, neighbourhood names and "percentage of the city" all rest on
`PreviewGeography`, which divides a published land area by one hexagon and
treats each neighbourhood as a circle. That was fine for judging a design
against generated data. It is not fine to show somebody as a fact about
their own walking, so none of it is in the app:

- the map's new-ground plate says **NEW TODAY · n**, not a neighbourhood;
- the sign says hexagons and area, with no share of the city;
- the You card has no borough bars;
- there is no Boroughs page on the rail.

All of it comes back in Stage 3, on the real 2020 Neighborhood Tabulation
Areas. The borough pages are written and still in `Reach/Design/`, behind
`#if DEBUG`, waiting for them.

## The rest of the Enamel screens

### You

The brief's rule for the shareable image is shapes and totals, never
streets, never home, never a recent route. The card holds a big area
number, the hexagon count, when you started, and two figures — and no
geometry whatsoever. It had a bar per borough when it was drawn against
generated data; those are out until Stage 3 can say which borough a
hexagon is really in. There is nothing in it to locate anybody with. It is rendered
at 3× by `ImageRenderer` and that picture is the only thing `ShareLink` is
given; the screen around it is not in the share.

Below it: ALL TIME — first walk, days with new ground, best day, hexagons,
ground covered — every figure counted from the stored cells, none
estimated, and nothing that needs a boundary nobody has drawn yet. Then STREET NAMES, four locked plates with the hint for
each. No title is shown as earned, because Stage 4 has not built them yet
and inventing one would be a lie on the only page that is about what you
have actually done.

### Settings

The one screen the brief allows to be a list, because a list is what
settings are. The Recording tab folds in: the switch, the permission
states, the Now rows, the Today figures, today's raw track, and the whole
battery log, unchanged — that log is how the recorder gets debugged and it
keeps its times and percentages.

### Onboarding

Four pages, restyled as signs with the title on an enamel plate and the
two buttons as plates rather than a tinted capsule and a grey link. The
Always-location and Motion explanations are kept word for word, including
the "Allow While Using App" then "Change to Always Allow" sequence, which
is the part that makes the iOS prompts make sense. The page studs differ
in width as well as colour, so the current page is never signalled by
colour alone.

### Icon

A sign-green field with the white keyline an enamel sign has, and one
walked route crossing it in sign-lettering cream — with its last stretch
in the signature yellow, because yellow means new ground everywhere else
in the app and should mean it here too. `tools/make-app-icon.swift`
redraws it.

## Not done yet

- The borough numbers are provisional. `PreviewGeography` divides a borough's
  published land area by one hexagon's area and treats each neighbourhood as
  a circle. Stage 3 replaces all of it with the 2020 Neighborhood Tabulation
  Areas, water and airports and cemeteries excluded.
- Street Names are Stage 4. The You page shows the shape the collection
  will take and the hint each locked plate carries; no title is claimed as
  earned, because none can be yet.
- The restyled Settings is drawn but not yet wired into the running app's
  own Settings tab; the real one still carries the controls.
- Hexagons filling in along the path you walked is built; a borough lifting
  out of the city is not.
- The borough containment test is still "within 12 km of a centre". Stage 3
  replaces it with real boundaries.
- VoiceOver labels are written on every element in all three, but have not
  been driven end to end with VoiceOver running.
