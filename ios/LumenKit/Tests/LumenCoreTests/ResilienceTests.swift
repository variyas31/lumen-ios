import Foundation
import Testing
@testable import LumenCore

@Suite struct ConcurrencyFailSafeTests {
    @Test func timeoutReturnsEvenIfOperationIgnoresCancellation() async {
        let start = Date()
        do {
            _ = try await withTimeout(seconds: 0.2) { () -> Int in
                // Simulates a model call that never checks for cancellation.
                let end = Date().addingTimeInterval(2)
                while Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
                return 1
            }
            Issue.record("expected a timeout")
        } catch {
            #expect(error is TimeoutError)
        }
        #expect(Date().timeIntervalSince(start) < 1.5)
    }

    @Test func timeoutPassesThroughResultsAndErrors() async throws {
        let v = try await withTimeout(seconds: 2) { 42 }
        #expect(v == 42)
        struct Boom: Error {}
        await #expect(throws: Boom.self) { try await withTimeout(seconds: 2) { () -> Int in throw Boom() } }
    }

    @Test func limiterRunsOneAtATime() async throws {
        let limiter = AsyncLimiter(limit: 1)
        let counter = Counter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try await limiter.run {
                        await counter.enter()
                        try await Task.sleep(nanoseconds: 10_000_000)
                        await counter.leave()
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await counter.maxConcurrent == 1)
        #expect(await limiter.inFlight == 0)
    }

    actor Counter {
        var current = 0, maxConcurrent = 0
        func enter() { current += 1; maxConcurrent = max(maxConcurrent, current) }
        func leave() { current -= 1 }
    }

    @Test func circuitBreakerOpensCoolsDownAndRecovers() {
        var b = CircuitBreaker(failureThreshold: 3, cooldown: 60)
        let t0 = refNow
        b.recordFailure(now: t0); b.recordFailure(now: t0)
        #expect(b.allows(now: t0))
        b.recordFailure(now: t0)
        #expect(b.state(now: t0) == .open)
        #expect(!b.allows(now: t0.addingTimeInterval(30)))
        #expect(b.state(now: t0.addingTimeInterval(61)) == .halfOpen)
        // Trial fails: re-opens immediately.
        b.recordFailure(now: t0.addingTimeInterval(61))
        #expect(b.state(now: t0.addingTimeInterval(62)) == .open)
        #expect(b.trips == 2)
        b.recordSuccess()
        #expect(b.state(now: t0.addingTimeInterval(62)) == .closed)
    }

    @Test func backoffGrowsCapsAndJitters() {
        #expect(Backoff.delay(attempt: 1, base: 300, cap: 21600, jitter: 1) == 300)
        #expect(Backoff.delay(attempt: 3, base: 300, cap: 21600, jitter: 1) == 1200)
        #expect(Backoff.delay(attempt: 20, base: 300, cap: 21600, jitter: 1) == 21600)
        #expect(Backoff.delay(attempt: 3, base: 300, cap: 21600, jitter: 0) == 600)
    }
}

@Suite struct FetchHealthTests {
    @Test func offlineFailuresAreNotPenalised() {
        let h = FetchHealthPolicy.afterFailure(SourceHealth(), .network, now: refNow, othersSucceeded: false, jitter: 1)
        #expect(h.consecutiveFailures == 0)
        #expect(FetchHealthPolicy.shouldFetch(h, now: refNow, userInitiated: false))
        let portal = FetchHealthPolicy.afterFailure(SourceHealth(), .unexpectedContent, now: refNow, othersSucceeded: false, jitter: 1)
        #expect(portal.consecutiveFailures == 0)
    }

    @Test func networkFailureCountsWhenOthersWorked() {
        let h = FetchHealthPolicy.afterFailure(SourceHealth(), .network, now: refNow, othersSucceeded: true, jitter: 1)
        #expect(h.consecutiveFailures == 1)
        #expect(!FetchHealthPolicy.shouldFetch(h, now: refNow.addingTimeInterval(60), userInitiated: false))
        // Pull-to-refresh may retry a feed with few failures.
        #expect(FetchHealthPolicy.shouldFetch(h, now: refNow.addingTimeInterval(60), userInitiated: true))
    }

