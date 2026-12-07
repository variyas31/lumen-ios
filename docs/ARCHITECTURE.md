# Lumen architecture

Working codename **Lumen** (trademark not yet checked). iPhone-only, native SwiftUI (Swift 6), fully local.

## 1. Decisions that shape everything (confirmed by the product owner, 7 Dec 2026)

| Decision | Choice | Consequence |
|---|---|---|
| Platform | iPhone only (incl. iPhone Duo foldable) | No Android code. Core logic is in a portable Swift package so an Android port can reuse the algorithms (not the code) later. |
| UI stack | Native SwiftUI, not Flutter | Direct access to Foundation Models, App Intents, WidgetKit, Live Activities, iOS 27.1 hinge APIs. No platform-channel layer. |
| Where it runs | "Local + Apple services only" | No servers of ours. The phone fetches feeds and runs all AI. Optional iCloud (CloudKit private DB) sync, opt-in Apple Private Cloud Compute (PCC), StoreKit 2. |
| Monetisation v1 | Subscriptions via StoreKit 2, no ads | No RevenueCat (StoreKit 2 verifies transactions on-device with signed JWS). AdMob deferred: it is a network SDK with tracking/ATT implications that conflicts with the local-only promise. |

The earlier Supabase/FastAPI design is parked in `optional-server/` (schema applies cleanly to Postgres 16; licence gate trigger tested). It is not part of the build.

## 2. System view

```
 Publisher RSS/Atom feeds (permitted)          Apple services (optional, user-controlled)
            │  HTTPS, conditional GET              iCloud private DB · PCC · StoreKit · WeatherKit-style system APIs
            ▼
┌──────────────────────────── iPhone ─────────────────────────────────────────────┐
│ FeedFetcher (actor)  → FeedParser → ArticleBuilder ─┐                           │
│   ETag/Last-Modified, 3 MB cap,     permissions,    │                           │
│   per-feed backoff                  language, topic,│                           │
│                                     country, simhash▼                           │
│                         StoryClusterer (incremental; SimHash + lexical +        │
│                         NLEmbedding cosine when available)                      │
│                                     │                                           │
│      InterestProfile + ReadingStyle ─┼─► FeedRanker (freshness, importance,     │
│      FeedPreferences (user sliders)  │    affinity, local; MMR diversity;       │
│                                     │    public-interest floor; explanations)   │
│                                     ▼                                           │
│  SummaryPipeline: [Foundation Models | PCC (opt-in)] → FactGuard → Extractive   │
│  AIRouter decides per task from DeviceCapabilities (model, language, thermal,   │
│  battery, network, user consent)                                               │
│                                     ▼                                           │
│  SwiftUI: Home tabs + vertical pager · Rush deck · Story detail + timeline ·    │
│  Discover · Finance · Ask (grounded) · Saved · Settings                         │
│  AdaptiveContainer: LayoutPlan × DevicePosture (slab/flat/tabletop/book)        │
│  LocalStore (atomic JSON, corrupt-file eviction) · Widgets via App Group        │
└─────────────────────────────────────────────────────────────────────────────────┘
```

## 3. Modules

| Module | Location | Builds on | Tested |
|---|---|---|---|
| `LumenCore` | `ios/LumenKit/Sources/LumenCore` | Foundation only (Linux-compatible) | `swift test` (36 cases, run on macOS CI) |
| `LumenDesign` | `ios/LumenKit/Sources/LumenDesign` | Generated from `design/tokens.json` | contrast checked by `scripts/gen_tokens.py` |
| App | `ios/App/Sources` | SwiftUI, FoundationModels, NaturalLanguage, ImageIO, BackgroundTasks, AppIntents | Xcode build (CI job `app`) |
| Widgets | `ios/Widgets/Sources` | WidgetKit | Xcode build |

Rule: anything with a decision in it lives in `LumenCore` and has a unit test. Platform files are thin adapters behind protocols (`LanguageDetecting`, `TextEmbedding`, `Summarizing`, `MarketDataProviding`).

## 4. The on-device pipeline in detail

