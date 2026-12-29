# Background recording

Reach is only worth anything if it records the walk. This is what broke,
what changed, and what is still unproven.

## What broke

A real walk with Always permission came back with gaps of several blocks.
The recorder's own log said:

    4:48  moving      GPS on (onFoot)
    4:54  stationary  GPS off, waiting to leave

Six minutes is `noFixTimeout` exactly, and the message is the one printed
when *no fix ever arrived*. So Core Location delivered nothing for six
minutes while a person was walking down a street, and the app responded by
switching GPS off and waiting to be woken.

Two separate faults, and both had to be fixed.

### Core Location stopped delivering

The updates were asked for like this:

    manager.distanceFilter = 5              // 20 in a vehicle
    manager.showsBackgroundLocationIndicator = false
    manager.startUpdatingLocation()
    manager.startMonitoringSignificantLocationChanges()

Three things there are reported to get an app suspended since iOS 16.4: a
distance filter, a hidden background indicator, and running the standard
service and significant-change monitoring together. The evidence for the
16.4 change is developer reports rather than an Apple document — the
release notes have no Core Location section, and the clearest statement is
a forum reply — so treat the *mechanism* as unconfirmed. The *fix* does
not depend on being right about the mechanism: each change is defensible
on its own, and together they remove every known way to be suspended.

- **No distance filter while moving.** This is the important one. A
  distance filter means Core Location has nothing to hand over until you
  have moved five metres, and an app that is handed nothing is an app the
  system can suspend. Every fix is now asked for, and the thinning happens
  in `FixThinner` after the policy has seen it.
- **The background indicator is shown while moving.** Hiding it is
  reported to cost the background. It is also what the person is owed:
  the app is using their location with the screen off.
- **A `CLBackgroundActivitySession` is held for as long as updates run.**
  Apple's documented way to say that background location use is
  deliberate. It is created in `beginUpdates`, before
  `startUpdatingLocation`, which means it also comes back when iOS
  relaunches the app into the background for a geofence or a significant
  change — the case that has to work and cannot be tested in a simulator.

`CLServiceSession` was considered and not used: it is iOS 18, and Reach
supports iOS 17. `CLBackgroundActivitySession` is iOS 17 and does the job
at the deployment target. `CLLocationUpdate.liveUpdates` was considered
and not used either — it would replace a working, restartable service
with one whose restart behaviour from a background launch we would then
have to learn, during a bug about exactly that.

### The policy read the silence backwards

This was the worse fault, because it turned a recoverable problem into
lost data.

`TrackingPolicy` decided you were standing still when fixes stopped
arriving. Under the old settings that was *almost* reasonable: with a five
metre distance filter, no fixes genuinely did mean "has not moved five
metres". So silence was evidence of standing still, and after six minutes
of it the policy switched GPS off — which is the one response you cannot
recover from, because with GPS off no fix can ever arrive to prove it
wrong. The app then sat waiting for a geofence that was never set, because
there had been no fix to anchor it.

With no distance filter the phone sends a fix about every second whether
you move or not, so silence now means something quite different: the
updates have stopped. The policy reads it that way.

- Silence longer than `stallTimeout` (45 s) while moving is a **stall**,
  not a dwell.
- A stall asks for the updates again — stop, then start, with a fresh
  session — at most once per `stallTimeout`.
- **While Core Motion says you are walking, it never switches GPS off.**
  The silence is the phone's fault, not yours, so it keeps asking.
- With nothing from Core Motion to go on, it still gives up at the same
  six minutes as before, rather than hunt for a satellite indoors until
  the battery is flat.

Standing still with the fixes still arriving is untouched: that is the
ordinary end of a walk and it still ends it after three minutes.

## Three states, not two

GPS at full power or GPS off was never the right choice, because GPS off
cannot be recovered from without starting location updates from the
background — the unreliable thing. There is now a middle state.

| | GPS | Accuracy | App |
|---|---|---|---|
| **moving** | full | best (10 m in a vehicle) | awake |
| **resting** after ~3 min still | on, cheap | **100 m** | awake |
| **stationary** after ~30 min still | off | — | asleep, waiting for a wakeup |

