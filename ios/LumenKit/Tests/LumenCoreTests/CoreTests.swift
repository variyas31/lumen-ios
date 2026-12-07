import Foundation
import Testing
@testable import LumenCore

// MARK: - Helpers

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "xml", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

let refNow = ISO8601DateFormatter().date(from: "2026-12-01T12:00:00Z")!

func article(_ id: String, _ title: String, excerpt: String? = nil, publisher: String,
             hoursAgo: Double = 1, countries: [String] = [], topics: [Topic] = []) -> Article {
    let text = [title, excerpt].compactMap { $0 }.joined(separator: ". ")
    return Article(id: id, feedID: "f-\(publisher)", publisherID: publisher,
                   url: URL(string: "https://example.org/\(id)")!, title: title, excerpt: excerpt,
                   publishedAt: refNow.addingTimeInterval(-hoursAgo * 3600), countryCodes: countries,
                   topics: topics, simhash: SimHash.fingerprint(text))
}

let openFeed = FeedSource(id: "f1", publisherID: "fixture-bank", url: URL(string: "https://example.org/rss")!,
                          kind: .rss, countryCode: "AU", licence: .verified, permissions: .userAdded)

// MARK: - Feed parsing

@Suite struct FeedParserTests {
    @Test func parsesRSS() throws {
        let feed = try FeedParser.parse(try fixture("sample_rss"))
        #expect(feed.title == "Fixture Central Bank - Media Releases")
        #expect(feed.language == "en-au")
        #expect(feed.entries.count == 2, "entry with empty title must be dropped")
        let first = try #require(feed.entries.first)
        #expect(first.title == "Fixture Bank holds cash rate at 3.60 per cent")
        #expect(first.imageURL?.absoluteString == "https://example.org/img/board.jpg")
        #expect(first.author == "Media Office")
        #expect(first.categories == ["Monetary Policy"])
        #expect(first.published == ISO8601DateFormatter().date(from: "2026-12-01T03:30:00Z"))
        #expect(first.summaryHTML?.contains("3.60 per cent") == true)
    }

    @Test func parsesAtom() throws {
        let feed = try FeedParser.parse(try fixture("sample_atom"))
        #expect(feed.title == "Fixture Government News")
        #expect(feed.entries.count == 2)
        let e = feed.entries[0]
        #expect(e.link.absoluteString == "https://example.gov/government/news/flood-defence-programme")
        #expect(e.imageURL?.absoluteString == "https://example.gov/img/flood.jpg")
        #expect(e.author == "Department for Fixture Affairs")
        #expect(e.categories == ["climate"])
        #expect(e.published != nil, "fractional-second ISO dates must parse")
        #expect(feed.entries[1].link.absoluteString == "https://example.gov/government/consultations/bus-fares",
                "link without rel defaults to alternate")
    }

    @Test func rejectsNonFeeds() {
        #expect(throws: FeedParseError.notAFeed) { try FeedParser.parse(Data("<html><body/></html>".utf8)) }
        #expect(throws: (any Error).self) { try FeedParser.parse(Data("not xml".utf8)) }
    }

    @Test func rfc822Variants() {
        #expect(FeedDate.parse("Tue, 01 Dec 2026 03:30:00 GMT") != nil)
        #expect(FeedDate.parse("Tue, 1 Dec 2026 03:30:00 +1100") != nil)
        #expect(FeedDate.parse("2026-12-01T03:30:00+05:30") != nil)
        #expect(FeedDate.parse("yesterday") == nil)
    }
}

// MARK: - URLs and ingestion

@Suite struct IngestionTests {
    @Test func canonicalisesTrackingParams() {
        let a = URL(string: "http://M.Example.org/news/story/?utm_source=rss&id=7&fbclid=x#top")!
        let b = URL(string: "https://www.example.org/news/story?id=7")!
        #expect(URLCanonicalizer.canonical(a) == URLCanonicalizer.canonical(b))
        #expect(URLCanonicalizer.articleID(for: a) == URLCanonicalizer.articleID(for: b))
    }

