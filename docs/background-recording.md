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

## Should it stop at all?

Waking from stationary means starting GPS from the background, which is
the unreliable case. So it is worth asking whether to stop at all.

| | GPS running | Battery | The risky moment |
|---|---|---|---|
| **A. Stop when still** (now) | only while moving | lowest | starting updates from a background wakeup |
| **B. Never stop** | all day | highest | none — never suspended, never restarted |
| **C. Drop to coarse** | all day, cheaply | between | none |

**A is kept, for now.** Not because the risky moment went away, but
because it is now defended: three independent wakeups (geofence, visit,
significant change), a `CLBackgroundActivitySession` created at the
instant of waking, and — new — a stall detector that notices when a wake
produced no fixes and asks again, instead of going quietly back to sleep.
The old code could not tell a failed wake from a quiet afternoon.

**B is a real option and the only one that removes the risky moment
entirely**, which is why always-on trackers use it. It costs GPS all day
and a permanent indicator in the status bar. For an app whose whole
premise is that it is unobtrusive, that is a high price.

**C is the one to reach for if A keeps failing.** Instead of
`stopUpdatingLocation` when stationary, set
`desiredAccuracy = kCLLocationAccuracyThreeKilometers` and leave updates
running. At three kilometres iOS does not power the GPS chip at all — it
answers from cell towers and Wi-Fi — so the cost is much nearer A than B,
while the app is never suspended and the return to full accuracy is a
property change rather than a background start. It is about fifteen lines
in `perform(_:)`.

**On the battery numbers: I have not measured them.** No figure in that
table is from a real phone, and I am not going to invent one. What the
change does is make the measurement possible: the recorder logs the
battery level with every entry, and the stall and tally lines now say what
recording was actually doing between two readings. One ordinary day on A
and one on C, read off the battery log in Settings, will answer it
properly. Until then the table is structure, not evidence.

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

Twenty-five minutes, and it is the only thing that proves any of this.

1. Settings → Reach → Location: **Always**, and **Precise Location on**.
2. Open Reach, check the lamp says `RECORDING`, then **lock the phone and
   put it in a pocket.** Not in your hand, and do not look at it.
3. **Walk for twenty minutes**, somewhere with at least four or five turns
   — around several blocks beats a straight line. The blue background
   location indicator should be visible when you glance at the lock
   screen; that is the indicator this change turned on.
4. Somewhere in the middle, **go inside for two or three minutes** — a
   shop or a lobby — then come back out. This is the stall case.
5. Open Reach. The map should show the whole walk, including the part
   indoors or a short break across it, with no missing blocks.
6. Settings → the recorder log. What to look for:
   - **No `stationary` line while you were walking.** That is the bug.
   - `gap` lines are expected indoors. `stall` after them is the recovery
     working; `recovered` is it working.
   - `fixes` lines roughly every five minutes, with the count arriving far
     larger than the count stored — that is the thinning, and it means
     fixes were flowing.
   - `app` saying it went to the background near the start, and **no
     further `start` line** until you reopened it. A `start` saying
     "Relaunched in the background" means iOS killed and relaunched the
     app mid-walk; it should still have recorded, and that is worth
     knowing.
7. If the lamp ever says `NO SIGNAL` while you are plainly walking
   outdoors with a clear sky, the restart is not working and the answer is
   option C above.
