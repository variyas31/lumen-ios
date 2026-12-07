# Roadmap and implementation tracker

See also [SPEC_RECONCILIATION.md](SPEC_RECONCILIATION.md) for status against every section of the iPhone-native master spec, and [RUN_ON_MY_IPHONE.md](RUN_ON_MY_IPHONE.md) for free-Apple-ID setup.

Legend: ✅ done and tested here · 🟡 written, not yet compiled (needs Xcode on a Mac) · ⬜ not started · ⛔ blocked on an external item

**Important:** this sandbox cannot download a Swift toolchain, so no Swift code in this repo has been compiled yet. The 52 `LumenCore` tests were reviewed by hand against the code; the first real run is `swift test` on a Mac or the macOS CI job. Expect a short round of compile fixes, mostly in the app target.

## Phase 1: foundation (this milestone)

| Item | State | Where |
|---|---|---|
| Scope decisions (iPhone-only, SwiftUI, local + Apple services, no ads v1) | ✅ | docs/ARCHITECTURE.md §1 |
| Verified current platform facts (Foundation Models, Core AI, iPhone Duo APIs, PCC pricing) | ✅ | docs/ARCHITECTURE.md §5-6 |
| Design tokens + generator + WCAG AA contrast gate | ✅ ran here | design/tokens.json, scripts/gen_tokens.py |
| Core: feed parsing (RSS/Atom) | 🟡 + tests | LumenCore/FeedParser.swift |
| Core: URL canonicalisation, ingestion with permission enforcement | 🟡 + tests | URLCanonicalizer.swift, Ingestion.swift |
| Core: SimHash dedupe + incremental story clustering | 🟡 + tests | Text.swift, StoryClusterer.swift |
| Core: on-device interest profile, reading-style model, ranking with diversity + public-interest floor + explanations | 🟡 + tests | Personalisation.swift |
| Core: extractive summariser, FactGuard, summary pipeline | 🟡 + tests | Summarization.swift, FactGuard.swift |
| Core: AI router | 🟡 + tests | AIRouting.swift |
| Core: foldable posture classifier + layout plans | 🟡 + tests | Posture.swift |
| Core: Rush planner, event timelines, claim cues, ticker linking | 🟡 + tests | Experiences.swift |
| App: launch (cached-first), refresh pipeline, local store with corrupt-file eviction | 🟡 | App/AppModel.swift, Platform/LocalStore.swift |
| App: Home tabs + vertical pager, story card, detail with modes/coverage/timeline | 🟡 | Features/Home.swift, Features/Story.swift |
| App: Rush swipe deck, onboarding, Discover, Finance, Ask, Saved, Settings | 🟡 | Features/Rush.swift, Features/Screens.swift, Features/Companion.swift |
| App: foldable adaptive container (hinge + crease) | 🟡 | Features/Adaptive.swift |
| App: Foundation Models summariser, NL embeddings/language, capability probe | 🟡 | Platform/OnDeviceIntelligence.swift |
| App: memory-safe image loading (ImageIO downsampling, Low Data Mode) | 🟡 | Platform/DownsampledImage.swift |
| Widgets (Home Screen S/M/L, Lock Screen, StandBy via small) + Siri "Catch me up" | 🟡 | Widgets/, App/LumenApp.swift |
| Background refresh + local notifications for followed stories | 🟡 | App/LumenApp.swift |
| Xcode project spec (XcodeGen) + CI | 🟡 | ios/project.yml, .github/workflows/ci.yml |
| Bundled feed catalogue with licence status | ✅ (URLs unverified) | App/Resources/feed_catalogue.json |
| Optional server schema (parked) | ✅ applied to Postgres 16 | optional-server/ |

