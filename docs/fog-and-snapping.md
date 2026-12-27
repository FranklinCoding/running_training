# Walks on real streets, and a map that is fogged except where you have been

This replaces the green line. What the map shows now is the city under a
cool fog, with the streets and paths you have actually walked opened up to
full colour and brightness.

## Where the streets come from

`Reach/Resources/Network.bin` holds a walkable network of New York built
from OpenStreetMap. It is in the app: nothing is downloaded, now or ever.

- **Source**: the BBBike extract of New York,
  `https://download.bbbike.org/osm/bbbike/NewYork/NewYork.osm.gz`.
- **Licence**: Open Database Licence 1.0. The credit is in Settings, under
  MAP DATA, with a link to `openstreetmap.org/copyright`. The full terms
  are in `docs/licenses/OpenStreetMap-ODbL.txt`.
- **Builder**: `tools/build-network`, which documents every rule it applies
  in its own README. It takes about twenty minutes and is run by hand.
- **Size**: 43 MB, which takes the app from 3 MB to 46 MB.

What is kept: sidewalks, crossings, footpaths, steps, plazas, and the
streets themselves, including bridges. What is dropped: motorways and
anything else a person may not walk on, and everything outside the city and
a 2.5 km margin around it, so bridges keep both ends.

| | count |
|---|---|
| edges | 1,001,887 |
| total length | 36,225 km |
| junctions | 681,340 |
| blocks | 59,329 (57,485 of them ten acres or less) |

## How a walk is matched to it

`MapMatcher` takes a whole walk, not one fix at a time. It is a hidden
Markov model solved with Viterbi:

- **Emission**: how far a fix is from a candidate piece of street, and
  whether the direction the phone was moving agrees with the way the street
  runs. The distance is weighed against the accuracy the phone reported, so
  a fix that says "within 40 m" is not treated as though it said 5 m.
- **Transition**: the difference between how far it is along the network
  between two candidates and how far it is as the crow flies. A pair that
  would need a detour to connect is unlikely; a pair that cannot connect at
  all is impossible.
- **Gaps**: more than 45 seconds or 180 metres between fixes ends the leg.
  A subway ride is a hole in the map, never a line across it.

That is what makes two parallel streets work. Each fix on its own is
ambiguous — a 20 m error in Midtown reaches the next street over — but a
whole walk is not: taking the wrong street means paying for a detour at
both ends.

### What it gets right

Measured against routes built from the network itself, so the answer is
known before the matcher is asked:

These were measured against error that behaves like GPS error: the stated
number of metres per axis, wandering slowly rather than jumping about,
with fifteen degrees of noise on the heading and one fix in six having no
heading at all. An earlier version of these tests asked for `drift / 2`
from a generator whose deviation is a third, so "22 metres" was in fact
about eight, independent at every fix and with a perfect heading on each.
It reported 99.5% and 79.9%. Those were the scores for a problem nobody
has.

Both numbers are given: how much of what was painted is on a street that
was walked, and how much of the route that was really walked was found.

Both figures count only the streets the map lights. Walking the matcher
is unsure of is drawn as haze and counted as ground, but it is not a
street in these numbers, so "route found" is the share of the walk the
map is willing to name.

| | on the right street | route found |
|---|---|---|
| Brooklyn, 8 m drift | 95.0% | 79.1% |
| Brooklyn, 5 m drift | 95.1% | 80.0% |
| Brooklyn, 30 m drift | 62.8% | 70.9% |
| Midtown, 22 m drift | 66.2% | 57.3% |

### How sure is sure

The first version of this asked the wrong question. It counted what
fraction of a leg's fixes had been placed on *some* street, which in
Midtown is nearly all of them whichever avenue the match picked — so a
walk up Sixth that came back as Seventh scored full marks and the map lit
Seventh brightly.

It is now asked per stretch, and it asks how clearly that stretch beat the
streets it could have been instead. Two kinds of evidence, added:

- **How far ahead the route is.** Viterbi's running score already carries
  the whole walk behind it, so the gap between the best route along this
  street and the best route along any other, at the fixes that chose it,
  is the evidence that the route went this way.
- **How consistently the fixes preferred it.** The margin between this
  street and the next-nearest at each fix, added up along the walk. A
  street chosen slightly but repeatedly becomes certain; one that only
  ever drew level never gets past a half however long it runs.

A wrong street often has one of these — in Midtown "I was on Seventh all
along" is a perfectly coherent route — and rarely has both.

The two sides of an avenue, and a sidewalk and the roadway it belongs to,
are one street for this purpose: being unable to tell a street from its
own pavement is not doubt about where somebody walked. Getting that
grouping wrong was worth most of the difference on its own — a named
roadway was keyed by its name and its unnamed sidewalk by the roadway's
index, so the two never matched, every street was counted as its own
rival, and nearly every match looked like a coin toss.

Midtown's brightly lit streets went from 56.7% right to 66.2%. What the
change holds back is not lost: it is drawn as haze, and it still counts
towards the square mileage and the percentages.

### Going round a block

