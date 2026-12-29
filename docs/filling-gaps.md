# Filling in the gaps

When GPS misses a stretch, the phone usually still knows something about
it. This is what Reach does with that, and — more of this document than I
expected — what it refuses to do.

## The one rule

**A gap is better than a wrong street.**

An empty street is an absence; somebody looking at it knows they have not
walked it. A painted street is a claim about their life, and a wrong one
is a lie that looks exactly like the truth. So everything here is built to
refuse: it declines far more gaps than it fills, and the tests treat a
refusal as a pass and a confident wrong answer as a failure.

## Evidence first, opinions later

Two things are stored, and keeping them apart is the whole design.

**The witness** is what the phone remembered: steps, the pedometer's own
distance, floors, and Core Motion's account of what you were doing. It is
*evidence*, it expires, and it cannot be recreated — iOS keeps about seven
days of it and then it is gone for good. So it is copied into Reach's own
storage at the first launch after a gap appears, before anything else and
whether or not a single route is ever guessed from it.

**The verdict** is what Reach made of that evidence. It is an *opinion*,
it is cheap, and it can be thrown away and worked out again whenever the
guessing gets better. There is a button in Settings that does exactly
that.

Neither touches the recorded fixes. A gap stays a gap in the stored track
whatever is decided about it, and nothing inferred is ever written back
into the record of where somebody actually was.

## What is known, and what is only preferred

The evidence amounts to three numbers: how far the pedometer says you
walked, how many steps that took, and how long the gap lasted. All three
are about *distance and time*. None of them is about *which street*.

That distinction turned out to be the whole problem. A first version
scored routes on distance, steps, time, direction and turns together, and
filled in six gaps at 53% accuracy — confidently wrong, which is the one
outcome worth avoiding. The reason is worth stating plainly: in a grid,
going along then across is exactly as far as going across then along. The
pedometer cannot tell those apart, and it never will be able to. What was
separating them was the preference for fewer turns and a tidy direction —
reasonable things to believe about how people walk, and *not evidence
about where this person walked*. They were inventing a street.

So the verdict now comes from measurement alone:

- A route must be the right **length** — within the pedometer's own error
  (about a tenth), widened by how far each end of the gap sat from the
  junctions the route had to start and finish at.
- Exactly one route that length, and no near-miss → **filled in**.
- Two to four → **unsure**: drawn as a soft area, counted towards nothing.
- More than four, or none → **left alone**.

Turns and direction still order the list. They are never allowed to
promote a route to a painted street.

### Refused outright

Before any of that, a gap is left alone if:

- Core Motion saw **a vehicle** in it, even briefly. Twenty seconds of bus
  in the middle of a walk is still a bus, and a route guessed over it is a
  street nobody walked.
- There is **no pedometer reading**, or fewer than 40 steps.
- The **steps do not cover the distance** — too much ground for the steps
  means something carried you.
- Less than half the gap was walking.
- No motion history was kept, because the gap predates this feature or
  iOS had already forgotten.

## How well it works

Cutting 1, 3, 5 and 10 minutes out of four known walks — twelve to
fourteen usable cuts depending on the seed:

| | |
|---|---|
| filled in | 1 |
| unsure (soft area) | 3 |
| left alone | 10 |
| **of those filled, mostly right** | **100%** |
| average correctness of filled routes | 92% |

The target was 95% correct on filled routes. It meets it, on a sample of
one, by almost never filling anything in. That is the honest summary:
**with steps, distance and time alone, a route through a grid usually
cannot be identified, and this now admits that instead of guessing.** The
cut it does fill is a park path, where the network itself leaves only one
way to go — which is the shape of gap where this will actually help.

A finding from building the tests, worth recording: the simulation
scenarios are spaced for the matcher, not for a clock, and work out at
2.5–3.3 m/s — faster than anybody walks. Timing is a third of the evidence
here, so the tests re-stamp the same positions at an ordinary walking
pace. Other tests are unaffected, but the scenarios should probably be
re-timed at some point.

## A street is not three streets