    @Test func buildsArticlesRespectingPermissionsAndAge() throws {
        let feed = try FeedParser.parse(try fixture("sample_rss"))
        let articles = ArticleBuilder().build(entries: feed.entries, feed: openFeed, feedLanguage: feed.language, now: refNow)
        #expect(articles.count == 2)
        let a = articles[0]
        #expect(a.url.query == nil, "utm params stripped")
        #expect(a.languageCode == "en")
        #expect(a.countryCodes.contains("AU"))
        #expect(a.topics.contains(.economy))
        #expect(a.excerpt?.hasPrefix("At its meeting today") == true)

        var restricted = openFeed
        restricted.permissions = .headlineOnly
        let headlineOnly = ArticleBuilder().build(entries: feed.entries, feed: restricted, feedLanguage: nil, now: refNow)
        #expect(headlineOnly.allSatisfy { $0.excerpt == nil && $0.imageURL == nil })

        let later = refNow.addingTimeInterval(10 * 86_400)
        #expect(ArticleBuilder().build(entries: feed.entries, feed: openFeed, feedLanguage: nil, now: later).isEmpty,
                "items older than maxAge are dropped")
    }

    @Test func licenceGating() {
        var f = openFeed
        f.licence = .needsLegalReview
        #expect(f.isFetchable(releaseBuild: false))
        #expect(!f.isFetchable(releaseBuild: true))
        f.licence = .userAddOnly
        #expect(!f.isFetchable(releaseBuild: false))
        f.origin = .userAdded
        #expect(f.isFetchable(releaseBuild: true))
    }

    @Test func gazetteerAvoidsPronounUs() {
        #expect(CountryGazetteer.countries(in: "They told us the plan").isEmpty)
        #expect(CountryGazetteer.countries(in: "The U.S. and New Zealand signed") == ["US", "NZ"])
        #expect(CountryGazetteer.countries(in: "Zealand is a Danish island").isEmpty)
    }
}

// MARK: - Dedupe and clustering

@Suite struct ClusteringTests {
    @Test func simhashNearDuplicates() {
        let a = SimHash.fingerprint("Central bank holds cash rate at 3.60 per cent as inflation eases")
        let b = SimHash.fingerprint("Central bank holds cash rate at 3.60 per cent as inflation eases further")
        let c = SimHash.fingerprint("Cricket: India beat Australia by six wickets in Perth")
        #expect(SimHash.similarity(a, b) > SimHash.similarity(a, c))
        #expect(SimHash.distance(a, a) == 0)
    }

    @Test func clustersSameEventAcrossPublishers() {
        var clusterer = StoryClusterer()
        clusterer.add([
            article("a1", "Reserve Bank holds cash rate at 3.60 per cent", excerpt: "The board left rates unchanged citing sticky inflation.",
                    publisher: "p1", hoursAgo: 3, countries: ["AU"]),
            article("a2", "RBA leaves interest rates on hold at 3.60%", excerpt: "Reserve Bank board keeps cash rate unchanged as inflation stays sticky.",
                    publisher: "p2", hoursAgo: 2, countries: ["AU"]),
            article("a3", "India beat Australia by six wickets in Perth Test", excerpt: "Cricket: a dominant bowling display.",
                    publisher: "p3", hoursAgo: 1, countries: ["IN", "AU"]),
        ])
        let stories = clusterer.stories
        #expect(stories.count == 2)
        let rates = stories.first { $0.articleIDs.contains("a1") }
        #expect(rates?.articleIDs.contains("a2") == true)
        #expect(rates?.publisherCount == 2)
    }

    @Test func idempotentReAdd() {
        var clusterer = StoryClusterer()
        let a = article("a1", "Flood defence programme announced", publisher: "p1")
        clusterer.add([a])
        let changed = clusterer.add([a])
        #expect(changed.isEmpty)
        #expect(clusterer.stories.count == 1)
    }

    /// Paraphrases share almost no words; only the embedding links them. Toy embedder: one axis per event.
    struct EventEmbedder: TextEmbedding {
        func vector(for text: String, language: String?) -> [Float]? {
            let t = text.lowercased()
            if t.contains("rba") || t.contains("reserve bank") || t.contains("rates") { return [1, 0, 0] }
            if t.contains("cricket") || t.contains("wickets") { return [0, 1, 0] }
            return [0, 0, 1]
        }
    }

    @Test func restoredStoriesStillMatchByMeaning() {
        let first = article("a1", "Reserve Bank holds cash rate at 3.60 per cent", publisher: "p1", hoursAgo: 3)
        var before = StoryClusterer(embedder: EventEmbedder())
        before.add([first])
        // Relaunch: stories come back from disk without centroids.
        var after = StoryClusterer(embedder: EventEmbedder(), existing: before.stories)
        after.add([article("a2", "RBA keeps borrowing costs on hold", publisher: "p2", hoursAgo: 1)])
        #expect(after.stories.count == 1, "the same event must not split into a duplicate after a relaunch")
    }

    /// Seen on live feeds: one outlet's unrelated features chained into a single "story".
    @Test func unrelatedFeaturesDoNotSnowball() {
        var c = StoryClusterer()
        c.add([
            article("g1", "Top chefs reveal their emergency store-cupboard favourites", publisher: "guardian", hoursAgo: 5),
            article("g2", "My off-grid Christmas in northern Spain: a holiday from tradition", publisher: "guardian", hoursAgo: 4),
            article("g3", "How to spot a fake TV licence renewal email this Christmas", publisher: "guardian", hoursAgo: 3),
            article("g4", "Political thriller review: wild, weird and leaves you foxed", publisher: "guardian", hoursAgo: 2),
        ])
        #expect(c.stories.count == 4)
    }