Resting answers from Wi-Fi and cell towers rather than the GPS chip, so
it costs a fraction of moving — and the updates keep arriving, so the app
is never suspended and coming back is a property change rather than a
background start. Going from resting to moving takes one fix or one Core
Motion event.

**Not three kilometres.** Three kilometres would be cheaper still, but the
same iOS 16.4 reports that started all this advise 100 m or better to stay
alive, and an accuracy so coarse that no update ever arrives would put us
straight back where we began. Three kilometres exists as a test option in
the debug build and nowhere else.

**Silence alone never switches GPS off.** Reaching the stationary state
needs evidence: either Core Motion saying outright that you are standing
still, or its stored history, asked at the moment of the decision,
reporting that nothing moved in the last half hour. If Core Motion cannot
be asked at all — permission refused, or an iPad without the hardware —
the old six-minute timeout stands as a safety valve, because otherwise the
phone would search for a satellite all night.

### A steady walk is one Core Motion event

Core Motion reports *changes*, not a heartbeat. Walk steadily for an hour
and it may send a single "walking" event at the start. The old code
expired that after sixty seconds and then had nothing, so three minutes of
quiet could switch GPS off mid-walk — the second half of the original bug,
and it survived the first fix.

The activity is now **latched**: the last confident reading stays current
until a different confident reading replaces it. One "walking" event
carries the whole walk. There is a test that does exactly that — one
event, two minutes of fixes, then ten minutes of total silence — and
requires that GPS is neither switched off nor reduced.

### Tunnels

A forty-minute subway ride used to mean a restart every forty-five seconds
for the whole ride. The interval now doubles after each unanswered kick,
up to eight minutes, so the same ride costs a handful. Recovery does not
wait for the backoff: the first fix at street level resets everything at
once and goes straight back to full accuracy.

## Battery, and what the evidence already says

One day's iOS Battery Usage, from the walk that started this: **5 minutes
on screen, 19 minutes in background, 2% used**, over a session of 66
minutes.

Read that again, because it is the whole diagnosis in three numbers. The
session lasted **66 minutes** and the app ran for **19** of them. It was
suspended for roughly two thirds of the walk. And it used **2%** — which
means battery was never the constraint. There was headroom all along to
spend on staying alive, and the old design spent it on being asleep.

That is also why the field trial measures *app awake as a percentage of
elapsed*. It is the cheapest suspension detector there is: the tick fires
every 30 s while recording, and a tick that comes late is time the app was
not running. One number, and it should now be near 100%.

### Working targets

| target | realistic? |
|---|---|
| ~5% per hour walking | **Probably, and probably pessimistic.** Continuous full-accuracy GPS is usually quoted near this. Your own figure was 2% for a whole day including a 66-minute walk — but the app was asleep for two thirds of it, so expect the true cost of a *properly recorded* walk to be higher than anything measured so far. |
| 1–2% per day while still | **Yes, but watch the resting state.** Stationary costs almost nothing. Resting at 100 m is cheap, not free, and it runs for the first 30 minutes of every stillness. Many short stops in a day could push past 2%. If it does, shortening `restDuration` is the dial. |
| at least 95% of the route | **This is the one to judge it on.** It is also the one no amount of code review can settle; it needs a walk. |

Keeping heavy work out of the background is unchanged and still holds:
map drawing, snapping and the route guessing of Part B all run on screen,
never from a background wakeup, and fixes are written in batches.

**On the battery numbers: still not measured by me.** No figure in the
first table is from a real phone. What the change does is make the
measurement possible — the trial line reports battery at the start and
now, time spent at each accuracy, fixes received and saved, and the awake
percentage, every five minutes and at the end of every walk.

## What the log now says

The failure was invisible for weeks because the log only recorded
decisions, not what prompted them. It now records:

- **`gap`** — any stretch over 30 s with no fixes while moving. This is
  the symptom; it should be the first thing to look for.
- **`stall`** / **`stalled`** / **`recovered`** — the updates going quiet,
  being asked for again, and coming back.