    @Test func goneAndForbiddenPause() {
        let gone = FetchHealthPolicy.afterFailure(SourceHealth(), .http(status: 410, retryAfter: nil), now: refNow, othersSucceeded: true, jitter: 1)
        #expect(gone.paused == .gone)
        #expect(!FetchHealthPolicy.shouldFetch(gone, now: refNow.addingTimeInterval(86400), userInitiated: true))
        var h = SourceHealth()
        for _ in 0..<3 { h = FetchHealthPolicy.afterFailure(h, .http(status: 403, retryAfter: nil), now: refNow, othersSucceeded: true, jitter: 1) }
        #expect(h.paused == .forbidden)
        #expect(FetchHealthPolicy.resume(h).paused == nil)
    }

    @Test func retryAfterIsHardEvenForPullToRefresh() {
        let h = FetchHealthPolicy.afterFailure(SourceHealth(), .http(status: 429, retryAfter: 7200), now: refNow, othersSucceeded: true, jitter: 1)
        #expect(!FetchHealthPolicy.shouldFetch(h, now: refNow.addingTimeInterval(3600), userInitiated: true))
        #expect(FetchHealthPolicy.shouldFetch(h, now: refNow.addingTimeInterval(7300), userInitiated: false))
        #expect(FetchHealthPolicy.retryAfter("120", now: refNow) == 120)
        #expect(FetchHealthPolicy.retryAfter("Tue, 01 Dec 2026 12:10:00 GMT", now: refNow) == 600)
    }

    @Test func successResetsAndKeepsValidators() {
        var h = FetchHealthPolicy.afterFailure(SourceHealth(), .unparseable, now: refNow, othersSucceeded: true, jitter: 1)
        h = FetchHealthPolicy.afterSuccess(h, now: refNow, etag: "\"abc\"", lastModified: nil)
        #expect(h.consecutiveFailures == 0 && h.etag == "\"abc\"" && h.lastSuccess == refNow)
    }

    @Test func detectsCaptivePortalHTML() {
        let html = Data("<!DOCTYPE html><html><body>Sign in to Wi-Fi</body></html>".utf8)
        let rss = Data("<?xml version=\"1.0\"?><rss></rss>".utf8)
        #expect(FetchHealthPolicy.looksLikeHTML(contentType: "text/html; charset=utf-8", firstBytes: html))
        #expect(!FetchHealthPolicy.looksLikeHTML(contentType: "text/html", firstBytes: rss))   // mislabelled RSS
        #expect(!FetchHealthPolicy.looksLikeHTML(contentType: "application/rss+xml", firstBytes: rss))
    }

    @Test func freshnessIsHonest() {
        #expect(FreshnessStatus.evaluate(lastSuccess: refNow, now: refNow, networkAvailable: false, failures: [], attempted: 0) == .offline(since: refNow))
        #expect(FreshnessStatus.evaluate(lastSuccess: nil, now: refNow, networkAvailable: true, failures: [.unexpectedContent, .unexpectedContent], attempted: 2) == .captivePortal)
        #expect(FreshnessStatus.evaluate(lastSuccess: refNow, now: refNow, networkAvailable: true, failures: [.unparseable], attempted: 4) == .partial(failed: 1, total: 4))
        #expect(FreshnessStatus.partial(failed: 1, total: 4).banner(now: refNow) == nil)   // one bad feed isn't worth a banner
        #expect(FreshnessStatus.evaluate(lastSuccess: refNow.addingTimeInterval(-5 * 3600), now: refNow, networkAvailable: true, failures: [], attempted: 0) == .stale(since: refNow.addingTimeInterval(-5 * 3600)))
        #expect(FreshnessStatus.evaluate(lastSuccess: refNow, now: refNow, networkAvailable: true, failures: [], attempted: 3) == .fresh)
    }
}

@Suite struct RecoveryTests {
    @Test func crashLoopEscalatesAndStableResets() {
        var h = LaunchHistory()
        #expect(LaunchGuard.beginLaunch(&h, now: refNow) == .normal)
        #expect(LaunchGuard.beginLaunch(&h, now: refNow) == .reducedAI)     // previous launch never became stable
        #expect(LaunchGuard.beginLaunch(&h, now: refNow) == .safeMode)
        #expect(LaunchGuard.beginLaunch(&h, now: refNow) == .resetCaches)
        LaunchGuard.markStable(&h, now: refNow)
        #expect(LaunchGuard.beginLaunch(&h, now: refNow) == .normal)
    }

    @Test func linkSafety() {
        #expect(LinkSafety.isSafeToOpen(URL(string: "https://www.bbc.co.uk/news/1")!))
        #expect(!LinkSafety.isSafeToOpen(URL(string: "javascript:alert(1)")!))
        #expect(!LinkSafety.isSafeToOpen(URL(string: "file:///etc/passwd")!))
        #expect(!LinkSafety.isSafeToOpen(URL(string: "https://bank.com@evil.example/")!))
        #expect(LinkSafety.upgraded(URL(string: "http://example.org/a")!)?.scheme == "https")
    }

