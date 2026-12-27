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

| | on the right street |
|---|---|
| Brooklyn, 8 m drift | 99.5% |
| Brooklyn, 5 m drift | 99.9% |
| Brooklyn, 30 m drift | 74.2% |
| Midtown, 22 m drift | 79.9% |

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

| | opened |
|---|---|
| avenue | 30.5 m (100 ft) |
| street | 24.4 m (80 ft) |
| small street, sidewalk, crossing | 18.3 m (60 ft) |
| plaza | 22 m |
| path | 8 m |
| steps | 6 m |
| off the network | 26 m |

A street opens from building front to building front, which is why the
figure is the whole right of way and not the roadway. A path opens a little
wider than the path.

The fog comes in three strengths, set in Settings. Everything is drawn as
one soft-edged mask per tile, so openings that overlap are a union rather
than a pile, and there are no seams, no bumps and no hexagons.

A map with nothing on it is fogged at 55% of the chosen strength, so a new
user sees a city under haze and not a grey rectangle.

## Counting

The figures come from the shapes the map draws, not from anything else:
snapped streets at their opened width, filled blocks whole, and soft ground.
Overlaps are counted once, on a five metre grid.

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
| reading the network | 6.5 s, once, off the main thread |
| a live update | 13 ms |
| a year of walking, from cold | 98 s for 55,191 fixes (1.8 ms each) |
| the shapes for a pan | 4 ms |
| the figure on the sign | 335 ms |

The year is a one-off: it happens when the rules change, and after it the
cache carries on from where it left off.