    @Test func oneSharedWordIsNotEnough() {
        var c = StoryClusterer()
        c.add([
            article("a", "Trump wins third UK Championship snooker title", publisher: "bbc", hoursAgo: 3),
            article("b", "Trump demands giant Fed rate cut before expected hike", publisher: "nbc", hoursAgo: 2),
        ])
        #expect(c.stories.count == 2, "a shared surname alone must not merge snooker and the Fed")
    }

    @Test func respectsTimeWindow() {
        var clusterer = StoryClusterer()
        clusterer.add([article("old", "Parliament passes budget bill", publisher: "p1", hoursAgo: 80)])
        clusterer.add([article("new", "Parliament passes budget bill", publisher: "p2", hoursAgo: 1)])
        #expect(clusterer.stories.count == 2, "same words three days apart are separate events")
    }
}

// MARK: - Fact guard and summaries

@Suite struct SummaryTests {
    let source = "The Board decided to leave the cash rate target unchanged at 3.60 per cent. "
        + "Inflation was 2.9 per cent over the year to the September quarter. "
        + "Governor Michele Bullock said the Board \"remains vigilant to upside risks\" to inflation."

    @Test func passesFaithfulSummary() {
        let r = FactGuard.check(summary: "The cash rate stays at 3.60 per cent while inflation sits at 2.9 per cent.", sources: [source])
        #expect(r.passed, "\(r.issues)")
    }

    @Test func catchesInventedNumberNameAndQuote() {
        let r = FactGuard.check(
            summary: "The cash rate stays at 3.85 per cent, said Treasurer Jim Chalmers, adding the Board \"will cut rates soon\".",
            sources: [source])
        #expect(r.issues.contains(.unsupportedNumber("3.85")))
        #expect(r.issues.contains(where: { if case .unsupportedName(let n) = $0 { n.contains("Chalmers") } else { false } }))
        #expect(r.issues.contains(where: { if case .unsupportedQuote = $0 { true } else { false } }))
    }

    @Test func numberNormalisation() {
        #expect(FactGuard.numbers(in: "1,200 homes and 3.50%") == ["1200", "3.5"])
    }

    @Test func extractiveStaysWithinBudgetAndCopiesSources() async {
        let input = SummaryInput(storyID: "s1", sources: [
            .init(articleID: "a1", publisherName: "P1", title: "Bank holds rate at 3.60 per cent", text: source, publishedAt: refNow),
            .init(articleID: "a2", publisherName: "P2", title: "Rates on hold as inflation eases",
                  text: "The cash rate target was left at 3.60 per cent. Markets had expected no change to the cash rate.", publishedAt: refNow),
        ], targetLanguage: "en")
        let draft = ExtractiveSummarizer().summarizeSync(input, mode: .standard)
        #expect(!draft.body.isEmpty)
        #expect(draft.body.split(separator: " ").count <= 70)
        #expect(FactGuard.check(summary: draft.body, headline: draft.headline,
                                sources: input.sources.map { $0.title + ". " + $0.text }).passed)

        struct Hallucinating: Summarizing {
            let engine: SummaryEngine = .onDeviceModel
            func summarize(_ input: SummaryInput, mode: SummaryMode) async throws -> SummaryDraft {
                SummaryDraft(headline: "Bank raises rate to 4.10 per cent", body: "The bank raised rates to 4.10 per cent.")
            }
        }
        let result = await SummaryPipeline(chain: [Hallucinating()]).run(input, mode: .standard, now: refNow)
        #expect(result.engine == .extractive, "a summary that fails the fact guard must be replaced")
        #expect(!result.isAIGenerated)
    }
}

// MARK: - Personalisation and ranking

@Suite struct RankingTests {
    func story(_ id: String, topic: Topic, publishers: Int, hoursAgo: Double, countries: [String] = []) -> Story {
        Story(id: id, articleIDs: (0..<publishers).map { "\(id)-\($0)" },
              publisherIDs: Set((0..<publishers).map { "pub\($0)-\(id)" }),
              firstReportedAt: refNow.addingTimeInterval(-hoursAgo * 3600),
              lastUpdatedAt: refNow.addingTimeInterval(-hoursAgo * 3600),
              topics: [topic], countryCodes: countries, representativeTitle: id, centroidSimhash: 0)
    }

    @Test func profileLearnsAndDecays() {
        var p = InterestProfile(now: refNow)
        let s = story("t", topic: .technology, publishers: 1, hoursAgo: 1)
        p.record(.liked, story: s, now: refNow)
        let before = p.topic["technology"] ?? 0
        #expect(before > 0)
        p.decay(to: refNow.addingTimeInterval(21 * 86_400))
        #expect(abs((p.topic["technology"] ?? 0) - before / 2) < 0.01, "one half-life halves the weight")
        p.isPaused = true
        p.record(.liked, story: s)
        #expect(abs((p.topic["technology"] ?? 0) - before / 2) < 0.01, "paused profile does not learn")
    }

