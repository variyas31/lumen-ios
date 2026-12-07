# Reconciliation with the iPhone-native master spec (received 7 Dec 2026)

The new spec governs. It matches the decisions already made (native Swift/SwiftUI, Foundation Models as the primary engine, no proprietary backend, core experience works without Apple Intelligence). Conflicts and how they were resolved:

| Spec says | Earlier decision | Resolution |
|---|---|---|
| Free tier includes "contextual advertisements where enabled" (§35-36) | No ads in v1 | **Compatible.** Ads are an optional module (`Services/Advertising/AdSlots.swift`) with `NoAds` as the only provider. Placement policy is already coded (labelled, 1 per 8, never in AI answers/timelines/evidence, none for Premium, no sensitive-topic targeting). |
| SwiftData for persistence (§3, Phase 1) | Atomic JSON snapshot store | SwiftData schema added and versioned (`Core/Persistence/SwiftDataModels.swift`), with separate cache (never synced) and library (CloudKit-ready) stores. Wiring it in replaces LocalStore in Phase 2. The JSON store stays until then because it's simpler and crash-safe. |
| PCC "only where officially supported" (§4) | Opt-in PCC | Aligned: PCC is only reachable in **Enhanced** mode. `privateCloudComputeAvailable` stays false until the iOS 27 `PrivateCloudComputeLanguageModel` adapter is written and tested. |
| Paid account implied for StoreKit/CloudKit/widgets | Owner runs on own iPhone with a free Apple ID | `DebugFree` config is the default. Personalised widgets and iCloud need the paid program later. |
| Folder structure (§45) | Flat files | Re-organised: LumenCore/{Foundation, NewsEngine, Intelligence, Personalisation, Experiences}; App/{App, Core, Design, Features, Intelligence, Platform, Services}. |

## Spec features: status

✅ = logic in LumenCore with unit tests · 🟡 = UI/adapter written, not yet compiled · ⬜ = not started

| Spec § | Feature | Status |
|---|---|---|
| 4 | AI Intelligence Manager: capability detection, router, 6 operating modes, AI status page | ✅ router + modes · 🟡 probe + status page |
| 5 | Specialised engines | ✅ News (ingest/cluster), Editorial (FactGuard + Evidence), Personal (profile/DNA/ranker), Context (graph/timelines), Briefing (Catch Me Up), Performance (router constraints) · ⬜ Translation, Knowledge, Discovery engines |
| 6-7 | Source catalogue with permissions, on-device pipeline | ✅ (NER via NLTagger ⬜, HTML sanitisation basic) |
| 8 | Summarisation in 5 modes | ✅ extractive + pipeline · 🟡 Foundation Models adapter |
| 9 | Evidence Mode: entity/number/date/quote/negation checks, claim-to-evidence, wire-copy independence, strict topics, fallback | ✅ engine · 🟡 Evidence panel · ⬜ correction propagation to saved items |
| 10 | Multi-source clustering + indicators | ✅ merge/expire · ⬜ manual split, "conflicting reports" badge (engine exists via `.disputed`) |
| 11 | Connect the Dots | ✅ documented co-mention graph · ⬜ graph UI, AI "possible link" layer |
| 12 | Timelines + What Changed? | ✅ engine · 🟡 UI |
| 13 | My World dashboard | ✅ module planner · ⬜ UI (Home is the story pager for now) |
| 14 | Catch Me Up (periods, 1–15 min, skips read stories unless changed) | ✅ · 🟡 UI · ⬜ widget/Spotlight/quick-action entry points |
| 15-16 | Private personalisation, News DNA + profiles | ✅ · 🟡 UI · ⬜ automatic profile switching (opt-in), daypart profiles |
| 17-18 | Companion with grounded answers + typed tool calling with validation, confirmation, audit | ✅ policy · 🟡 grounded answers · ⬜ Foundation Models `Tool` adapters executing `AppAction`s |
| 19 | Research reports | ⬜ |
| 20-23 | Reading modes, design language, gestures, layout adaptation (incl. iPhone Duo) | 🟡 |
| 24 | System integration (widgets, Siri, Spotlight, Control Centre, Live Activities, Focus filters) | 🟡 widgets + one App Shortcut · ⬜ rest |
| 25 | Translation | ⬜ |
| 26 | Geographic discovery / map | ⬜ (Discover has country counts) |
| 27-28 | Personal newspaper, audio station | ⬜ |
| 29-30 | Search, knowledge library | ⬜ |
| 31 | Daily quiz | ⬜ |
| 33 | Settings | 🟡 partial |
| 34 | Notifications | 🟡 local notifications for followed stories |
| 35 | StoreKit 2 | ⬜ |
| 38-39 | Offline, iCloud | 🟡 offline cache · ⬜ iCloud |
| 46 | AI evaluation framework | ⬜ (FactGuard/Evidence tests are the seed; next: golden summaries set + Apple Evaluations framework) |

## Phase mapping (spec §49)
Phase 1 (native foundation) is complete in code except compiling on a Mac and SwiftData wiring. Large parts of Phases 2, 3 and 4 already exist as tested engines; their UIs are the main remaining work.