The first version compared routes edge by edge. A street in this network
is a roadway and up to two pavements, so walking up one side and walking
up the other looked like two different routes up the same avenue — and
with three edges to a block, a straight avenue could produce four
"rivals" that were all the same street. The guesser then refused the
gap, truthfully reporting that several routes fitted, while in fact
there was only ever one way to go.

Candidates are now collapsed by street before they are counted against
each other, and alternatives are found by shutting a whole street rather
than a single edge: shutting one edge of a roadway only sends the search
up the pavement beside it, which is no alternative at all. That one
change took the number of gaps filled from 5 to 23 out of 147.

## Measuring the ends

A route is measured junction to junction. A walk begins and ends
mid-street. The difference is tens of metres at each end and it is the
difference between a route that fits the pedometer and one that looks a
block too long.

It is now measured rather than allowed for by widening the tolerance,
and the sign matters: if the route sets off along the very block the fix
was standing on, that route counts ground the walk did not cover, so the
remainder comes off; if it sets off anywhere else, the walk included
getting to the junction first, so it goes on. The first attempt added it
both ways, which made every route about fifty metres too long and
refused almost everything. The second compared by street, which was too
coarse — a mile of avenue is one street, so a fix three blocks back
looked like it was on the route's first block — and took the distance
off when it should have added it. It is the same stretch of road only if
it is the same block, counting a roadway and its own pavement as one.

## The results

147 cuts of 1, 2, 3, 5, 8 and 10 minutes across five walks and six
seeds, plus 18 gaps of 3 to 8 blocks up straight avenues in three parts
of the city:

| | gaps | filled | unsure | left alone |
|---|---|---|---|---|
| Mixed walks | 147 | 23 | 32 | 92 |
| Straight avenues | 18 | 7 | 7 | 4 |

Of the 23 filled in the mixed set, 20 are at least 80% on the ground
that was actually walked, and the average is 94.7%. All 7 avenue fills
are 100% right.

Correctness is measured on the ground — the share of the guessed line
lying within 25 m of the real one — and not by comparing street names.
Comparing names was the first attempt and it is unfair to parks: a path
with no name is its own street for every segment, so two routes along
the same gravel can share no identity at all and score zero. One fill
that looked like a complete miss by name turned out to be 63% right on
the ground.

## A fresh trial, on ground the rules were not tuned against

The 147 cuts above were used to *find* the rules, so they cannot also
judge them: every change was made knowing what they contained.
`GapFillingFieldTests` is a separate trial on new seeds in all five
boroughs, with five shapes — straight runs, single turns, detours, loops
and parallel avenues — at three lengths each.

1,338 cuts. 151 filled, 504 unsure, 683 left alone. Counting a fill as
correct only when at least 95% of the drawn line is on the street
actually walked:

| shape | cuts | filled | unsure | left | correct | on street | of walk covered |
|---|---|---|---|---|---|---|---|
| straight | 258 | 34 | 118 | 106 | 33/34 (97.1%) | 99.6% | 99.2% |
| one turn | 265 | 34 | 107 | 124 | 32/34 (94.1%) | 99.3% | 99.4% |
| detour | 272 | 22 | 85 | 165 | 19/22 (86.4%) | 91.8% | 96.1% |
| loop | 278 | 28 | 95 | 155 | 25/28 (89.3%) | 96.7% | 97.8% |
| parallel avenues | 265 | 33 | 99 | 133 | 31/33 (93.9%) | 95.4% | 95.1% |
| **straight** | 258 | 34 | 118 | 106 | **33/34 (97.1%)** | 99.6% | 99.2% |
| **turning** | 1,080 | 117 | 386 | 577 | **107/117 (91.5%)** | 96.2% | 97.2% |
| **all** | 1,338 | 151 | 504 | 683 | **140/151 (92.7%)** | 96.9% | 97.7% |

Where it refuses, and why:

| reason | count |
|---|---|
| several routes are all the right length | 434 |
| no route matches the distance walked | 329 |
| several routes are the right length | 316 |
| only one route is the right length, but not enough is known | 151 |
| another route is nearly as good a fit | 36 |
| the only fit leaves the street grid | 34 |
| no route fits what the pedometer says | 23 |
| no walkable route joins the two ends | 15 |

