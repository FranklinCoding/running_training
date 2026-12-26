# Reach

An iOS app that records where you go in New York and paints it onto an
"explored" map, plus (later) a walk-and-transit range map ported from
`reference/reach.html`. Everything stays on the device: no accounts, servers
or analytics.

**Status: Phase 1:** background recording and a plain explored map.

## Getting it running

You need a Mac with Xcode 15.3 or later (iOS 17 SDK) and
[XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
```

```bash
xcodegen generate
```

```bash
open Reach.xcodeproj
```

### Signing, and why it survives `xcodegen generate`

`Reach.xcodeproj` is generated and git-ignored, so anything set in Xcode's
Signing & Capabilities tab is thrown away the next time the project is
regenerated. Signing therefore lives in a git-ignored `Local.xcconfig` instead:

```bash
cp Local.xcconfig.example Local.xcconfig
```

Then put your own values in it:

```
REACH_DEVELOPMENT_TEAM = ABCDE12345
REACH_BUNDLE_ID = com.yourname.reach
```

`Config/Reach.xcconfig` is committed, pulls that file in with an optional
`#include?`, and feeds `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER` to the
target. Without a `Local.xcconfig` the project still generates and builds for
the simulator, using `com.example.reach.app` and no team.

A free Apple ID works for running on your own iPhone (see below).

> **Keep `REACH_BUNDLE_ID` the same once the app is on a phone.** iOS keys an
> app's container to its bundle identifier, so changing it installs a second,
> empty copy of Reach rather than updating the one you have, and your recorded
> history stays behind in the old container.

Edit `project.yml` and re-run `xcodegen generate` after adding or removing files.

## Tests

The logic lives in `ReachCore`, a Swift package with no Apple-only imports, so
its tests run anywhere Swift does:

```bash
cd ReachCore && swift test
```

Or open `ReachCore/Package.swift` in Xcode and press ⌘U.

Covered so far: H3 cell maths, the fix filter, coverage tracing (including not
drawing across subway GPS gaps), the packed point format, GPX parsing, the
tracking state machine, including a replay of a walk–stop–walk GPX file, and
test mode's path geometry and preset generation.

## Test mode ("god mode")

Debug builds only. Fake histories to design and test screens against, so later
work has realistic data to look at.

**To unlock:** Settings > tap the **Version** row seven times > type `BODEGA`.

Once unlocked, Settings gains a **Test mode** row with:

- **Show test data** — swaps what the map draws. A red border and a `TEST` tab
  stay on screen the whole time it is on.
- **Draw a path** — drag a route on the map, pick walk/bike/drive, a start date
  and time, and play it back at 1x, 20x or instantly.
- **Presets** — new user, one month, one year, one-borough loyalist, off the
  beaten path, and unlock every title.
- **Clear test data** — one tap.

Two things to know:

- **Test data lives in its own database** (`TestMode.store`, beside the real
  `default.store`). Generated walks can never reach your real map, and real
  background recording carries on writing to the real store while test mode is
  on. Clearing test data does not touch it.
- **Generated fixes go through the real code.** `SyntheticWalk` produces
  timestamped `LocationSample`s which are fed through the same `PointFilter`,
  `CoverageTracer` and `RecordingStore` as a real walk, so test mode exercises
  the recording path rather than a copy of it.

Everything above, including the unlock, is inside `#if DEBUG` — in the app and
in `ReachCore` — because App Review guideline 2.3.1 forbids hidden features.
There are no test-mode symbols or strings in a Release build.

The preset routes are generated on a rotated street grid around a handful of
hand-picked NYC landmarks (`TestCity`); they are not a geographic dataset, and
real borough and neighborhood boundaries arrive in a later stage.

## Design directions (Stage 2)

Three ways the app could look, each rendered in the app against the test
database rather than drawn in a mockup tool. Settings > Test mode > **Design
directions**, then Map or Borough page for each of **Enamel**, **Countdown**
and **Atlas**. Build the one-year preset first; that is what they were
designed against.

`docs/design-directions.md` has the research notes, the palettes and type for
each, and which one is recommended and why. Once one is picked the other two
are deleted, along with the gallery.

The display faces are under the SIL Open Font License, which allows embedding
in an app; the licences are in `docs/licenses/` and the font files in
`Reach/Resources/Fonts/`.

Two things worth knowing:

- All of `Reach/Design/` is inside `#if DEBUG`, like test mode, so a Release
  build is unchanged by any of it.
- The borough numbers are provisional. `PreviewGeography` (also debug-only)
  divides a borough's published land area by one hexagon's area, and treats a
  neighborhood as a circle around a hand-picked point. Stage 3 replaces it
  with NYC Open Data's 2020 Neighborhood Tabulation Areas.

For screenshots on a machine with no Simulator.app, launching with
`-designPreview enamel-map` (or `countdown-borough`, and so on) opens the app
straight into that one screen, with no tab bar and no harness chrome. Add
`-replay`, as in `enamel-map-replay`, to hold the last stretch of walking back
and paint it in on a loop, which is the only way to watch the animation
without going outside.

Enamel is the chosen direction. What changed when it was picked — the paint
that lets the city through, what yellow is allowed to mean, the borough page
built around one drawing, and the two bits of motion — is written up in
`docs/design-directions.md`.

## Simulating walks

GPX files live in `Reach/Simulation` (copies used by the tests are in
`ReachCore/Tests/ReachCoreTests/Fixtures`). Regenerate both with:

```bash
python3 tools/gpx/make_gpx.py
```

To play one, open **Debug › Simulate Location** while the app is running in the
simulator. Don't do this on a real iPhone: the fake walk would be saved to your map.

The simulator plays back locations only. It has no Core Motion, no geofence
or visit wakeups, no real GPS dropouts and no battery, so it shows the map and
screens working, not the battery-saving logic. The unit tests cover that logic.

## What needs a real iPhone or a paid developer account

| Needs | Why |
| --- | --- |
| Real iPhone | Background recording, wakeups after iOS suspends or kills the app (geofence exit, visits, significant changes), Core Motion, GPS loss underground, battery measurement, and how the Always permission prompts actually behave. |
| Paid account ($99/yr) | TestFlight and the App Store. With a free Apple ID the app runs on your phone but stops launching after 7 days until you run it from Xcode again (your data survives reinstalling over the top). |
| Neither | Everything in `ReachCore` and its tests; the UI in the simulator. |

To test recording on a phone: install, finish onboarding with Always + Motion,
then carry it for a day. The **Recording** tab shows the state changes
(GPS on/off), with battery level at each one, and today's raw track.

## How recording works

`ReachCore/Sources/ReachCore/Recording/TrackingPolicy.swift` is the state machine:

- **Moving**: continuous GPS (best accuracy and a 5 m filter on foot; 10 m accuracy and a 20 m filter in a vehicle, per Core Motion).
- **Stationary**: after 3 minutes within ~40 m of one spot (and no movement from
  Core Motion in the last minute), GPS turns off and a 150 m geofence (CLMonitor)
  goes around the spot. Leaving it, a visit ending, a significant location
  change, or Core Motion seeing movement turns GPS back on. Those same events
  relaunch the app if iOS has terminated it.

Fixes pass through `PointFilter`, are stored in packed batches (`PointBatch`),
and are traced into H3 resolution-11 hexagons (~43 m across) by
`CoverageTracer`, which never bridges a gap of over 2 minutes or 500 m.

## Privacy

- Location history is stored in the app's SwiftData store, protected by iOS until
  first unlock after a restart (so background recording can write to it).
- It's included in the iPhone's iCloud or Finder backups like other app data.
  Standard iCloud Backup is encrypted, but Apple holds the keys unless the user
  turns on Advanced Data Protection.
- No network code exists in the app. Apple Maps tiles are fetched by MapKit
  as you pan the map, which tells Apple roughly which area you're viewing,
  but not your history.
- `Reach/Resources/PrivacyInfo.xcprivacy` declares no collected data and no tracking.

## Layout

```
project.yml              XcodeGen spec for the app
Config/Reach.xcconfig    build settings; includes git-ignored Local.xcconfig
Local.xcconfig.example   template for your team ID and bundle ID
Reach/                   iOS app (SwiftUI, MapKit, Core Location, Core Motion, SwiftData)
  App/  Recording/  Map/  Onboarding/  Settings/  Storage/  Resources/
  Simulation/  TestMode/  Design/   (TestMode and Design are #if DEBUG only)
  Resources/Fonts/       display faces, SIL Open Font License
ReachCore/               Swift package: platform-independent logic + tests
  Sources/CH3/           Uber H3 v4.1.0 C library (Apache-2.0), vendored
docs/design-brief.md     the brief this work follows
docs/design-directions.md  Stage 2: the three directions and the recommendation
docs/licenses/           font licences
reference/reach.html     the Range web prototype (ported in Phase 4)
tools/gpx/               GPX fixture generator
```