    @Test func userFeedValidationBlocksLocalTargets() {
        #expect(LinkSafety.validateUserFeed(" https://example.org/rss ") == .success(URL(string: "https://example.org/rss")!))
        #expect(LinkSafety.validateUserFeed("http://example.org/rss") == .failure(.notHTTPS))
        #expect(LinkSafety.validateUserFeed("https://192.168.1.1/feed") == .failure(.localNetwork))
        #expect(LinkSafety.validateUserFeed("https://10.0.0.5/feed") == .failure(.localNetwork))
        #expect(LinkSafety.validateUserFeed("https://printer.local/feed") == .failure(.localNetwork))
        #expect(LinkSafety.validateUserFeed("https://localhost/feed") == .failure(.localNetwork))
        #expect(LinkSafety.validateUserFeed("https://[::1]/feed") == .failure(.localNetwork))
        #expect(LinkSafety.validateUserFeed("not a url") == .failure(.invalid))
    }

    @Test func tokenBudgetIsScriptAware() {
        let english = String(repeating: "word ", count: 700)       // 3,500 chars
        let chinese = String(repeating: "新闻", count: 1750)        // 3,500 chars
        #expect(abs(TokenBudget.estimate(english) - 1000) <= 1)
        #expect(TokenBudget.estimate(chinese) == 3500)
        let fitted = TokenBudget.fit(chinese, maxTokens: 100)
        #expect(fitted.count == 100)
        #expect(TokenBudget.fit("short", maxTokens: 100) == "short")
    }

    @Test func refusalsAreRecognised() {
        #expect(RefusalDetector.looksLikeRefusal("I'm sorry, but I can't help with that."))
        #expect(RefusalDetector.looksLikeRefusal("Sorry, I can\u{2019}t assist with this request."))
        #expect(RefusalDetector.looksLikeRefusal("   "))
        #expect(!RefusalDetector.looksLikeRefusal("Rescuers recovered 12 survivors after the crash, officials said."))
    }

    @Test func modelFailuresClassifiedAndBreakerAware() {
        struct FakeGuardrail: Error, CustomStringConvertible { var description: String { "GenerationError.guardrailViolation(context)" } }
        struct FakeContext: Error, CustomStringConvertible { var description: String { "exceededContextWindowSize(...)" } }
        #expect(ModelFailureKind.classify(FakeGuardrail()) == .guardrail)
        #expect(ModelFailureKind.classify(FakeContext()) == .contextTooLong)
        #expect(ModelFailureKind.classify(TimeoutError(seconds: 1)) == .timeout)
        #expect(!ModelFailureKind.guardrail.countsTowardBreaker)
        #expect(ModelFailureKind.timeout.countsTowardBreaker)
    }

    @Test func monitoredSummarizerRejectsRefusalText() async {
        struct Refuser: Summarizing {
            let engine: SummaryEngine = .onDeviceModel
            func summarize(_ input: SummaryInput, mode: SummaryMode) async throws -> SummaryDraft {
                SummaryDraft(headline: "x", body: "I'm sorry, I can't help with that.")
            }
        }
        let input = SummaryInput(storyID: "s", sources: [
            .init(articleID: "a", publisherName: "P", title: "Bridge reopens after repairs",
                  text: "The bridge reopened on Monday after six weeks of repairs, the council said. Traffic returned to normal by noon.",
                  publishedAt: refNow),
        ], targetLanguage: "en")
        let monitored = MonitoredSummarizer(Refuser()) { _, _ in }
        let result = await SummaryPipeline(chain: [monitored]).run(input, mode: .standard, now: refNow)
        #expect(result.engine == .extractive)   // the refusal was never shown
        #expect(!result.body.lowercased().contains("sorry"))
    }

    @Test func retentionBoundsGrowth() {
        var seen: [String: SeenVersion] = [:]
        let story = Story(id: "s", articleIDs: [], publisherIDs: [], firstReportedAt: refNow, lastUpdatedAt: refNow,
                          topics: [], countryCodes: [], representativeTitle: "t", centroidSimhash: 0)
        seen["old"] = SeenVersion(story: story, articles: [], at: refNow.addingTimeInterval(-40 * 86400))
        seen["new"] = SeenVersion(story: story, articles: [], at: refNow)
        #expect(Set(RetentionPolicy.prune(seen: seen, now: refNow).keys) == ["new"])
    }