    @Test func publicInterestFloorBeatsNarrowTaste() {
        var p = InterestProfile(now: refNow)
        let sportStories = (0..<15).map { story("sport\($0)", topic: .sport, publishers: 1, hoursAgo: 0.5) }
        for s in sportStories { p.record(.liked, story: s, now: refNow) }
        let major = story("major", topic: .world, publishers: 9, hoursAgo: 6)
        let ranked = FeedRanker().rank(sportStories + [major], profile: p, prefs: FeedPreferences(), seen: [], now: refNow)
        let pos = ranked.firstIndex { $0.story.id == "major" }!
        #expect(pos < 10, "major public-interest story must appear in the first 10, was \(pos)")
        #expect(ranked[pos].explanation.reasons.contains(.majorStory(publishers: 9)))
    }

    @Test func diversityAvoidsTopicRuns() {
        let stories = (0..<6).map { story("tech\($0)", topic: .technology, publishers: 2, hoursAgo: 1) }
            + (0..<6).map { story("sci\($0)", topic: .science, publishers: 2, hoursAgo: 1.2) }
        let ranked = FeedRanker().rank(stories, profile: InterestProfile(now: refNow), prefs: FeedPreferences(), seen: [], now: refNow)
        let firstFour = ranked.prefix(4).compactMap { $0.story.topics.first }
        #expect(Set(firstFour).count == 2, "first four should mix topics: \(firstFour)")
    }

    @Test func seenStoriesSink() {
        let a = story("a", topic: .world, publishers: 3, hoursAgo: 1)
        let b = story("b", topic: .science, publishers: 3, hoursAgo: 1)
        let ranked = FeedRanker().rank([a, b], profile: InterestProfile(now: refNow), prefs: FeedPreferences(), seen: ["a"], now: refNow)
        #expect(ranked.first?.story.id == "b")
    }
}

// MARK: - AI routing

@Suite struct AIRoutingTests {
    let router = AIRouter()

    @Test func olderIPhoneGetsExtractiveNeverFakeAI() {
        let caps = DeviceCapabilities(onDeviceModel: .deviceNotEligible)
        #expect(router.route(.summarize(mode: .standard, language: "en", estimatedTokens: 800, interactive: true), caps: caps) == .extractive)
        if case .unavailable(let reason) = router.route(.companionAnswer(language: "en", estimatedTokens: 500), caps: caps) {
            #expect(reason.contains("Apple Intelligence"))
        } else { Issue.record("companion must report unavailable, not pretend") }
    }

    @Test func onDeviceWhenAvailableAndCool() {
        let caps = DeviceCapabilities(onDeviceModel: .available, onDeviceModelLanguages: ["en"])
        #expect(router.route(.summarize(mode: .standard, language: "en", estimatedTokens: 2000, interactive: false), caps: caps) == .onDeviceModel)
    }

    @Test func backgroundWorkBacksOffWhenHot() {
        let caps = DeviceCapabilities(onDeviceModel: .available, onDeviceModelLanguages: ["en"], thermal: .serious)
        #expect(router.route(.summarize(mode: .standard, language: "en", estimatedTokens: 2000, interactive: false), caps: caps) == .extractive)
        #expect(router.route(.backgroundEnrichment(language: "en"), caps: caps) == .defer_)
    }

    @Test func pccOnlyWhenUserOptedIn() {
        var caps = DeviceCapabilities(onDeviceModel: .available, onDeviceModelLanguages: ["en"], privateCloudComputeAvailable: true)
        let big = AITask.companionAnswer(language: "en", estimatedTokens: 20_000)
        #expect(router.route(big, caps: caps) != .privateCloudCompute)
        caps.userAllowsPrivateCloudCompute = true
        #expect(router.route(big, caps: caps) == .privateCloudCompute)
    }

    @Test func unsupportedLanguageFallsBack() {
        let caps = DeviceCapabilities(onDeviceModel: .available, onDeviceModelLanguages: ["en"])
        #expect(router.route(.summarize(mode: .standard, language: "ta", estimatedTokens: 500, interactive: false), caps: caps) == .extractive)
        #expect(router.route(.embed(language: "ta"), caps: caps) == .lexical)
    }

    @Test func cacheWins() {
        let caps = DeviceCapabilities(onDeviceModel: .available, onDeviceModelLanguages: ["en"])
        #expect(router.route(.summarize(mode: .ultra, language: "en", estimatedTokens: 100, interactive: true), caps: caps, hasCachedResult: true) == .cached)
    }
}

// MARK: - Foldable posture

@Suite struct PostureTests {
    @Test func nonFoldingIsSlab() {
        var c = PostureClassifier()
        #expect(c.update(hinge: nil, foldAxis: nil) == .slab)
    }

