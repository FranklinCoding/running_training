# build-network

Turns OpenStreetMap into `Reach/Resources/Network.bin` — every street,
sidewalk, park path, plaza, stair and bridge in New York that you can walk on,
and the blocks they bound.

Map data © OpenStreetMap contributors, ODbL 1.0. See
`docs/licenses/OpenStreetMap-ODbL.txt` for what that licence asks and how
Reach meets it.

This runs on a Mac. **The phone downloads nothing.** Asking a server which
street somebody is on is telling a server where somebody is, which is the one
thing this app is built not to do.

## Running it

```bash
# About 335 MB. BBBike's extracts are the polite way to take this much:
# Overpass is for queries, not for bulk.
curl -L -A 'reach-geography-build/1.0' -o NewYork.osm.gz \
  'https://download.bbbike.org/osm/bbbike/NewYork/NewYork.osm.gz'

python3 tools/build-network/extract.py NewYork.osm.gz   # → ways.jsonl, nodes.txt

cd tools/build-network
swift run -c release BuildNetwork ways.jsonl nodes.txt \
  ../../Reach/Resources/Network.bin
```

It prints what it kept, what it threw away, and how the blocks came out. Read
those numbers: if they have moved, the data has.

The build needs `Reach/Resources/Geography.bin` to exist, because it uses the
city's own boundaries to decide what is New York.

## What counts as walkable

Kept, and what each opens the fog to (see below):

| OSM | Reach calls it | Opens |
|---|---|---|
| `footway=sidewalk` | sidewalk | 18.3 m — its street, kerb to kerb |
| `footway=crossing` | crossing | 18.3 m |
| `footway`, `path`, `track`, `cycleway`, `bridleway` | path | 8 m |
| `steps` | steps | 6 m |
| `pedestrian`, footway areas | plaza | 22 m |
| `residential`, `living_street`, `service`, `unclassified` | small street | 18.3 m |
| `tertiary`, `secondary` | street | 24.4 m |
| `primary` | avenue | 30.5 m |

Dropped: motorways, trunk roads, anything under construction, and anything
tagged `foot=no`, `access=private` or `indoor=yes`. A motorway is not a thing
you walk down, and a mapper who wrote `foot=no` is telling us directly.

Most of what comes back is sidewalks — 320,000 of the million edges — because
New York's are mapped one by one from the city's own data. That is a gift. A
fix taken on the pavement snaps to the pavement rather than to the middle of
the road, which is both more accurate and more honest.

Widths are New York's own right-of-way widths: sixty feet for a side street, a
hundred for most avenues. They are not guesses, and they are why a walked
street opens from building front to building front rather than as a stripe.

## What is clipped away

The extract is a box, and more than half of it — New Jersey, Westchester, most
of Nassau — is not the city. Nodes outside the five boroughs plus a 2.5 km
margin are dropped before anything is built from them. The margin is generous
on purpose: the edge of the city is where the bridges are, and a bridge has to
stay walkable from end to end.

## Chains

OpenStreetMap splits a way wherever a mapper split it, so one block of
sidewalk can arrive as five pieces in a row. A node where exactly two edges
meet, of the same kind and the same name, is not a junction — it is the middle
of a street, and those are joined back up. A matched walk then reads as
"Bergen Street" rather than as five anonymous fragments, and the shortest-path
search has far less to get through.

## Blocks

A block is a face of the street graph, found by walking each directed edge and
always leaving by the next edge clockwise. Only roads bound blocks: sidewalks
run in pairs down both sides of every street, and letting them bound things
would make each roadway into a long thin block of its own.

The run that produced the bundled file found **59,329 blocks**, median **2.3
acres**, which is what a New York block is.

Each block stores the stretches of street that bound it and the outline it
fills in. The outline is simplified to a metre first and the area is measured
from the simplified outline — so what the map draws and what the numbers count
are the same block, which they were not in the first draft.

## Sidewalks and their streets

Each sidewalk and crossing is given the stretch of roadway it serves, plus
**where along that stretch it runs**, as a fraction.

That last part is the whole of why walking round a block works. A block is
bounded by four stretches of street, and walking round it means walking the
pavement on the block's own side of each. If a stretch only counted when its
centreline was walked, nobody on foot would ever close a block. If the two
pavements counted separately, going round once would read as half. And without
knowing *where along* the street each piece of pavement runs — pavements being
cut at every crossing — going all the way round read as seven eighths of the
way round, which is exactly what the tests caught.

## What the file holds

- 681,000 junctions, as whole microdegrees (about 11 cm).
- 1,000,000 edges: ends, kind, bridge flag, length, name, the street it serves
  and where along it, and its shape.
- 59,000 blocks: area, bounding stretches, outline.
- Every street name, once.

**About 43 MB.** That is what it costs to answer "which street is this?" for a
city of eight million people without asking anybody. The alternative is a
request per walk, which is not an alternative.
