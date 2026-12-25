# Reach: design and progression brief

You are the lead iOS designer and engineer on Reach, with a decade of shipped
consumer apps behind you. Take a working prototype and make it an app people
open every day because it looks great, feels great to touch, and makes them
curious about their own city.

Read `README.md` and the existing code first. Work in the stages below, in
order. **Stop and wait for my reply wherever it says STOP.**

## Ground rules

- Work on a new branch, `design-refresh`, made from `claude/funny-planck-bmwu5v`.
- Recording must keep working exactly as it does now. Don't change
  `TrackingPolicy`, `PointFilter`, `CoverageTracer` or the H3 resolution.
- Never lose recorded data. Any SwiftData change must migrate an existing install.
- Location history never leaves the phone. No accounts, analytics or network calls.
- iOS 17 is the minimum. Newer system effects go behind `if #available`.
- Nothing that needs a paid Apple Developer account.
- This repo is public. Never commit my team ID, Apple ID, or real location data
  (including screenshots of my real map).
- `xcodegen generate` wipes the signing team and bundle ID I set in Xcode. Fix that
  first with a git-ignored `Local.xcconfig` plus a committed example file. Reuse the
  bundle ID already on my phone, or my data won't carry over.
- New logic (borough stats, titles, drawn paths) goes in `ReachCore` with unit tests.

## Stage 1: Test mode ("god mode")

Built first, because every later screen needs realistic data to design against.

- **Unlock:** Settings > tap the version number 7 times > enter the code `BODEGA`.
- **Debug builds only.** Wrap all of it, including the unlock, in `#if DEBUG`. App
  Review guideline 2.3.1 forbids hidden features, so it must not exist in Release.
- **Separate data.** Test mode uses its own database. Fake walks must never touch my
  real map, and real recording carries on into the real database meanwhile. Show a
  small persistent "TEST" marker while it's on.
- **Draw a path:** draw on the map with a finger, choose walk, bike or drive speed and
  a start date and time, then play it back at 1x, 20x or instantly. Turn it into
  timestamped fixes and send them through the real filter, tracer and store, so it
  tests the real code.
- **Presets:** new user, 1 month, 1 year, one-borough loyalist, off-the-beaten-path
  explorer, and "unlock every title".
- **Clear test data** in one tap.

## Stage 2: Look and feel

### Research, then choose

Look at real, current screenshots before designing. Start with these, then add your own:

- **Flighty:** borrows from airport departure boards, one line per flight. Its Passport
  screen turns personal stats into artwork people share. Its founder wants it to feel
  "almost boringly obvious", and the team sketches about 20 ideas before picking one.
- **Tide Guide** and **Moonlitt:** 2026 Apple Design Award winners. Study how each
  builds a whole look from its subject.
- **Fog of World, CityStrides, Wandrer:** the closest products. Learn what keeps people
  exploring, and where the design feels dated.

The lesson: each borrows from something real in its own world. Reach's world is New
York: enamel street signs, subway tile mosaics, hand-painted shop lettering, sidewalk
stamps, folded paper maps, ferry timetables. Take inspiration, but don't copy MTA logos,
route bullets or other trademarks into the branding.

Create **three clearly different directions**. For each, give me a name, a one-line
idea, colours, type, and rendered images of the Map and a borough page using test data.
Recommend one. **STOP** so I can pick.

### Rules for whichever direction wins

1. **The map is the hero.** Full screen, with a custom look for explored areas that is
   recognisable in a screenshot with no logo. Controls stay out of its way.
2. **One idea per screen.** One number or picture dominates. Everything else is quiet.
3. **Real typography.** A display face with character for big numbers and titles
   (licensed for app use, with its licence in the repo), and the system font for
   reading. Digits that change must not jump around.
4. **A small palette with jobs.** One signature colour, one supporting colour, neutrals
   tinted to match, and one colour per borough used the same way everywhere. Design
   light and dark separately.
5. **Buttons people want to press.** They visibly respond on touch-down, not on release,
   with a spring and a matching haptic. Define a few haptics (tap, new hexagon, new
   title) and use them consistently.
6. **Motion explains something.** New hexagons fill in along the path you walked. A
   borough lifts out of the city when tapped. Nothing loops for decoration.
7. **Copy sounds like a New Yorker,** short and dry. No exclamation marks on
   ordinary events.
8. **Empty states are designed.** A brand-new user sees an invitation, not zeros.
9. **Accessible:** Dynamic Type, VoiceOver, Reduce Motion, 44 pt targets, readable
   contrast in sunlight, and never colour alone.
10. **Fast.** Smooth scrolling and map panning with one year of test data.

### Never do these

They are what makes an app look auto-generated:

- Purple or blue gradients, glowing blobs, or frosted cards everywhere
- A stack of identical rounded cards, or cards inside cards
- Grids of three equal stat tiles, each with a small icon in a tinted circle
- Emoji as icons, or a stock SF Symbol as the main artwork
- Default `List` and `Form` screens outside Settings
- Everything centred, with the same spacing and corner radius
- Capsule badges on everything, or tiny grey captions under every label
- Made-up numbers, filler text, or marketing phrases such as "Unlock your potential"