    @Test func tabletopAndBookFromFoldAxis() {
        var c = PostureClassifier()
        #expect(c.update(hinge: .init(status: .partiallyOpen, angleDegrees: 110), foldAxis: .horizontal) == .tabletop)
        var d = PostureClassifier()
        #expect(d.update(hinge: .init(status: .partiallyOpen, angleDegrees: 110), foldAxis: .vertical) == .book)
    }

    @Test func hysteresisPreventsFlicker() {
        var c = PostureClassifier()
        #expect(c.update(hinge: .init(status: .partiallyOpen, angleDegrees: 145), foldAxis: .horizontal) == .tabletop)
        #expect(c.update(hinge: .init(status: .partiallyOpen, angleDegrees: 155), foldAxis: .horizontal) == .tabletop, "inside band: stay")
        #expect(c.update(hinge: .init(status: .partiallyOpen, angleDegrees: 165), foldAxis: .horizontal) == .flat, "past exit: flat")
        #expect(c.update(hinge: .init(status: .partiallyOpen, angleDegrees: 155), foldAxis: .horizontal) == .flat, "inside band from flat: stay flat")
    }

    @Test func closedAndOpen() {
        var c = PostureClassifier()
        #expect(c.update(hinge: .init(status: .closed, angleDegrees: 0), foldAxis: nil) == .slab)
        #expect(c.update(hinge: .init(status: .fullyOpen, angleDegrees: 180), foldAxis: nil) == .flat)
    }

    @Test func layoutPlans() {
        // iPhone 17-class portrait
        #expect(LayoutPlan.make(width: 402, height: 874, posture: .slab, usesVerticalToolbar: false).arrangement == .singleColumn)
        // Duo outer display (466 x 678 pt)
        #expect(LayoutPlan.make(width: 466, height: 678, posture: .slab, usesVerticalToolbar: true).arrangement == .singleColumn)
        // Duo inner, natural landscape (951 x 669 pt), flat
        let inner = LayoutPlan.make(width: 951, height: 669, posture: .flat, usesVerticalToolbar: true)
        #expect(inner.arrangement == .twoPane)
        #expect(inner.chrome == .verticalToolbar)
        // Duo inner rotated to portrait (669 x 951 pt): one generous column
        #expect(LayoutPlan.make(width: 669, height: 951, posture: .flat, usesVerticalToolbar: false).arrangement == .singleColumn)
        // Half-folded
        #expect(LayoutPlan.make(width: 951, height: 669, posture: .book, usesVerticalToolbar: true).arrangement == .splitAcrossFold)
        let table = LayoutPlan.make(width: 669, height: 951, posture: .tabletop, usesVerticalToolbar: false)
        #expect(table.arrangement == .stackedAcrossFold && table.avoidsCrease)
    }
}

// MARK: - Rush mode, timelines, finance

@Suite struct ExperienceTests {
    func ranked(_ id: String, topic: Topic, publishers: Int, hoursAgo: Double) -> RankedStory {
        let s = Story(id: id, articleIDs: (0..<publishers).map { "\(id)-\($0)" },
                      publisherIDs: Set((0..<publishers).map { "p\($0)" }),
                      firstReportedAt: refNow.addingTimeInterval(-hoursAgo * 3600),
                      lastUpdatedAt: refNow.addingTimeInterval(-hoursAgo * 3600),
                      topics: [topic], countryCodes: [], representativeTitle: id, centroidSimhash: 0)
        return RankedStory(story: s, score: 0, explanation: .init(reasons: []))
    }

    @Test func rushFitsBudgetAndKeepsMustKnow() {
        let feed = (0..<30).map { ranked("tech\($0)", topic: .technology, publishers: 1, hoursAgo: 1) }
            + [ranked("crash", topic: .world, publishers: 10, hoursAgo: 5),
               ranked("stale", topic: .world, publishers: 10, hoursAgo: 30)]
        let plan = RushPlanner().plan(ranked: feed, budgetSeconds: 60, now: refNow)
        #expect(plan.mode == .ultra)
        #expect(plan.estimatedSeconds <= 60)
        #expect(plan.stories.contains { $0.story.id == "crash" })
        #expect(!plan.stories.contains { $0.story.id == "stale" }, "outside the 24 h window")
        let five = RushPlanner().plan(ranked: feed, budgetSeconds: 300, now: refNow)
        #expect(five.mode == .standard && five.stories.count > plan.stories.count)
    }