- **`fixes`** — every five minutes, and at the end of each walk: how many
  arrived, how many were stored, and why the rest were not (too close,
  vague, too soon, teleport). A walk where fixes arrive and are all thrown
  away looks completely different from one where none arrive.
- **`app`** — going to the background and coming back.
- **`start`** — including whether iOS relaunched the app into the
  background rather than the person opening it.
- **`permission`** — and every line above carries the authorisation and
  **whether accuracy is full or reduced**. Reduced accuracy explains a
  ruined walk by itself and was previously nowhere in the log.

And the map says it too. The lamp reads `NO SIGNAL`, in the stopped
colour, when recording is on and nothing is arriving. It used to say
`RECORDING` throughout exactly the failure this document is about.

## What is stored

Unchanged, deliberately. Same `LocationSample`, same `PointBatch`, same
codec, same `ExploredCell`. No migration, nothing rewritten.

The *density* is also meant to be unchanged: `FixThinner` keeps a point
every 5 m on foot and 20 m in a vehicle, which is what the distance filter
used to do, and a test walks 840 m to confirm the spacing comes out the
same. The one addition is that standing still now stores a point a minute
instead of nothing at all, so a stop is recorded as a stop rather than as
an absence — which is the distinction that was missing when the walk was
lost.

## Testing it

**The simulator cannot prove this fix.** It always delivers location to a
foreground process and never suspends an app the way a real phone does, so
a passing test here says nothing about whether a walk survives a locked
phone in a pocket. The tests that exist are honest about which half they
cover:

- `TrackingPolicyTests`, `StallTests`, `FixThinnerTests` run the policy
  and the thinning for real — pure logic, no CoreLocation.
- `BackgroundRecordingTests` reads the source to check the three
  CoreLocation settings are still what they must be. A weak kind of test,
  there to stop them being quietly changed back.

### The locked-phone test

Twenty-five minutes, once. It is the only thing that proves any of this,
and the simulator cannot stand in for it.

**Before you go.** Settings → Reach → Location: **Always**, **Precise
Location on**. Open Reach, confirm the lamp reads `RECORDING`. In test
mode, set **Walking accuracy** to whichever you are testing — start with
**Best**. Note the battery percentage.

**The walk.** Lock the phone and put it in a pocket. Not in your hand, and
do not look at it.

| minutes | what to do | what it tests |
|---|---|---|
| 0–8 | Walk, several turns, around blocks rather than in a line | ordinary recording |
| 8–11 | Go inside — a shop or lobby — and stay there | the stall, and that GPS is *not* switched off |
| 11–19 | Back out, walk a different way, including one street you walked already | recovery, and that it did not lose the thread |
| 19–22 | Sit still outdoors, phone still pocketed | the rest state: ~3 min in, accuracy should drop |
| 22–25 | Get up and walk again | recovery from resting, which should be instant |

**Then open Reach** and read the recorder log in Settings.

What should be there:

- a `trial` line saying **app awake 90%+ of it**. This is the headline. If
  it says 30%, nothing else matters and the app is still being suspended.
- `moving` → `resting` around minute 22, and **no `stationary` line at
  all** — 25 minutes is nowhere near the 30 minutes that switches GPS off.
- `gap` lines while you were indoors, then `stall`, then `recovered`.
- `fixes` lines every five minutes, received far exceeding saved.
- `accuracy` lines where you expect them, and nowhere else.

What means it is still broken:

- **a `stationary` line while you were walking.** That is the original bug.
- the lamp reading `NO SIGNAL` while you are outdoors under open sky.
- awake well under 90%.
- a `start` line saying "Relaunched in the background" mid-walk — survivable,
  but it means iOS killed the app, and that is worth knowing.

**Then do it again at 100 m** and compare the two `trial` lines: battery
used per hour, and how much of the route each one got. That comparison is
the point of the switch, and it is the only way the battery question gets
a real answer.


## Leaving a rest has to be shown, not suggested

While resting, the fixes are only asked to be good to a hundred metres,
and a phone indoors reports positions that wander. The first version
came out of resting on one fix more than the dwell radius from the
anchor, which is the commonest thing a phone on a bedside table does all
night: one stray fix would have switched full GPS on until morning, and
the 1-2% a day target with it.