Every figure above is from two consecutive runs that agreed exactly. An
earlier version of this table did not: its parallel-avenues row said 34
filled and 32 correct, which came from a run made before the last of the
ordering fixes, while the totals row came from after. The rows did not
add up to the totals, and the totals were the ones to believe.

One difference between runs survives, and it is worth naming rather than
hiding, because the point of the determinism work was that there should
be none. The verdicts are identical — the same 151 filled, the same 140
correct, the same route drawn for each. But two of the refusals swap
which reason they record: "several routes are all the right length" and
"the only fit leaves the street grid" trade two cases between them. Both
are refusals and the outcome is the same either way; what varies is only
which check happens to fire first on a tie. The decision is reproducible;
the sentence explaining two of 1,187 refusals is not yet.

## Only named streets may be claimed

A route that uses a park path, steps, a plaza or an unnamed track can be
drawn soft at best. That rule refused 32 fills in the trial. It exists
because every bad fill in the earlier work was a park path: a park
offers several ways round of much the same length, and steps and
distance cannot separate them, so a wrong route of the right length wins
unopposed. A street grid at least constrains the answer.

## Looking for real alternatives, not variants of one route

Three versions of the search, each wrong in its own way:

1. **Shut one street of the shortest route and ask again.** Keeps
   returning versions of the same journey. It filled gaps confidently
   because it had not looked at the competition.
2. **Yen's k-shortest paths, stopping at the fourteen shortest.** Finds
   genuinely different routes — but a walk that took a detour is longer
   than all fourteen, so the route actually walked was never a candidate
   and the gap was refused for "matching no route" when the truth was
   that nobody had looked. 328 of the refusals above are still this, and
   they are honest ones now.
3. **Yen's, run until the next route would be longer than the pedometer
   allows.** What is wanted is not the shortest routes but the routes of
   about the right length. Then "only one route fits" is a claim about
   every route there is, which is what filling a gap in asserts.

If the search stops at its own budget rather than passing the top of the
band, the gap is downgraded to unsure, whatever it found. A claim of
uniqueness is worthless if the search was truncated.

## Two kinds of nondeterminism, both found by the trial

The counts moved between identical runs, which should not happen and
made every figure unquotable.

The guesser returned its candidates out of a dictionary, so two routes
of equal score came back in a different order each run, and the same gap
was filled on one run and left alone on the next. Swift's sort is not
stable either, and in a grid equal lengths are everywhere — along then
across is exactly as far as across then along. Both orders are total
now, down to comparing the street sequences themselves, and there is a
test that judges one gap seven times and insists on the same answer.

The trial's own walk generator took its first edge from an unordered
lookup, so each run invented different walks. Sorted.

## Drawing is off, at 92.7%

140 of 151 is 92.7%, against a bar of 95%, so drawing is off. The switch
is `GapDrawing.isOn`, with the measured figure beside it and a test that
fails if the two ever disagree.

Everything behind the switch is built and tested. Verdicts are worked
out; the stretches are stored trimmed to the gap's real ends rather than
lighting whole blocks; filled ones go into the fog and the counting
through the same door as walked streets, so a street drawn as walked is
a street the numbers know about; unsure ones go in as doubtful
stretches, which the explored network already draws soft and counts
towards nothing. Guesses go into a copy of the explored network and
never into the saved snapshot, so they stay rebuildable and can never be
mistaken for a street somebody actually walked down.

What is missing is turning routes: 108 of 118, or 91.5%. Straight runs
are 33 of 34 and a single turn 32 of 34; detours are 19 of 22. A rule of
"fill nothing that turns a corner" would clear the bar, and is the
obvious next thing to try — but tuning it on this trial would spend the
one independent measurement there is, so it needs fresh ground of its
own.

## What is not built yet

**Inferred routes are not drawn on the map.** The verdicts are worked out
and stored, and Settings reports how much of the map they would account
for, but feeding them into the painted streets and the soft areas is not
wired in. That is deliberate sequencing rather than an oversight: the
evidence expires in a week and the drawing does not, so the capture
shipped first.

What that means in practice: install this, and the pedometer and activity
history for the recent gaps are safe. The drawing can follow at any time,
against evidence that would otherwise be gone.