    @Test func timelineCollapsesDuplicatesAndFlagsNewFigures() {
        let arts = [
            article("t1", "Passenger plane crashes near airport, emergency services at scene", publisher: "p1", hoursAgo: 6),
            article("t2", "Passenger plane crashes near airport, emergency services at scene", publisher: "p2", hoursAgo: 5.9),
            article("t3", "Officials say 62 people were on board crashed plane", publisher: "p3", hoursAgo: 4),
            article("t4", "Black box recovered as investigators begin inquiry into crash", publisher: "p1", hoursAgo: 2),
        ]
        let tl = TimelineBuilder.build(arts)
        #expect(tl.count == 3)
        #expect(tl[0].alsoReportedBy == ["p2"])
        #expect(tl[1].newFigures == ["62"])
        #expect(tl[1].claim == .confirmed, "attributed to officials")
        #expect(tl.allSatisfy { $0.isMilestone })
        #expect(tl.map(\.time) == tl.map(\.time).sorted())
    }

    @Test func claimCues() {
        #expect(ClaimCueTagger.kind(of: "Unverified video appears to show explosion") == .unverified)
        #expect(ClaimCueTagger.kind(of: "Executive allegedly hid losses") == .allegation)
        #expect(ClaimCueTagger.kind(of: "Plane crashes near airport") == .developing, "unattributed is not confirmed")
        #expect(ClaimCueTagger.kind(of: "Police said the road is closed") == .confirmed)
    }

    @Test func tickerLinkingNeedsContext() {
        let linker = TickerLinker(instruments: [
            Instrument(symbol: "AAPL", name: "Apple", aliases: ["Apple Inc"], exchange: "NASDAQ"),
            Instrument(symbol: "RELIANCE.NS", name: "Reliance Industries", exchange: "NSE"),
        ])
        #expect(linker.link("Apple shares rise after record iPhone sales").map(\.symbol) == ["AAPL"])
        #expect(linker.link("Apple harvest hit by early frost in Kashmir").isEmpty)
        #expect(linker.link("Reliance Industries to demerge retail arm").map(\.symbol) == ["RELIANCE.NS"])
        #expect(linker.link("Traders pile into $AAPL ahead of results").map(\.symbol) == ["AAPL"])
    }
}

@Suite struct ReadingStyleTests {
    @Test func learnsSkimmingPerDaypart() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        var m = ReadingStyleModel()
        let morning = ISO8601DateFormatter().date(from: "2026-12-01T07:30:00Z")!
        let evening = ISO8601DateFormatter().date(from: "2026-12-01T20:30:00Z")!
        #expect(m.suggestedMode(at: morning, calendar: cal) == .standard, "no change before enough samples")
        for _ in 0..<25 { m.record(dwellSeconds: 4, expanded: false, at: morning, calendar: cal) }
        for _ in 0..<25 { m.record(dwellSeconds: 40, expanded: true, at: evening, calendar: cal) }
        #expect(m.suggestedMode(at: morning, calendar: cal) == .ultra)
        #expect(m.suggestedMode(at: evening, calendar: cal) == .detailed)
    }
}

// MARK: - New master spec: AI modes, Evidence Mode, What Changed, Catch Me Up, Connect the Dots, News DNA, tools

@Suite struct AIModeTests {
    let router = AIRouter()
    let caps = DeviceCapabilities(onDeviceModel: .available, onDeviceModelLanguages: ["en"], privateCloudComputeAvailable: true)

    @Test func disabledNeverGenerates() {
        #expect(router.route(.summarize(mode: .standard, language: "en", estimatedTokens: 500, interactive: true), caps: caps, mode: .disabled) == .extractive)
        if case .unavailable = router.route(.companionAnswer(language: "en", estimatedTokens: 300), caps: caps, mode: .disabled) {} else { Issue.record("companion must be off") }
        #expect(router.route(.embed(language: "en"), caps: caps, mode: .disabled) == .lexical)
    }

    @Test func minimalKeepsCardsExtractiveButAnswersOnRequest() {
        #expect(router.route(.summarize(mode: .standard, language: "en", estimatedTokens: 500, interactive: false), caps: caps, mode: .minimal) == .extractive)
        #expect(router.route(.summarize(mode: .detailed, language: "en", estimatedTokens: 500, interactive: true), caps: caps, mode: .minimal) == .onDeviceModel)
    }

    @Test func fullyLocalBlocksPCCEnhancedAllowsIt() {
        var c = caps; c.userAllowsPrivateCloudCompute = true
        let big = AITask.companionAnswer(language: "en", estimatedTokens: 20_000)
        #expect(router.route(big, caps: c, mode: .fullyLocal) != .privateCloudCompute)
        #expect(router.route(big, caps: caps, mode: .enhanced) == .privateCloudCompute)
    }

    @Test func lowPowerDefersBackground() {
        #expect(router.route(.backgroundEnrichment(language: "en"), caps: caps, mode: .lowPower) == .defer_)
        #expect(router.route(.summarize(mode: .standard, language: "en", estimatedTokens: 500, interactive: false), caps: caps, mode: .lowPower) == .extractive)
    }
}