It now takes either Core Motion saying you are moving, or three fixes in
a row that put you further off than their own stated error can account
for, plus a margin. A fix reporting 100 m of error has to be more than
about 190 m away to count at all, which indoor noise does not reach.

The test is eight hours of one-minute fixes jumping up to 90 m around
the anchor with an honest 100 m error: GPS never comes back on. The
companion test walks away with ordinary 10 m fixes and is noticed inside
a minute.

## Core Motion's availability was a guess

`motionAvailable` decided whether the policy may ask Core Motion whether
silence meant standing still, or must fall back to a timeout. It
defaulted to true and nothing ever set it, so a phone with Motion &
Fitness switched off was treated as one that simply had nothing to
report. It is now set from the hardware and the permission at startup,
and checked again whenever the app comes back to the foreground, since
that is what changing the permission in Settings does.

## The 100 m walking trial measures battery only

`PointFilter` discards any fix worse than 50 m, which is right: a 100 m
fix paints the wrong street. But it means asking iOS for hundred-metre
accuracy and then storing the survivors would record almost nothing and
present that as a comparison between accuracies.

So a walking-accuracy trial coarser than the filter now runs as a
battery trial: the fixes arrive, drive the policy, and are counted in
the log as `in a battery trial, not stored`, but nothing is written to
the map. It answers the question the option was added for — what
hundred-metre accuracy costs per hour — without putting coarse fixes
into a real history. The log line says so when the trial starts, so a
reading can never be mistaken for a route.


## Silence that means nothing, and silence that means something

A stretch of log with nothing in it used to be unreadable: the app might
have been resting quietly, or killed, or never scheduled again. Three
changes make the difference visible.

The log was inserting without saving. SwiftData keeps an insert in memory
until something saves, so the lines describing the app's last moments
were precisely the ones still unwritten when it died. Anything important
is written at once now; ordinary lines within twenty seconds.

Buffered fixes had the same shape of problem, and it was measurable: 120
fixes or 120 seconds meant up to two minutes of walking held in memory,
and lost with the app if it was killed — a couple of blocks missing from
the map with nothing to explain them. Now 60 fixes or 30 seconds, plus a
write when the app goes to the background.

A heartbeat line every five minutes, and a mark outside the database on
every tick saying when the app was last alive and what it was doing. A
launch now opens by saying how long ago that was. Where there is no mark
it says so rather than inventing one.

Why the app ended comes from MetricKit alone — exit counts, crashes,
hangs — and nowhere else. In the simulator it reports that it has nothing
to say.

## Ninety minutes before GPS goes off, not thirty

Thirty minutes is barely longer than a coffee. Any longer stay in one
place switches GPS off well before the next walk, leaving the geofence
and the visit monitor to catch a walk of two or three blocks on their
own, which they do not reliably do. The measured
cost of waiting is small — 1% of battery over two and a half hours in the
background — so ninety minutes is the default, with thirty and a hundred
and eighty available in test mode to compare on real walks.

The geofence is 100 m rather than 150 m, so a two-block walk crosses it.
The tradeoff runs both ways and is worth stating: iOS does not promise
much better than a hundred metres on a region, so a tighter circle is
crossed by GPS wander as well as by walking, and each false crossing
turns full accuracy on for a few minutes. Below about a hundred metres
that noise costs more battery than the rest was saving. A false wake
costs minutes of GPS; a missed one costs the walk.

## Riding does not count

The map is a record of where somebody walked, so a bus down an avenue
must not light the avenue. Core Motion decides first, and is believed: a
bus in traffic looks exactly like walking by speed alone. Sustained speed
— 6 m/s held for a minute — stands in only where Core Motion never
spoke.

Three rules exist because speed alone gets each case wrong. A stop
between two stretches of riding is part of the ride, up to seven minutes,
because traffic and lights are not walks. A spell of "on foot" shorter
than two and a half minutes with riding either side of it is noise, which
is what a minute of reported walking in the middle of a drive turned out
to be. And a single absurd speed is a bad fix, never a reason to erase
the walk around it.