Whether somebody went round a block and which of two parallel streets each
side was are different questions. A walk can settle the first and leave
the second open, and when it does the block still fills: the perimeter is
counted from the doubtful stretches as well as the lit ones. Needing nine
tenths of the way round is what keeps that honest — walking one street
alongside a block never comes near it.

### Bumps beside the street

A few fixes thrown fifteen metres sideways — a tall building, a tree, a
bus shelter — used to open a blob of soft ground on the verge of a street
somebody was plainly walking down. Two things did it. The matcher opened
the *whole* of a stretch as raw track when any part of it went
unexplained, so one bad moment in two hundred fixes became two hundred
fixes' worth of blob; it now opens only the unexplained part, with a fix
either side so it joins up. And soft ground is now measured against a
street's width plus sixteen metres rather than its width alone, because
landing in the verge of a street you are walking is the phone being wrong
about where you are. Actually leaving the pavement takes you further than
that, and crossing a lawn still opens a lawn.

### Where the missing route goes

Worth saying plainly, because the obvious guess was wrong. In Brooklyn the
matcher does not lose its way: it cuts the route and starts again zero
times in eleven walks, and only five per cent of what it paints is on a
street that was not walked. The match is simply shorter than the walk —
about 250 m of it on five whole streets the walk went down and the match
placed nowhere, and about 100 m in ends that stop short of the corner.

The cutting-and-restarting that does happen is in Midtown, and the holes
it left are now filled: where the matcher picks the route up again within
a few seconds and there is a way along the streets from one side to the
other, short enough to have been walked in the time, the gap is joined.
A subway ride can never be joined this way, because the walk was already
split into separate legs at every gap in time and every jump too far to
have been walked, so the two sides of a train journey never meet here.
That alone moved Midtown's route-found from 61% to 65%.

And the hard cases, each built on purpose:

| | on the route walked |
|---|---|
| Round the block | 100.0% |
| A park path | 97.3% |
| Over the bridge | 99.7% |
| Two close parallel streets | 100.0% |
| Midtown drift | 92.6% |
| A subway gap | 100.0% |

Crossing a lawn is the seventh case and has no percentage, because the
right answer is to match nothing at all.

## Away from the network

If the fixes stay more than 32 metres from every street and path for 40
seconds or 35 metres — a lawn, a beach, a plaza the map does not have —
nothing is snapped. Soft ground is opened there instead, 26 metres wide,
which is wider than a path and reads as "about here" rather than "exactly
here".

## Blocks

Walk about 90% of the way round a block and the whole block fills in. The
90% is measured across every walk ever, not one walk, so four evenings of
one side each is a filled block on the fourth evening. Corners get ten
metres of slack: you cannot be at both ends of a block without having been
in the middle of it, and a sidewalk stops being a sidewalk a few metres
before the junction.

Only blocks of ten acres or less fill in. Prospect Park is one enormous
block, so walking round it opens the path round it and nothing else.
Larger places fill in path by path.

## What is drawn

A sidewalk is not opened as a sidewalk. Walking one puts the walking onto
the street it belongs to, centred on the street, at the street's width —
because that is what a sidewalk is: one side of a street. Opening an 18 m
band down the sidewalk itself was centred on the wrong line, so it ate half
a building on one side and left the middle of the road fogged on the other.

| | opened |
|---|---|
| avenue | 30.5 m (100 ft) |
| street | 24.4 m (80 ft) |
| small street | 18.3 m (60 ft) |
| plaza | 22 m |
| path | 8 m |
| steps | 6 m |
| off the network | 26 m |

A street opens from building front to building front, which is why the
figure is the whole right of way and not the roadway. A path opens a little
wider than the path.

In the dark, a soft light edge runs along the inside of every opening. It
is read straight off the same mask the fog is: brightest where the mask is
halfway, nothing at either end. Dark fog over a dark map is a small
difference however much of it you add, and the light is what makes a walked
street read as walked.

The fog comes in three strengths, set in Settings. Everything is drawn as
one soft-edged mask per tile, so openings that overlap are a union rather
than a pile, and there are no seams, no bumps and no hexagons.

A map with nothing on it is fogged at 55% of the chosen strength, so a new
user sees a city under haze and not a grey rectangle.

## Counting

The figures come from the shapes the map draws, not from anything else:
snapped streets at their opened width, filled blocks whole, and soft ground.
Overlaps are counted once, on a five metre grid.

Mileage is counted the same way the map is drawn — a street and both its
sidewalks are one street, not three. Counting the raw matched edges instead
said 372 km for a year of test walks where the map showed 178 km of street.

## Memory

The street map is forty-three megabytes of tables that a walk reads a few
hundred bytes of. Read into Swift arrays it came to eighty-six megabytes,
all of it dirty, all of it built at launch whether or not anybody looked at
Queens that day, and none of it something the system could take back when
it needed room — so an app woken in the background to write down one fix
was an app holding the whole city, and the first one iOS would close.

It is now mapped rather than read. The file is the memory: a page arrives
when something reads that part of the city, and the system may drop any
page whenever it likes, because it can always get it again from the bundle.
That is "only what is on screen" at the finest grain there is, and it needs
no tiles and no decision about what counts as nearby — the walk decides by
walking. Snapping is unchanged by it, including where a walk crosses from
one part of the city to the next; a test lays the same walks down both ways
and checks that every leg comes out on the same streets in the same order.