@Suite struct EvidenceTests {
    let t0 = refNow
    var sources: [EvidenceSource] {
        [EvidenceSource(articleID: "a1", publisherID: "p1", publishedAt: t0, text: "The central bank raised its cash rate to 4.10 per cent on Tuesday. Officials said inflation remained too high, and the governor warned households that further moves were possible this year as wages and rents kept climbing.", isOfficialSource: true),
         EvidenceSource(articleID: "a2", publisherID: "p2", publishedAt: t0.addingTimeInterval(600), text: "SYDNEY (Reuters) - The central bank raised its cash rate to 4.10 per cent on Tuesday, citing high inflation."),
         EvidenceSource(articleID: "a3", publisherID: "p3", publishedAt: t0.addingTimeInterval(900), text: "SYDNEY (Reuters) - The central bank raised its cash rate to 4.10 per cent on Tuesday, citing stubborn inflation.")]
    }

    @Test func supportedClaimCountsIndependentSourcesNotWireCopies() {
        let r = EvidenceEngine.analyse("The central bank raised its cash rate to 4.10 per cent on Tuesday.", sources: sources, strict: true)
        let rec = try! #require(r.records.first)
        #expect(rec.status == .supported)
        #expect(rec.supports.count == 3)
        #expect(rec.independentSourceCount == 2, "two Reuters copies count once")
        #expect(rec.kind == .official)
        #expect(rec.firstReportedAt == t0)
        #expect(r.passes)
    }

    @Test func negationFlipIsCaught() {
        let r = EvidenceEngine.analyse("The central bank did not raise its cash rate on Tuesday.", sources: sources, strict: false)
        #expect(r.records.first?.status == .unsupported)
        #expect(!r.passes)
    }

    @Test func wrongDayAndNumberAreCaught() {
        let r = EvidenceEngine.analyse("The central bank raised its cash rate to 4.25 per cent on Wednesday.", sources: sources, strict: false)
        let issues = r.records.first?.issues ?? []
        #expect(issues.contains(.numberNotInSupport("4.25")))
        #expect(issues.contains(.dateNotInSupport("wednesday")))
        #expect(!r.passes)
    }

    @Test func strictTopicsDetected() {
        #expect(EvidenceEngine.requiresStrictValidation(topics: [.sport], text: "Police arrested two men after the match"))
        #expect(!EvidenceEngine.requiresStrictValidation(topics: [.culture], text: "A new museum opens in Lisbon"))
    }
}

@Suite struct WhatChangedAndCatchUpTests {
    @Test func deltaShowsOnlyNewDevelopments() {
        let a1 = article("w1", "Passenger plane crashes near airport", publisher: "p1", hoursAgo: 6)
        let a2 = article("w2", "Officials confirm 62 people were on board the crashed plane", publisher: "p2", hoursAgo: 2)
        var story = Story(id: "s", articleIDs: ["w1"], publisherIDs: ["p1"], firstReportedAt: a1.publishedAt, lastUpdatedAt: a1.publishedAt,
                          topics: [.world], countryCodes: [], representativeTitle: a1.title, centroidSimhash: a1.simhash)
        let seen = SeenVersion(story: story, articles: [a1], at: refNow.addingTimeInterval(-5 * 3600))
        story.articleIDs.append("w2"); story.lastUpdatedAt = a2.publishedAt
        let d = WhatChanged.delta(story: story, articles: [a1, a2], seen: seen)
        #expect(d.newArticles.map(\.id) == ["w2"])
        #expect(d.newFigures == ["62"])
        #expect(d.hasMeaningfulChange)
    }

    @Test func catchUpSkipsReadUnchangedStories() {
        let a = article("r1", "Budget passes parliament", publisher: "p1", hoursAgo: 3)
        let story = Story(id: "read", articleIDs: ["r1"], publisherIDs: ["p1"], firstReportedAt: a.publishedAt, lastUpdatedAt: a.publishedAt,
                          topics: [.politics], countryCodes: [], representativeTitle: a.title, centroidSimhash: a.simhash)
        let b = article("n1", "Wildfire forces evacuations in the north", publisher: "p2", hoursAgo: 2)
        let other = Story(id: "new", articleIDs: ["n1"], publisherIDs: ["p2"], firstReportedAt: b.publishedAt, lastUpdatedAt: b.publishedAt,
                          topics: [.climate], countryCodes: [], representativeTitle: b.title, centroidSimhash: b.simhash)
        let ranked = [story, other].map { RankedStory(story: $0, score: 1, explanation: .init(reasons: [])) }
        let seen = ["read": SeenVersion(story: story, articles: [a], at: refNow.addingTimeInterval(-3600))]
        let brief = CatchUpPlanner().plan(CatchUpRequest(since: .lastSession(refNow.addingTimeInterval(-12 * 3600)), budgetSeconds: 120),
                                          ranked: ranked, articles: ["r1": a, "n1": b], seen: seen, now: refNow)
        #expect(brief.items.map(\.ranked.story.id) == ["new"])
        #expect(brief.latestSourceAt == b.publishedAt)
    }
}