## Added 7 Dec (new master spec)
| Item | State | Where |
|---|---|---|
| AI operating modes + AI status page | 🟡 + tests | Intelligence/AIRouting.swift, Features/Screens.swift |
| Evidence Mode engine + panel, evidence gate on AI summaries | 🟡 + tests | Intelligence/EvidenceEngine.swift, Features/Story.swift |
| What Changed? + Catch Me Up | 🟡 + tests | Experiences/CatchUp.swift, Features/Rush.swift |
| Connect the Dots graph | 🟡 + tests | Intelligence/ContextGraph.swift |
| News DNA + profiles, My World planner | 🟡 + tests | Personalisation/NewsDNA.swift |
| Companion action policy (typed tools) | 🟡 + tests | Intelligence/AppTools.swift |
| SwiftData schema (not yet wired) | 🟡 | App/Sources/Core/Persistence |
| Optional ad module (off) | 🟡 | App/Sources/Services/Advertising |
| Free Apple ID build config + self-fetching widget fallback | 🟡 | ios/project.yml, Widgets/ |
| Known issue: adding fields to `LocalStore.Library` makes old library.json undecodable (it is moved aside, not crashed on). Acceptable pre-release; SwiftData migration replaces it. | ⚠️ | |

## Added 7 Dec: fail-safes (see docs/FAIL_SAFES.md)
- [x] Crash-loop guard with safe mode; verified writes + backup + quarantine; tolerant decoding
- [x] Offline/captive-portal aware feed health, Retry-After, pausing dead feeds, background budget
- [x] AI timeouts, one-at-a-time limiter, guardrail/refusal fallback, script-aware context budget, circuit breaker
- [x] Link/feed URL safety, notification cap, memory trim, widget last-good fallback
- [x] Local diagnostics (event log + MetricKit) with user-initiated sharing
- [x] Fixed: offline backoff blocked refresh after reconnect; first launch reported offline; settings not persisted; "delete history" re-saved

## Added 7 Dec: Breef-style flow, gestures, Settings, photos (batch 1)
- [x] Feeds: For You, Top, Local (city), National, World, My World, Outside My Bubble, Latest + chosen topics only
- [x] TikTok x Tinder card feed: swipe up next, double-tap save, swipe right less-like-this (Undo/Why), swipe left original article, pinch length, hold for menu, Up Next peek, end-of-feed
- [x] Full Settings tab (You, Your feed, Reading incl. summary style, Gestures & feel, Smart summaries, Alerts, News sources, Widgets, Privacy & data, Help, Troubleshooting)
- [x] Photos: one-tap add of popular outlets (user-added = photos allowed), add any feed by link, images found in description HTML, widest media size, BBC thumbnails upgraded
- [x] Brand "Last Line" wired (app icon, launch screen, mark, wordmark); display name in one build setting
- [x] Fixed watchdog kill on backgrounding (capability probe loaded language models on the main thread)

## Plan from the build 11 audit (adopted 7 Dec): builds 12-18
Owner decisions: tabs Today / Explore / Ask / Library (Finance inside Explore, Settings behind the profile button);
keep swipe-right "less like this" + Undo and pinch-to-length (a visible length control may be added alongside);
keep the Last Line logo colours. Batches 2-4 below are folded into these builds.

| Build | Theme | Scope | Status |
|---|---|---|---|
| 12 | Adaptive UI foundations | Shared story selection across layouts; landscape/unfolded = headline list + reader, no sheet over the reader; LayoutPlan passed to every pane, reading width enforced; new tabs; rotation tests | Done (first pass), verify on Duo hardware |
| 12 | Ask fixes (from audit) | FactGuard ignores [n] citations; AIRouter + per-outlet AI permission on Ask; conversation memory; hybrid retrieval (BM25 + embeddings + names; "today" narrows time); structured answers with sources, limits, follow-ups, real progress, stop; typed app actions with confirmation | Done |
| 13 | Companion intelligence | Model tool-calling for AppTools (beyond the rule parser); claim-relationship checks (direction, from/to, who did what); answer evaluation suite (AU/IN/UK/US, multilingual, multi-turn, prompt-injection) in CI; persistent conversations in Library | Next |
| 14 | Event intelligence | Persistent events beyond 72 h (7-30 day permitted archive); "What changed", "Why it matters", compare outlets, background, who's who; source independence vs syndication; corrections; summary invalidation when evidence changes | Planned |
| 15 | Visual experience | Today as an edition (briefings, top, for you, developing, caught-up); Immersive / Magazine / Compact modes; Explore visual (trending, country editions, collections, semantic search); Library (collections, history, followed events, saved conversations); searchable Settings; Dynamic Type without clipping; screenshot baselines | Planned |
| 16 | Personal intelligence | Interest vs importance split (adjustable mix); better dwell signals; News DNA control centre; Catch me up 2/5/10/15 min with audio, progress and skip; translation | Planned |
| 17 | Platform | Widgets refresh, App Intents/Siri, Spotlight, Live Activities, Focus filters, Watch, optional iCloud sync | Planned |
| 18 | Commercial readiness | Publisher permissions (Phase 0 emails), StoreKit 2, privacy labels, performance targets (cached launch < 1 s, retrieval < 500 ms), TestFlight | Planned |