The index over the tables — which edges touch which junction, which
sidewalks belong to which street, what is near a point — is thirty
megabytes of counting over a million edges. Shipped in the app it would be
thirty megabytes of download for everybody for ever; worked out at every
launch it is seconds of waiting and thirty megabytes of memory for the
session. It is worked out once on the phone, written to Application
Support, and mapped ever after. Losing it costs a few seconds, once.

Going off screen gives all of it back: the street map, the drawn shapes,
the cache in memory. Recording never touches any of it.

### What it measures out at

Physical footprint — what iOS reads when it decides what to close — in an
optimised build, on a simulator, with a new install each time.

A word on the instrument before the numbers, because it matters more than
the numbers do. A single pair of readings is worthless here: the simulator
shares the Mac's memory, and two runs of the *same* build half an hour
apart differ by twenty megabytes. Eight paired runs were taken, each build
measured immediately after the other on a fresh install.

Medians of the last three pairs, which were taken back to back on the
final build and are internally consistent:

| | d3e0a7d | now | difference |
|---|---|---|---|
| map open | 77.5 MB | 79.8 MB | +2 MB |
| in the background | 98.8 MB | 85.0 MB | −14 MB |

Across all eight pairs the on-screen difference ranged from +2 MB to
+20 MB and the background difference from −14 MB to +21 MB, with the
machine's own state explaining more of the spread than the builds do.

What can be said with confidence, because it held in every sample: the
on-screen cost is far inside the fifty-megabyte target — at worst 40% of
it, for a feature holding a forty-three megabyte map of the city — and
the background figure never ran away. What cannot be said from a
simulator is a background number to the megabyte. The log is the better
evidence there: going off screen prints "snapping released", "street
network released", "geography released" and "openable ground released",
and the recorder carries on without any of them.

### Checking it on a phone

1. Open the project in Xcode and run Reach on the phone (⌘R).
2. Click the **Debug navigator** (the dial icon in the left bar), then
   **Memory**. The gauge shows the live footprint.
3. Let the map finish drawing and read the number.
4. Swipe up to the Home Screen, leave it half a minute, and read it again.
   It should fall, not rise. That fall is the whole point of the work: it
   is what makes iOS less likely to close the app while it is recording.
5. For a figure without Xcode attached, Terminal: `footprint -p <pid>`
   against a connected device.

Read "physical footprint", not "resident size". Resident size counts the
mapped file's clean pages — pages the system can drop at any moment and
reload from the bundle — and reads several times higher while costing the
app nothing.

## While a walk is happening

The walk in progress is provisional. Every few seconds it is matched again
from its first fix and the previous answer is thrown away, rather than
added to. A walk being matched as it happens is matched on half the
evidence — the matcher cannot know you were heading for the corner until
you turn it — so its first guesses are its worst ones. Kept, they would
leave streets you never walked and blocks that filled in by mistake, and
nothing would ever take them off the map again.

A walk counts as over three minutes after its last fix, which is four times
the gap at which the matcher itself ends a leg. Only then is it written
down. A walk that goes on for three quarters of an hour without a pause has
its early part settled anyway, so the work per update stays flat.

The map follows the walk by the clock, every few seconds, and not only when
new ground is reached: walk down your own street and no new hexagon is
reached all day. If no new fix has arrived since the last update, nothing
is done at all.

## Where it is kept

`Snapped.bin` in Application Support: the covered intervals, the filled
blocks and the soft ground. It is a cache and nothing else — the recorded
fixes are the record, nothing writes to them, and everything here can be
thrown away and worked out again. It is thrown away when the rules change,
when the street map changes, or when the recorded fixes stop looking like
the ones it was built from.

Hexagons are still how coverage is stored in SwiftData, unchanged, so no
migration was needed and nothing recorded was touched.

## How long it takes

Debug builds, on a simulator, which is the slow case:

| | |
|---|---|
| reading the network | 3.1 s, once, off the main thread, only while on screen |
| a live update | 12 ms |
| a year of walking, from cold | 83 s for 55,191 fixes (1.5 ms each) |
| the shapes for a pan | 3 ms |
| the figure on the sign | 142 ms |

These are a debug build on a simulator; an optimised one is several times
faster again. The year is a one-off: it happens when the rules change, and
after it the cache carries on from where it left off.

The two blobs that hold the street shapes are read as windows onto the
mapped file rather than copied out of it. Copying them made every one of
these four or five times slower and left forty megabytes resident and
unreclaimable — the one thing mapping the file was meant to avoid.

Peak memory, measured on the simulator with a year of walking and the map
open, is 478 MB, against 463 MB for a new user with nothing recorded at
all: a year of walking costs about fifteen megabytes. The floor is the
street map and a debug build, not the data, so the figure does not grow
with use.

The street network is never read while the app is in the background. iOS
wakes this app to record a fix, and reading forty-three megabytes to draw a
map nobody is looking at is how a walking app becomes the reason somebody's
phone is flat.