@Suite struct ContextGraphTests {
    @Test func documentedCoMentionsNeedTwoStories() {
        var g = ContextGraph()
        let ex = CapitalisedPhraseExtractor()
        func s(_ id: String) -> Story {
            Story(id: id, articleIDs: [], publisherIDs: [], firstReportedAt: refNow, lastUpdatedAt: refNow, topics: [], countryCodes: [],
                  representativeTitle: id, centroidSimhash: 0)
        }
        g.add(story: s("s1"), texts: ["Rates rose after Michele Bullock spoke at the Reserve Bank."], extractor: ex)
        g.add(story: s("s2"), texts: ["Housing prices fell, the Reserve Bank said, as Michele Bullock warned on inflation."], extractor: ex)
        g.add(story: s("s3"), texts: ["Fans cheered as the Matildas won in Perth."], extractor: ex)
        let rel = g.related(to: "Reserve Bank")
        #expect(rel.contains { $0.name.contains("Bullock") && $0.edge.storyIDs == ["s1", "s2"] })
        #expect(rel.allSatisfy { !$0.name.contains("Matildas") })
        #expect(rel.first?.edge.label == "Mentioned together in 2 stories")
        #expect(g.relatedStories(to: "s1").map(\.storyID) == ["s2"])
    }
}

@Suite struct NewsDNATests {
    @Test func dialsChangeWeightsAndOrder() {
        var dna = NewsDNA(name: "Test")
        dna.importanceVsPersonal = 1
        let w = dna.weights()
        #expect(abs(w.importance + w.affinity + w.freshness + w.local - 1) < 1e-9)
        #expect(w.importance > w.affinity)
        dna.topicDial = ["entertainment": -1, "science": 1]
        let mk = { (id: String, t: Topic) in RankedStory(story: Story(id: id, articleIDs: [], publisherIDs: [], firstReportedAt: refNow,
                         lastUpdatedAt: refNow, topics: [t], countryCodes: [], representativeTitle: id, centroidSimhash: 0), score: 1, explanation: .init(reasons: [])) }
        let out = dna.adjust([mk("e", .entertainment), mk("s", .science)])
        #expect(out.map(\.story.id) == ["s", "e"])
        #expect(NewsDNA.presets.map(\.name).contains("Work"))
    }

    @Test func myWorldHidesEmptyModules() {
        let c = MyWorldContext(now: ISO8601DateFormatter().date(from: "2026-12-01T08:00:00Z")!, importantStoryCount: 5, overnightChanges: 2)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let mods = MyWorldPlanner.modules(layout: MyWorldLayout(), context: c, calendar: cal)
        #expect(mods.contains(.whatChangedOvernight))
        #expect(!mods.contains(.followedStories), "no followed updates: module hidden, no filler")
        #expect(!mods.contains(.listen))
        #expect(MyWorldPlanner.greeting(at: c.now, calendar: cal) == "Good morning")
    }
}

@Suite struct AppToolTests {
    let policy = ActionPolicy()

    @Test func untrustedContentCannotAct() {
        #expect(policy.validate([.refreshNews], origin: .untrustedContent, knownStoryIDs: []) == .failure(.notAllowedFromUntrustedContext))
    }

    @Test func validatesArgumentsAndStories() {
        #expect(policy.validate([.openStory(id: "ghost")], origin: .userRequest, knownStoryIDs: ["s1"]) == .failure(.unknownStory("ghost")))
        #expect(policy.validate([.adjustTopic("entertainment", delta: -3)], origin: .userRequest, knownStoryIDs: []) == .failure(.invalidArgument("delta -3.0")))
        #expect(policy.validate([.translateStory(id: "s1", language: "xx")], origin: .userRequest, knownStoryIDs: ["s1"]) == .failure(.invalidArgument("language xx")))
        #expect(policy.validate(Array(repeating: .refreshNews, count: 7), origin: .userRequest, knownStoryIDs: []) == .failure(.tooManyActions(limit: 6)))
    }

    @Test func compoundRequestPartitionsByRisk() {
        // "Make the text slightly larger, less entertainment, and a 5-minute AU+IN briefing every morning"
        let actions: [AppAction] = [.adjustTextSize(steps: 1), .adjustTopic("entertainment", delta: -0.4),
                                    .generateBriefing(minutes: 5, countries: ["AU", "IN"], schedule: BriefingSchedule(hour: 7, minute: 0))]
        guard case .success(let ok) = policy.validate(actions, origin: .userRequest, knownStoryIDs: []) else { Issue.record("should validate"); return }
        let (now, confirm) = policy.partition(ok)
        #expect(now.count == 2)
        #expect(confirm.count == 1, "scheduled briefing needs confirmation")
        #expect(policy.risk(of: .deleteReadingHistory) == .confirmDestructive)
    }
}
