# Fail-safes

Every way Lumen can fail on a phone, what protects against it, and where the code lives.
Core logic is in `LumenCore/Resilience/` and covered by `ResilienceTests.swift` (27 tests).

## 1. App won't start (crash loop)

| Failure | Fail-safe | Code |
|---|---|---|
| A crash during launch repeats on every launch (bad cache file, model bug, corrupt data) | **LaunchGuard.** A counter is written to disk *before* any risky work and cleared after 6 s of normal use or a normal move to the background. Unfinished launches escalate: 1 → AI off for the session, 2 → safe mode (skip the news cache and widgets, library only), 3+ → news cache quarantined. Bookmarks and settings are never touched. | `Recovery.swift` `LaunchGuard`, `LocalStore.swift` `LaunchRecorder`, `AppModel.bootstrap` |
| Background refresh launches are killed by iOS | Not counted as crashes (only foreground launches count). | `AppModel.bootstrap(foreground:)` |
| User wants out of safe mode | Settings > Diagnostics > Leave safe mode. | `DiagnosticsView` |

## 2. Data loss or corruption

| Failure | Fail-safe | Code |
|---|---|---|
| Power loss / crash mid-write | Write to `.tmp`, **decode it back to verify**, rotate the old file to `.bak`, then move into place. Every step leaves a complete file. | `SafeFileStore.save` |
| File is corrupt on load | Quarantine it (newest 3 kept for diagnosis), restore `.bak`, log it. If both are bad, start from defaults. Never a crash. | `SafeFileStore.load` |
| App update adds/renames/retypes a field | **Tolerant decoding**: a bad field falls back to its default, a bad bookmark is dropped alone. Previously one new field made the whole library unreadable. | `KeyedDecodingContainer.lenient*`, `LocalStore.Library.init(from:)` |
| Out-of-order saves overwrite newer data | Every library save carries a generation number; older copies are ignored. | `LocalStore.saveLibrary(_:generation:)` |
| Settings changed via toggles never saved | Library saved whenever the app goes to the background. | `AppModel.persistNow`, `LumenApp` scenePhase |
| Disk nearly full | Under 150 MB free the rebuildable news cache isn't written; the small library always is. "Disk full" is detected and logged. | `LocalStore.saveSnapshot`, `SafeFileStore.isDiskFull` |
| Unbounded growth over months | Caps: 600 summaries (live stories only), 30 days / 3,000 "seen" versions, 200 audit entries, event log 300 lines, 10 crash reports. | `RetentionPolicy`, `EventLog` |
| News cache bloats iCloud backups | Cache excluded from backup (it can be rebuilt). | `LocalStore.excludeFromBackup` |
| "Delete history" left data in memory, which was saved straight back | Fixed: "Clear cached news" (keeps library) and "Reset everything" (with confirmation) clear memory and disk, and block in-flight saves. | `AppModel.clearCachedNews`, `eraseEverything` |

## 3. Network and feeds

| Failure | Fail-safe | Code |
|---|---|---|
| Offline: every feed fails | **Bug fixed.** Previously every feed got a 5-minute+ backoff, so the first refresh after reconnecting fetched nothing. Now environmental failures are only counted when another feed succeeded in the same refresh. | `FetchHealthPolicy.afterFailure(othersSucceeded:)`, two-phase `FeedFetcher.fetchAll` |
| First launch reported "offline" | **Bug fixed.** The network monitor has no answer for the first milliseconds; unknown is now treated as "try". | `CapabilityProbe.snapshot` |
| Connection returns | Automatic refresh, no pull needed. | `CapabilityProbe.onReconnect` |
| Hotel/airport Wi-Fi login page answers instead of the feed | Detected (HTML instead of XML, with a check for publishers that mislabel RSS). No feed is penalised; banner says "This Wi-Fi network needs you to sign in". | `FetchHealthPolicy.looksLikeHTML`, `FreshnessStatus.captivePortal` |
| A publisher's server is struggling | Exponential backoff 5 min → 6 h with jitter (so phones don't retry in lock-step). | `Backoff.delay` |
| Rate-limited (429/503) | `Retry-After` honoured (seconds or HTTP date), capped at 24 h; pull-to-refresh can't override it. | `FetchHealthPolicy`, `hardNotBefore` |
| Feed removed (410) or blocked (3× 401/403) or broken for ~2 weeks | Paused, shown in Settings > Diagnostics with "Try again". No infinite retries. | `SourceHealth.PauseReason` |
| Huge or hostile feed | 3 MB cap (checked against Content-Length and while streaming), 300 entries, 300-char titles, XXE off. | `FeedFetcher`, `FeedParser` |
| Slow publisher stalls everything | 15 s per request (10 s in background), 30 s per resource, 4 feeds at once, 2 per host. | `FeedFetcher` |
| Background refresh overruns its ~30 s | Stops starting fetches after 22 s, checks cancellation, saves partial results. Overrunning would make iOS grant fewer future refreshes. | `refresh(background:budget:)` |
| Refresh spinner stuck forever | `defer` always restores the phase. | `AppModel.refresh` |
| UI freezes / watchdog kill during big refresh | Story clustering (embeddings) runs off the main thread. | `Task.detached` in `refresh` |
| User doesn't know the news is old | One-line banner: offline (with age), Wi-Fi login, stale > 3 h, or half the sources failing. Silent when one feed fails. | `FreshnessStatus.banner`, `StatusBanner` |