1. **Fetch** (`FeedFetcher`): only feeds where `FeedSource.isFetchable(releaseBuild:)` is true. `verified` catalogue feeds ship enabled; `needsLegalReview` only in debug builds; `userAddOnly` never, unless the user adds the URL. Conditional GET keeps an unchanged feed to ~300 bytes. Failures back off 5 min → 6 h.
2. **Parse** (`FeedParser`): RSS 2.0 + Atom, XXE disabled, entries without a title or web link are dropped (tolerant parsing, Breef lesson #4).
3. **Build** (`ArticleBuilder`): canonical URL + stable id (idempotent re-fetches), excerpt/images kept only if permitted, 72 h max age, ±15 min clock-skew guard, language (feed-declared unless NLLanguageRecognizer ≥ 0.8), keyword topics, gazetteer countries, 64-bit SimHash.
4. **Cluster** (`StoryClusterer`): article joins the best story active in the last 36 h above 0.42. Score = near-duplicate SimHash (≥ 0.90 → 1.0) else overlap coefficient against the story's keyword bag, blended 50/50 with embedding cosine where `NLEmbedding.sentenceEmbedding` supports the language; ±country adjustment. Deterministic, so tests pin behaviour.
5. **Rank** (`FeedRanker`): `0.30·freshness(8 h half-life) + 0.35·importance(publisher breadth) + 0.25·affinity + 0.10·local`, seen ×0.35, then greedy diversity (topic/publisher repeat penalty), discovery slots, and a **public-interest floor**: the 3 most widely covered stories (≥ 4 publishers) always appear in the first 10. Every item carries a `RankingExplanation` shown on the card.
6. **Summarise** (`SummaryPipeline`): lazily, when a card is about to show. Chain = on-device model (if `AIRouter` says so) → extractive. Each draft must pass **FactGuard** (no numbers, proper names or quotes absent from the sources; length within 125 % of target). Failing drafts are discarded, never shown. Only articles whose source permits AI processing are used; otherwise the publisher's own headline is shown with no generated text.
7. **Learn** (`InterestProfile`, `ReadingStyleModel`): dwell, skip (< 1.5 s), like (double tap), dislike, bookmark, share, hide topic. 21-day half-life. Reading style per daypart picks the default summary length (~20/60/140 words) after 20 cards. Pause, reset and delete are in Settings.

## 5. AI routing (what runs where)

| Task | 1st choice | Fallback | Never |
|---|---|---|---|
| Card summary | Cached | Foundation Models on-device (if language supported, context fits, not thermally constrained) → extractive | Unchecked model text |
| Story detail modes (brief/standard/detailed/bullets/simple) | Same as above | Extractive | Changing names, numbers, quotes |
| Ask AI | On-device model with numbered sources, FactGuard on answer | PCC if the user opted in → list of matching stories, labelled | A generic chatbot answer without sources |
| Translation | Apple Translation framework (on-device language packs) | Prompt to download pack | Cloud translation API |
| Embeddings | NLEmbedding / Core AI model | Lexical similarity | |
| Background enrichment | On-device model only when cool and charging | Deferred | Running a model continuously in background |

Device reality: Foundation Models needs Apple Intelligence hardware (iPhone 15 Pro and later); the on-device context is 8,192 tokens. Older iPhones get the full app with extractive summaries and a plain-language explanation on Ask AI. PCC is free for developers under 2 M first-time downloads (Apple, WWDC26) but stays **off by default**.

## 6. iPhone Duo (foldable) and every other iPhone

Verified (Apple newsroom, Sept 2026; iOS 27.1 developer material): outer display 5.4" (≈466×678 pt @3x), inner 7.6" (≈951×669 pt landscape, its natural open pose), Touch ID instead of Face ID, Split View for two apps.

APIs used, all isolated in `Features/Adaptive.swift`:
- `onHingeChange` → `hinge.status` (`closed / partiallyOpen / fullyOpen`) and `hinge.angle`.
- `GeometryProxy.reservedRegions(kind: .division)` → crease frame, active only when partly folded.
- Vertical toolbars (system-managed on the outer display and inner landscape).

iOS has **no posture API**. `PostureClassifier` (core, tested) derives it: `partiallyOpen` + horizontal crease = **tabletop**, vertical crease = **book**, with hysteresis (enter < 150°, exit > 162°) so a resting phone doesn't flicker. `LayoutPlan` then picks:

| Situation | Layout |
|---|---|
| Any iPhone portrait / Duo outer | Full-screen story pager |
| Duo inner flat (landscape) | Two panes: feed 42 % · story detail |
| Duo inner portrait (669 pt wide) | One generous reading column, 600 pt measure |
| Book (half-open, vertical crease) | Feed on left page, detail on right, gutter = crease + 12 pt |
| Tabletop (half-open, horizontal crease) | Story above the crease, large Save / Later / Less controls on the flat half |

Text and tap targets never sit inside the division region. Window sizes come from the scene, never `UIScreen`, so Split View works. Biometric copy must say "Touch ID" on Duo (use `LABiometryType`).

## 7. Data and privacy

Everything is in the app sandbox (`Application Support/Lumen`, file protection until first unlock). Nothing about reading behaviour leaves the device. iCloud sync (Phase 4) uses the user's private CloudKit database, which we cannot read. No analytics SDK in v1; MetricKit for crash/performance diagnostics (on-device, user-shared via Apple).

## 8. Honest limits of a fully local design

| Limit | Impact | Mitigation |
|---|---|---|
| No push server | No instant breaking-news alerts | BGAppRefresh (iOS schedules it, typically 15-60+ min) + local notifications for followed stories |
| No shared summaries | Each phone summarises the same story | Lazy per-card summarisation, cache, cheap extractive default |
| No human editorial queue | No newsroom review before display | FactGuard, claim-cue labelling, only permitted sources, prominent source link, in-app "report a problem" (mailto) |
| Feed catalogue ships in the binary | A broken or withdrawn feed needs an app update | Per-feed backoff hides broken feeds; consider the optional static file later |
| Licensed market data | Vendor keys can't be hidden in an app | User-supplied key or no quotes in v1 (see EXTERNAL_DEPENDENCIES.md) |
