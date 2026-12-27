# build-geography

Turns NYC Open Data's **2020 Neighborhood Tabulation Areas** into
`Reach/Resources/Geography.bin`, the single file the app bundles to answer
"which neighbourhood is this hexagon in, and how many hexagons are there
altogether?"

This runs on a Mac. **The phone downloads nothing**, ever — location history
never leaves the device, and a geography lookup over the network would be a
request that says where somebody is asking about.

## Running it

```bash
curl -L -o nta2020.geojson \
  'https://data.cityofnewyork.us/api/geospatial/9nt8-h7nd?method=export&format=GeoJSON'

cd tools/build-geography
swift run -c release BuildGeography nta2020.geojson ../../Reach/Resources/Geography.bin
```

It prints what it left out and how each borough compares with its published
land area. Both are worth reading; if either has moved, the dataset changed.

## The dataset

`9nt8-h7nd`, **clipped to the shoreline**. Its areas add up to **782.6 km²**
against the city's published land area of 783.8 km². The water-included
version of the same boundaries comes to about 1,213 km², and using it by
mistake would make every percentage in the app roughly a third too small
while looking perfectly reasonable. The tool therefore refuses any file whose
total is outside 700–850 km².

Each area carries an `NTAType`, which is what makes one dataset enough for
both boroughs and neighbourhoods.

## What counts, and what does not

| NTAType | What it is | Treated as |
|---|---|---|
| 0 | Residential or mixed | **Neighbourhood** — counted, listed |
| 9 | Large park | **Park** — counted, listed separately |
| 5, 6 | Rikers, rail yards, military, the UN | **Other** — counted, listed with neighbourhoods |
| 7 | Cemetery | **Left out entirely** |
| 8 | Airport | **Left out entirely** |

- **Water** needs no rule. The dataset is clipped to the shoreline, so there
  are no water polygons to leave out.
- **Airports and cemeteries** are dropped from both sides of every fraction.
  Their hexagons belong to no area, so walking one neither counts towards a
  borough nor makes a borough's total larger. Queens loses 29.2 km² this way,
  which is why its counted area is about 10% under the published figure, and
  why the published figure is not what the counted one should be compared
  against.
- **Parks count towards their borough.** Prospect Park is Brooklyn and
  walking it is exploring Brooklyn. They are listed on their own because a
  park ranked among neighbourhoods reads as a neighbourhood, and "0% of
  Marine Park" is not the same kind of fact as "0% of Sheepshead Bay".
- **Ground inside no area at all** — a bridge over the East River, a pier,
  a sliver the coastline cut off — is still explored ground. It is in your
  hexagon total and in your square mileage. It is in no borough's numerator,
  so it can never push a percentage up, and nothing can go over 100%.

## How a hexagon is placed

By **centre containment**: a hexagon belongs to the area its centre falls in.
Because the areas are a partition of the city's land, a centre is inside at
most one of them, so no hexagon is ever counted towards two places. The run
that produced the bundled file placed 345,925 hexagons with **zero** contested
between two areas; the tool prints that count, so it can never grow unnoticed.

## What is in the file

For each of the 246 counted areas: its NTA2020 code, name, abbreviation,
borough, kind, how many resolution-11 hexagons it holds, the hexagons
themselves **compacted**, and an outline to draw it with.

Compacting is what keeps it small and fast: a solid block of a thousand
resolution-11 hexagons is stored as the one resolution-7 hexagon covering it,
so 345,925 cells become 65,503. Looking a hexagon up means asking after it and
then after its parents — at most four dictionary lookups — rather than
searching a third of a million cells.

Outlines are simplified to 25 m and stored as whole microdegrees (about 11 cm).
They are **for drawing only**. The counting was already done against the
full-precision rings, so simplifying cannot move a hexagon from one borough to
another.

The whole thing is 596 KiB.

## When the city publishes a new version

Re-run the tool and read what it prints. `ReachCore`'s `GeographyTests` then
check the result: five boroughs, the right number of areas, every borough
total adding up to the city total exactly, each borough within 2% of its
published land area once exclusions are allowed for, and a list of known
places — several of them a hexagon or two from a borough line — landing where
a New Yorker would say they are.