    @Test func eventLogIsBoundedAndCollapsesRepeats() {
        var log = EventLog(capacity: 10)
        for i in 0..<25 { log.record(.info, "t", "event \(i)") }
        #expect(log.events.count == 10)
        log.record(.error, "net", "offline"); log.record(.error, "net", "offline")
        #expect(log.events.last?.message == "offline" && log.events.count == 10)
        #expect(log.events.filter { $0.message == "offline" }.count == 1)
    }
}

@Suite struct StorageFailSafeTests {
    struct Doc: Codable, Equatable { var name: String; var count: Int }

    func tempStore() -> SafeFileStore {
        SafeFileStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("lumen-test-\(UUID().uuidString)"))
    }

    @Test func roundTripAndBackup() throws {
        let store = tempStore()
        try store.save(Doc(name: "a", count: 1), name: "d.json")
        try store.save(Doc(name: "b", count: 2), name: "d.json")
        let (v, outcome) = store.load(Doc.self, name: "d.json")
        #expect(v == Doc(name: "b", count: 2) && outcome == .loaded)
        #expect(FileManager.default.fileExists(atPath: store.directory.appendingPathComponent("d.json.bak").path))
    }

    @Test func corruptPrimaryRecoversFromBackup() throws {
        let store = tempStore()
        try store.save(Doc(name: "good", count: 1), name: "d.json")
        try store.save(Doc(name: "newer", count: 2), name: "d.json")
        try Data("{ truncated".utf8).write(to: store.directory.appendingPathComponent("d.json"))
        let (v, outcome) = store.load(Doc.self, name: "d.json")
        #expect(v == Doc(name: "good", count: 1))
        if case .recoveredFromBackup = outcome {} else { Issue.record("expected recovery, got \(outcome)") }
        // Restored: the next load is clean.
        #expect(store.load(Doc.self, name: "d.json").outcome == .loaded)
    }

    @Test func bothCorruptStartsFreshWithoutCrashing() throws {
        let store = tempStore()
        try Data("x".utf8).write(to: store.directory.appendingPathComponent("d.json"))
        try Data("y".utf8).write(to: store.directory.appendingPathComponent("d.json.bak"))
        let (v, outcome) = store.load(Doc.self, name: "d.json")
        #expect(v == nil)
        if case .reset = outcome {} else { Issue.record("expected reset") }
    }

    @Test func crashMidSaveUsesBackup() throws {
        let store = tempStore()
        try store.save(Doc(name: "a", count: 1), name: "d.json")
        try store.save(Doc(name: "b", count: 2), name: "d.json")
        try FileManager.default.removeItem(at: store.directory.appendingPathComponent("d.json"))   // as if killed between moves
        #expect(store.load(Doc.self, name: "d.json").value == Doc(name: "a", count: 1))
    }

    @Test func lenientDecodingKeepsGoodFields() throws {
        struct V2: Codable {
            var tags: [String] = []
            var items: [Doc] = []
            var mode: String = "auto"
            enum CodingKeys: String, CodingKey { case tags, items, mode }
            init() {}
            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                tags = c.lenient([String].self, .tags, default: ["default"])
                items = c.lenientArray(Doc.self, .items, default: [])
                mode = c.lenient(String.self, .mode, default: "auto")
            }
        }
        // tags has the wrong type, one item is broken, mode is missing (older app version).
        let json = #"{"tags": 5, "items": [{"name":"ok","count":1}, {"name":"bad"}]}"#
        let v = try JSONDecoder().decode(V2.self, from: Data(json.utf8))
        #expect(v.tags == ["default"])
        #expect(v.items == [Doc(name: "ok", count: 1)])
        #expect(v.mode == "auto")
    }
}

@Suite struct ParserLimitsTests {
    @Test func capsEntriesAndTitleLength() throws {
        let longTitle = String(repeating: "a", count: 1000)
        var items = ""
        for i in 0..<400 { items += "<item><title>\(i == 0 ? longTitle : "Item \(i)")</title><link>https://example.org/\(i)</link><pubDate>Tue, 01 Dec 2026 10:00:00 GMT</pubDate></item>" }
        let xml = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>T</title>\(items)</channel></rss>"
        let feed = try FeedParser.parse(Data(xml.utf8))
        #expect(feed.entries.count == 300)
        #expect(feed.entries[0].title.count == 301)    // 300 chars + ellipsis
    }
}
