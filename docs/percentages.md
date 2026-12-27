# The percentages

Stage 3. What share of a borough, a neighbourhood or the city you have
walked, measured from the map itself.

## The rule

**The numbers are the map, divided by the same kind of thing as
themselves.**

The top of every fraction is the ground the map is showing as open, on the
same five metre grid the square mileage is counted on: streets at the width
they open, blocks filled, soft ground. Nothing is counted that is not drawn
and nothing drawn is left out.

The bottom is not the land. Nobody walks every square metre of Prospect
Park, and a number that cannot reach 100% means nothing at the top end —
against its land, walking every street in Park Slope comes to about a
third, and then the number stops moving however much more you walk. The
bottom is **the ground this map would open if you walked every street,
path, plaza and stair in the place, and every block they go round**. So
100% is a real thing, and what it means is "I have walked all of this".

523.7 km² of New York can be opened, across 245 places. Seventeen places
have nothing to walk — open water, the runways — and they are shown as
having nothing rather than as 0% for ever, because 0% for ever reads as a
reproach for something nobody can do.

## Nothing goes over 100%

Soft ground off the street network is real ground and goes into the city's
square mileage, but a place's share is clamped to what there is to open
there. The same for squares that land just outside a boundary. A number
over 100% in an app about walking a city would be the most obviously wrong
thing on the screen.

The tests hold it to this: walking every street in a neighbourhood reaches
the high nineties; laying a seventh of the entire city's streets down at
once, plus a kilometre of walking across open water, leaves every borough,
every neighbourhood and every park at or under 100%; and the places add up
to their borough, and the boroughs to the city, to the square metre.

## Where the bottom of the fraction comes from

`tools/build-geography --openable` walks the street map, stamps every
street and path at the width the map would open it and every block small
enough to fill, on the same five metre grid, into a bitmap of the whole
city — four megabytes, where a set of numbers would have been a gigabyte.
Then it asks each opened square which neighbourhood it is in and adds it
up. The answer is 2.7 KB, bundled as `Openable.bin`.

It is a property of the street map and the city's boundaries. Neither
changes on a phone, so neither does this.

## What a square belongs to

The same placement the rest of the app uses: a square is placed by the
hexagon its middle falls in, and that hexagon belongs to exactly one
neighbourhood. So a square cannot be in one place on the map and another
in the figures — the two are one measurement, shared out.