## 4. On-device AI

| Failure | Fail-safe | Code |
|---|---|---|
| Model call hangs | Hard timeout that returns even if the model ignores cancellation (a task group can't do that). 15 s for summaries, 20 s for Ask. | `withTimeout` |
| Concurrent requests rejected / memory pressure | One model request at a time across the app; others queue. | `AsyncLimiter`, `FoundationModelsSummarizer.limiter` |
| News about crashes, wars or crime trips Apple's guardrails | Common with guided generation. Retry as plain text with Apple's `permissiveContentTransformations` (only valid for String output, per Apple's docs), keep the publisher's headline, then FactGuard + Evidence check it. If that fails too: extractive summary. | `FoundationModelsSummarizer.summarize` |
| Model answers "I'm sorry, I can't help with that" as text | Detected and never shown; falls back to extractive. | `RefusalDetector`, `MonitoredSummarizer` |
| "Exceeded context window" | Script-aware token estimate (Chinese/Japanese/Korean ≈ 1 char per token, Hindi/Arabic/Cyrillic ≈ 2, Latin ≈ 3.5; the old 4-chars rule under-counted CJK 4×). On overflow, halve and retry once. | `TokenBudget`, `ModelFailureKind.contextTooLong` |
| Model keeps failing (not ready, broken update) | Circuit breaker: 3 failures → AI summaries paused 10 min, then one trial. Content refusals don't count, so one sensitive story can't switch AI off for everything. | `CircuitBreaker`, `ModelFailureKind.countsTowardBreaker` |
| Apple renames error types between SDKs | Errors classified by description, not type. | `ModelFailureKind.classify` |
| Hot phone / Low Power / low battery | Router downgrades to extractive (existing). | `AIRouter` |
| Prompt injection in feed text | Sources fenced as untrusted data; summaries checked against sources (existing). | Instructions, `FactGuard`, `EvidenceEngine` |
| Two views ask for the same summary | Coalesced into one generation. | `AppModel.inFlightSummaries` |

## 5. Links, input and notifications

| Failure | Fail-safe | Code |
|---|---|---|
| Feed link is `javascript:`, `file:`, or hides credentials (`https://bank.com@evil.example`) | Only plain http(s) links open, upgraded to https. Same check for image URLs. | `LinkSafety.isSafeToOpen/upgraded` |
| User adds a feed pointing at their router or `.local` device | Rejected (also avoids the Local Network permission prompt). Re-checked on every refresh. | `LinkSafety.validateUserFeed` |
| Malformed deep link | Only `lumen://story` and `lumen://rush` accepted. | `DeepLink.handle` |
| Notification flood | At most 3 alerts per refresh; none in recovery mode. | `LocalAlerts` |

## 6. Memory, images, widgets

| Failure | Fail-safe | Code |
|---|---|---|
| Memory warning | Drop decoded images and summaries outside the top 30 stories. | `AppModel.trimMemory`, `ImageLoader.purge` |
| 24 MP press photo decoded at full size (~96 MB, app killed) | Decoded at display size, capped at 2,400 px; 25 MB download cap; must be `image/*`. | `ImageLoader` |
| Image host down | Skipped for 5 minutes instead of re-requested by every card. | `ImageLoader.failedHosts` |
| Widget fetch fails (free Apple ID mode) | Whole fetch capped at 12 s, feeds fetched in parallel; on failure shows the last good headlines (< 24 h old) and retries in 15 min instead of 60. | `HeadlinesProvider` |

## 7. Diagnostics (all on device)

- Event log: what failed and when (never what you read). Repeats collapse so a failure loop can't wipe history.
- MetricKit crash, hang and disk-write reports kept locally (newest 10).
- Settings > Diagnostics shows recovery state, AI status, failing sources, free storage and recent events, with a **Share diagnostics** button. Nothing leaves the phone unless you tap it.

## Not covered yet (honest list)

- iCloud sync conflicts (sync isn't built yet; Phase 4).
- Remote kill switch for a bad feed or prompt: impossible without a server of ours, by design. The local equivalents are pausing, the circuit breaker and safe mode.
- Keychain is unused (no secrets stored), so no keychain failure handling is needed yet.
