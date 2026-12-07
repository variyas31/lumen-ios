# Design system: "every story, split into its sources"

Source of truth: `design/tokens.json` → `scripts/gen_tokens.py` → `LumenDesign/Tokens.swift` → `App/Sources/Design/Theme.swift` (+ `Components.swift`). CI fails if the generated file is stale or any text colour pair drops below WCAG AA 4.5:1.

Clickable preview of this direction (an early draft: it shows amber where the app now uses the brand's blue and dawn): https://claude.ai/artifact/F2GV4Dw5VESN6VUKfLdLG1

## The idea
Lumen means light. Its point of difference is that it reads many outlets and groups their reports of one event. The design makes that visible: the **Coverage Spectrum**, one coloured band per outlet that covered a story, earliest first. Wire copies are drawn at 35% so independent reporting reads at a glance. It appears on every card, in the detail view (with a matching band beside each outlet), in the Catch me up deck, in lists, as the loading indicator, and on the welcome screen. It is the only decorative element; everything around it stays quiet.

## Colour
| Token | Light | Dark | Use |
|---|---|---|---|
| canvas (Fog / Night desk) | #ECEFF3 | #0B1020 | App background |
| surface | #FFFFFF | #141A2C | Cards |
| ink | #161B2E | #EEF1F7 | Text, primary buttons (inverted capsule) |
| accent (brand blue) | #1F4FD8 | #7EA2FF | System tint, links, selection, AI marks, Ask |
| lamp (brand dawn) | #FF8A3D | #FFA24A | The brand's sunrise. At most once per screen, never text: Catch me up, Get started, the deck's "Read later" stamp, the finish ring |
| spectrum ×8 | red → violet | brighter set | Coverage bands only, never text |

The launch background matches the canvas so there's no flash between launch screen and app. The spectrum's warm bands are data (one band per outlet), not brand colour.

Topic and claim colours are unchanged in meaning. Politics stays neutral slate. Claim labels always pair colour with an SF Symbol and a word.

## Type
- **Headlines:** SF Pro Condensed bold (`Font.width(.condensed)`), tight tracking. A wire-desk voice, native, full Dynamic Type, no font files.
- **Reading text (summaries, evidence, answers):** New York (Apple's serif) at 18 pt with 1.5 leading.
- **UI:** SF Pro. Numbers use monospaced digits in SF Pro, not a mono face.
- No all-caps labels anywhere. Topic tags are sentence case, in the topic colour, with a dot.

## Shape and space
4-pt scale. Radii 6/12/18/28/36. One card shape (28-pt continuous corners). Shadows tinted with ink, light mode only. 44-pt minimum targets. 680-pt reading measure.

## Motion (user-triggered first)
- **Spectrum sweep:** bands grow in from the left, 45 ms apart, when a card becomes current. The single orchestrated moment.
- Pager: the outgoing card shrinks to 92%, dims and blurs slightly (`scrollTransition`).
- Read more: the detail zooms out of the card (`navigationTransition(.zoom)`); photo stretches on pull.
- Double-tap (save): a bookmark burst in the accent + haptic + VoiceOver announcement. Sideways swipes on a card (right = show less, left = original) tilt it with an ink stamp.
- Catch me up deck: card tilts with the drag in four directions, a stamp (Read later / Skip / More / Less) and edge glow fade in with distance, haptic when the swipe crosses the commit point, flick velocity counts, Undo. Done screen draws a dawn ring then pops a check.
- Tabs and reading modes: a pill slides between options (matched geometry).
- Loading: shimmer on skeleton lines, a pulsing spectrum while news is gathered, bouncing amber dots while Ask answers.
- Reduce Motion: springs become 0.2 s cross-fades; tilt, blur, sweep, shimmer and bursts are off.

## Friendliness
- First launch: 3 short steps (promise + name, topics, place + city), with a step indicator and Back. Gesture tips follow on the feed.
- Catch me up tiles show how many stories each time budget holds before you commit; a live countdown during the deck; an end summary.
- Every gesture has a visible button and a VoiceOver action. Errors and empty states say what to do next.

## Foldable
See ARCHITECTURE.md §6. 12-pt clearance either side of the crease. AdaptiveContainer is unchanged.
