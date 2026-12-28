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