## Approved 7 Dec, to build (batches 2-4)
- [ ] Batch 2: swipe-to-teach reasons inline, share cards, coverage-gap label, plain numbers, topic packs, morning paper, weekly recap, then-vs-now timeline slider
- [ ] Batch 3: Live Activities (local updates only, no push), Spotlight + Siri, Focus filters, StandBy, who's who cards, map stories, Finance "why it moved", correction alerts
- [ ] Batch 4: audio commute briefing (AirPods/route trigger; CarPlay needs Apple-granted entitlement), Apple Watch app (separate target)
- [ ] Many more permitted sources (US/UK/IN/AU+), with licence review per outlet
- [ ] Phase 2: accounts + sync across devices. Options to decide then: iCloud (Apple devices only, needs $99 program) vs a sync server (breaks "no servers of ours")

## Phase 2: make it real on device (next)
- ⛔ Compile + fix on Xcode 27.1, run tests (needs your Mac; paste errors into the thread)
- ⬜ Router object for deep links (lumen://story/id, lumen://rush) and two-pane selection
- ⬜ "Add a source" screen: paste URL / OPML import / suggested `userAddOnly` feeds
- ⬜ Topic refinement + claim tagging with Foundation Models `@Generable` during charging
- ⬜ Translation framework integration (app language ≠ news language), RTL pass
- ⬜ Audio briefings (AVSpeechSynthesizer, lock-screen controls, 2/5/10/15 min)
- ⬜ Search (local full-text + embeddings over cached and saved stories)
- ⬜ Real-device performance pass: 60/120 fps pager, memory < 200 MB, refresh energy budget

## Phase 3: intelligence depth
- ⬜ Ask AI tool calling (save, follow, collections, "reduce entertainment") with confirmation for destructive actions
- ⬜ Multi-perspective "what's agreed / what differs" from claims across publishers
- ⬜ Morning/evening briefing precomputed while charging; Live Activity for followed developing story
- ⬜ Core AI embedding model (multilingual) to replace NLEmbedding where it is weak (Indic languages)

## Phase 4: commercial
- ⛔ StoreKit 2 subscriptions (needs App Store Connect products)
- ⬜ iCloud sync of library via CloudKit private DB (opt-in)
- ⬜ Finance: official macro data; bring-your-own-key quotes; ticker list maintenance
- ⛔ Publisher permissions (emails drafted from the planning thread's doc)

## Phase 5-6: excellence and launch
- ⬜ Accessibility audit (VoiceOver rotor, Dynamic Type XXXL layouts, Reduce Motion), localisation
- ⬜ Store assets, privacy labels, age rating, TestFlight, release checklist
- ⛔ Apple Developer account, trademark check, legal review

## Operating cost (fully local)

| Users | Our infrastructure | Notes |
|---|---|---|
| 1k → 10M | **$0** servers | Feeds fetched by each phone directly from publishers; AI on device; PCC (if opted in) free under 2 M first-time downloads |
| Fixed | US$99/yr Apple Developer; CI minutes; domain/website for privacy policy | |
| Variable | Apple commission on subscriptions (15 % small business, 30 % otherwise) | |
| The real cost | Publisher licences | Unknown until negotiated; the largest line by far if you want BBC/Guardian-class sources |

Trade-off to watch: millions of phones polling a publisher's feed is load on *them*. Conditional GET + 10-20 min minimum intervals keep it small, and it is one more reason permission matters.

## Technical decisions log
- 2026-12-07 SwiftUI over Flutter (owner chose). 2026-12-07 local + Apple services only (owner chose). 2026-12-07 no ads in v1; StoreKit 2 without RevenueCat. 2026-12-07 Yahoo Finance rejected (terms). 2026-12-07 JSON snapshot store for Phase 1, SwiftData + CloudKit in Phase 4.