Two things it refuses to do. It never guesses: a stretch nobody can
classify contributes nothing to the fog, the streets, the counts or the
gap filling. And it never throws a fix away — every fix is stored exactly
as recorded, and what counts is decided again from the original record
whenever the rules improve.

The one exception to "unclear shows nothing" is worth naming, because it
decides the fate of every walk recorded so far. "Core Motion said it could
not tell" and "there is no Core Motion for this time" look identical in
the data and are not alike at all: the first is a phone reporting doubt,
and the second is a question nobody asked. Treating the second as doubt
would take a year of walking off the map, so outside the hours Core
Motion covers — which is all of them before this build — sustained speed
takes out the rides and what is left is somebody walking.

Core Motion keeps about a week. The activity history is therefore copied
to the phone's own database as it arrives, and backfilled at every launch
from whatever iOS still remembers, because the map is rebuilt from the
fixes and a rebuild with no activity history cannot tell a drive from a
walk. A failed read is recorded as a failure and tried again, never
written down as an absence of activity.

## Walks in pieces, around a rest

Short walks with shop stops came back as disconnected pieces: a side
street not joined to the avenue, and a stray circle a block past the end
of the line.

One cause is certain, because it is visible in the code and reproducible
without any real data: fixes taken while resting were discarded, so a
stop of three or four minutes left a hole longer than the tracer's
two-minute limit, the walk split in two, and a lone unmatched fix
afterwards was drawn as open ground — the circle.

That it is the *only* cause is not established, and an earlier version of
this document said the matcher was not at fault. It should not have. No
recorded data from the phone has been examined — none ever leaves it —
so what that claim rested on was a generated reproduction, which shows
that discarded resting fixes are *sufficient* to produce the symptom, not
that nothing else contributes. The matcher has since been given rules for
both remaining ways it can produce exactly this picture.

Resting fixes are now held in memory for fifteen minutes. If walking
resumes, the accurate ones are written as a sparse bridge: at most one
every thirty seconds, and nothing worse than 30 m. That is enough to keep
the fixes closer together than the limit that splits a walk, and far too
sparse to draw indoor wander as a route. Every point written is a real
recorded position — nothing invents a connection, it only stops a real
one being thrown away. Where there is nothing good enough to bridge
with, the break stands.

Measured on 16 generated trips of two to four blocks with three and
five-minute stops, in three boroughs: the streets lit are the same either
way, at 100% of the true route, but the walk arrives as 16 pieces with
bridging against 52 without. Fragmentation was the whole of the problem,
and the coverage figure never showed it.


## What the review found, and what it cost

Every item below was a real defect, and most of them removed real walking
from the map. They are recorded with the mechanism rather than the
symptom, because the mechanisms repeat.

### A walk is its stops as well as its steps

The judge trimmed twenty-five seconds from both ends of every stretch of
walking and dropped what was left if under forty-five seconds, while a
stop at a kerb split one walk into two stretches. Stopping for twenty
seconds every ninety is ordinary city walking, and it kept **nothing**:
measured on twenty minutes of it, 0 of 1,200 fixes and 0.0% of the
distance. The same case now keeps 99.9%, in one piece.

Two rules did it. Standing still with walking either side is part of the
walk, up to twenty minutes — which also keeps the fixes a rest holds on
to, since bridging writes them precisely so the halves join and calling
the middle unclear threw them away again. And only a boundary with a ride
is uncertain enough to trim: a rest, or the start and end of the
recording, are moments the fixes describe perfectly well.

### An unfinished activity is the most important one

Core Motion's current activity has no duration until the next one begins,
and anything with no duration was dropped. That is the walk in progress,
and the drive the app was killed in the middle of. An end-to-end test of
a walk still going after a rest recovered 84.6% of it; a ride cut off
mid-journey lit 253 m of road, because the open "automotive" spell
vanished and the fragment left was too short for the sustained-speed rule
to catch. Both are now whole: 100% and nothing, respectively.

An unfinished spell runs as far as the fixes go and not one second
further. In the stored history it runs only as far as the app was alive
to watch it, and the heartbeat extends it as it goes, so a stop mid-walk
leaves a record of how much of that walk was seen.