Before showing me a screen, ask: "Could this be any other app with the words changed?"
If yes, redo it.

### Screens

- **Map:** explored areas, recording status at a glance, and the latest discovery.
- **Boroughs:** see Stage 3.
- **You:** current title, collection, all-time stats, and a shareable image. The image
  shows city or borough shapes and totals, never streets, home, or a recent route.
- **Settings:** recording switch, permissions, privacy, and Diagnostics. Keep everything
  on today's Recording tab, including the battery log. I need it for testing.
- **Onboarding and app icon** restyled to match. Keep onboarding's explanation of
  Always location and Motion.

## Stage 3: Boroughs

- Use NYC Open Data's 2020 Neighborhood Tabulation Areas. They include the borough and
  mark parks, cemeteries and airports, so one dataset covers boroughs and neighborhoods.
- A script in `tools/` turns them into a compact bundled file listing the hexagons in
  each area. Exclude water, airports and cemeteries from the totals. Document the rules.
- **Overview:** all five boroughs as their real shapes, filled by how much I've explored.
- **Borough page:** a big %, hexagons explored out of the total, its neighborhoods
  ranked, the nearest one I've never visited, and its title progress.
- **Make small numbers feel good.** A 1 km walk is about 28 hexagons, a few hundredths of
  a percent of Brooklyn. Show two decimals below 10%, always show what the last walk
  added, and lead with neighborhoods, where progress is visible.
- Verify with tests: every counted hexagon belongs to one borough, and the areas are
  close to the published land areas once exclusions are allowed for.

## Stage 4: Titles ("Street Names")

The collection is called **Street Names**. You earn them, keep them forever, and choose
one to wear. All are worked out on the phone from recorded data. Put the thresholds in one
file so they're easy to tune. Locked ones show a hint, not the exact rule.

**City rank (one at a time, by hexagons explored)**

| Name | Rule |
| --- | --- |
| Fresh Off the Train | under 100 |
| Learning the Grid | 100 |
| Has a Usual | 500 |
| Gives Directions | 1,500 |
| Unofficial Mayor | 4,000 |
| Walking Atlas | 10,000 |

**Borough loyalty (500+ hexagons there, and at least 60% of all yours)**

| Borough | Name |
| --- | --- |
| Manhattan | Grid Royalty |
| Brooklyn | Stoop Scholar |
| Queens | Queen of Every Avenue / King of Every Avenue / Ruler of Every Avenue (user chooses) |
| The Bronx | Boogie Down Loyal |
| Staten Island | Ferry Faithful |

**How you explore**

| Name | Rule |
| --- | --- |
| Off the Postcard | 300+ hexagons, at least half on the city's quietest streets |
| Main Character | 300+ hexagons, at least half on the busiest streets |
| All Five | 50+ hexagons in every borough |
| Never the Same Way Twice | 500+ hexagons, 80% passed only once |
| Creature of Habit | one hexagon passed on 100 separate occasions |
| Block Captain | 90% of a neighborhood explored |
| Night Shift | 200 new hexagons between 11 pm and 5 am |
| Beat the Bakery | 200 new hexagons between 5 and 7 am |
| Long Lunch | 100 new hexagons on weekdays between 11 am and 2 pm |
| Sunday Drifter | 300 new hexagons on Sundays |
| Took the Long Way | 150 new hexagons in one day |
| End of the Line | visited the area around 5 subway terminals |
| Salt Air | 150 hexagons along the waterfront |
| Park Regular | hexagons in 25 different parks |
| Bridge Person | crossed 3 East River bridges above ground |
| Small Island Energy | visited Roosevelt, Governors and City Islands |
| City Limits | reached the city's edge in 3 boroughs |
| Back in Town | new hexagons after 30 days with none |
| Leap Day Local | explored on 29 February |

- "Quiet" and "busy" come from NYC DOT's public pedestrian demand data, bundled with the
  app. Call it street busyness. Never present it as other Reach users.
- Travel modes aren't detected yet, so rules can't depend on walking versus driving. Say
  so in the code where it matters.
- Suggest 10 more in the same voice, tied to real New York habits. Skip anything that
  rewards unsafe behaviour or trespassing, or stereotypes a neighborhood.
- Each title gets its own small piece of artwork in the chosen style, and one memorable
  unlock moment. Unlocks never interrupt someone who is walking.
- Test every rule, including just below and exactly at its threshold.

## Stage 5: "Everyone's map" (plan only, don't build)

I like the idea of a heatmap of what everyone has explored. It needs a server and it
breaks the promise that data never leaves the phone, so it needs its own decision. Write
one page in `docs/community-heatmap.md` covering: opt-in sharing, a minimum number of
people per hexagon before it shows, hiding home and work areas, delays, cost, and what it
changes in the privacy label. Don't add a button or a fake version to the app.

## Finishing each stage

- Build for a real iPhone and run all tests.
- Look at your own screenshots in light and dark, at small and large text sizes, and fix
  what looks off before showing me.
- Commit and push to `design-refresh`, tell me what to try on my phone in plain words,
  and list anything unfinished. **STOP** for my feedback before the next stage.
