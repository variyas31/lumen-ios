# Design system ("the Apple feeling")

Source of truth: `design/tokens.json` → `scripts/gen_tokens.py` → `LumenDesign/Tokens.swift` → `App/Sources/Design/Theme.swift`. CI fails if the generated file is stale or any text colour pair drops below WCAG AA 4.5:1.

**Principles.** Native first: system materials (Liquid Glass buttons `.glass` / `.glassProminent`), SF Symbols, system haptics (`sensoryFeedback`), system sheets and tab bar. One idea per screen. Photography leads when licensed; typography leads when it isn't.

**Type.** Headlines in New York (Apple's system serif) for an editorial voice; summaries and UI in SF Pro; timestamps in SF Mono. All sizes scale with Dynamic Type (`ScaledMetric` relative to each style's text style).

**Colour.** Warm paper canvas (#F6F4EF) in light; true black (#000) canvas in dark for OLED. One accent (#1F4FD8 / #7EA2FF). Topic accents are context-sensitive; politics is a neutral slate on purpose (no party colours). Claim labels (confirmed, developing, allegation, opinion, prediction, analysis, unverified) always pair colour with an SF Symbol and a word.

**Space and shape.** 4-pt scale (2…64), radii 6/10/16/24/32, 44-pt minimum tap targets, 680-pt maximum reading measure.

**Motion.** Interruptible springs (snappy 0.30/0.86, smooth 0.45/0.90, page 0.38/0.88). With Reduce Motion every transition becomes a 0.2 s cross-fade and the card tilt in Rush is removed.

**States.** Skeleton lines while summarising; designed empty states with SF Symbol; offline banner keeps cached stories readable; failures never show raw errors.

**Foldable.** See ARCHITECTURE.md §6. 12-pt clearance either side of the crease.