### Never fill in time nobody watched

Four ways the stored history could claim more than it knew. A record
written live with no duration kept that duration forever, because
backfill skipped any id already stored — iOS's own answer, which is the
better evidence, was thrown away in favour of a live guess. The last
activity of every batch was discarded for having no successor to end it,
and the mark was then moved past it, so its real length was never learned.
Closing an old open record handed it every hour since it was written,
which for an "automotive" left open at bedtime is the whole night and the
next morning's walk. And a window was read by which spells *started*
inside it, so the drive that began before the hour and was still going
was missing from exactly the hour it mattered in.

Durations are now repaired from iOS's history, the last activity is kept
open rather than dropped, the mark advances only to time whose end is
known, an old open record is left open rather than stretched, and reading
a window returns what overlaps it, clipped, with no two spells ever
claiming the same seconds.

### A short walk between two rides is a walk

Dropping every brief on-foot spell inside a ride was wrong in both
directions: it threw away the two minutes between a bus and a train, and
it offered nothing better than a guess about the false minute a phone
reports in slow traffic. Length cannot separate them, because they are
the same length. What separates them is whether anybody moved — a walk
covers ground at a walking pace and takes steps to do it, a car at a
light covers nothing, a car in motion covers it far too fast. Where the
evidence does not say, the answer is unclear, which claims nothing;
previously it was "riding", which quietly asserted the opposite.

### The hexagons were never rebuilt

The streets are rebuilt from the fixes whenever the rules change. The
hexagons are written live and never were, so every ride recorded before
riding was excluded is still in the totals and the percentages on the You
page — and improving the rules changed none of it. They are now
recomputed from the saved fixes under the same walking rules. The fixes
are never touched; everything is worked out in memory first, so a crash
during the long part changes nothing, and the swap is a single save with
the version written last, so an interrupted rebuild is never recorded as
a finished one.

### Evidence arrives after the fact

Matching only moves forwards from the last fix it settled, so a walk
skipped for want of evidence would stay skipped even once the phone's
history answered for it. A backfill that adds or repairs anything now
reports the earliest moment it changed, and where that is earlier than
the matching has already reached, the settled work is thrown away and
done again from the fixes.

### Bridging is for walks, not for sleep

The sparse bridge across a rest was written on every break in the trace —
including going to sleep, starting a drive, and switching recording off,
none of which have a second half of a walk to join to. The trace now says
which of the two it is, and only a rest that ends with somebody walking
bridges.

### Two rules for the matcher

Where a rest leaves two legs, the block between them is street that was
walked and was not drawn. It is drawn now, but only when the streets
answer for it: there is a walkable way, it is short, and nobody had to
move faster than walking to cover it. It is marked as reasoned rather
than walked. Nothing can cross a real journey, because legs are already
cut at every jump too far to have been walked.

And a short run on a street that touches nothing else in the walk, with
nothing else of the walk near it, is the building wandering rather than a
walk down that street. Standing indoors, a phone reports positions that
drift across the road; the matcher explains them the only way it can, by
putting them on the nearest street.

Both rules are tested directly, on input built to contain the situation,
because neither fires in the field-shaped tests: with resting fixes kept
the walk arrives in one piece, so there is nothing to join, and the
generated indoor drift does not happen to land on a neighbouring street.
A rule that only ever runs on real data is a rule nobody has checked.

### Two measurements that were wrong about the code

Worth recording, because both accused the matcher of things it had not
done. One strung every lit stretch into a single polyline in dictionary
order, inventing a segment between each pair of unrelated edges; it
reported 0 m, 308 m and 488 m wrongly lit across three runs of identical
seeded data. The other measured each lit edge whole, so a block walked
for fifty of its three hundred metres reported the other two hundred and
fifty as a street nobody walked — 111 m of "wrong street" that was an
artefact of the ruler.

Positions along an edge are metres in this codebase, as
`closest(on:to:)` returns them, and never fractions. A rule written as
though they were fractions computed metres squared, which is why the
drift rule silently never fired.
