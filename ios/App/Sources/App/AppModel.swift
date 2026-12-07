import Foundation
import Observation
import LumenCore

/// The app's single source of truth. Everything runs on the phone:
/// fetch permitted feeds -> parse -> build articles -> cluster into stories -> rank locally ->
/// summarise lazily (on-device model if available, extractive otherwise, always fact-guarded).
@MainActor @Observable
final class AppModel {
    enum Phase: Equatable { case launching, ready, refreshing, offline }

    private(set) var phase: Phase = .launching
    private(set) var articles: [String: Article] = [:]
    private(set) var stories: [Story] = []
    private(set) var ranked: [RankedStory] = []
    private(set) var summaries: [String: StorySummary] = [:]
    private(set) var publishers: [String: Publisher] = [:]
    private(set) var lastRefresh: Date?
    private(set) var lastRefreshErrors: [String] = []
    var library = LocalStore.Library()

    let store = LocalStore()
    private var fetcher = FeedFetcher()
    private var clusterer = StoryClusterer(embedder: NLSentenceEmbedder())
    private let builder = ArticleBuilder(languageDetector: NLLanguageDetector())
    private var ranker: FeedRanker { FeedRanker(weights: library.dna.weights()) }
    private let router = AIRouter()
    private let probe = CapabilityProbe()
    private var catalogue: [FeedSource] = []
    var allowPrivateCloudCompute = false

    #if DEBUG
    let isReleaseBuild = false
    #else
    let isReleaseBuild = true
    #endif

    // MARK: Launch: cached-first, never blocks on the network

    func launch() async {
        loadCatalogue()
        let snapshot = await store.loadSnapshot()
        library = await store.loadLibrary()
        articles = Dictionary(snapshot.articles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        stories = snapshot.stories
        summaries = snapshot.summaries
        fetcher = FeedFetcher(health: snapshot.feedHealth)
        clusterer = StoryClusterer(embedder: NLSentenceEmbedder(), existing: snapshot.stories)
        rerank()
        phase = .ready
        await refresh()
    }

    private func loadCatalogue() {
        guard let url = Bundle.main.url(forResource: "feed_catalogue", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(FeedCatalogue.self, from: data) else { return }
        catalogue = decoded.feeds
        publishers = Dictionary(decoded.publishers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    var activeFeeds: [FeedSource] {
        (catalogue + library.userFeeds).filter { $0.isFetchable(releaseBuild: isReleaseBuild) }
    }

    // MARK: Refresh

    func refresh() async {
        guard phase != .refreshing else { return }
        phase = .refreshing
        let caps = probe.snapshot(userAllowsPCC: allowPrivateCloudCompute)
        guard caps.networkAvailable else { phase = .offline; return }

        let now = Date()
        let results = await fetcher.fetchAll(activeFeeds, lowData: caps.networkExpensive)
        var fresh: [Article] = []
        var errors: [String] = []
        for (feed, outcome) in results {
            switch outcome {
            case .updated(let parsed):
                fresh += builder.build(entries: parsed.entries, feed: feed, feedLanguage: parsed.language, now: now)
            case .failed(let why): errors.append("\(feed.id): \(why)")
            case .notModified, .skipped: break
            }
        }
        for a in fresh where articles[a.id] == nil { articles[a.id] = a }
        clusterer.add(fresh)
        clusterer.prune(olderThan: now.addingTimeInterval(-72 * 3600))
        stories = clusterer.stories
        let live = Set(stories.flatMap(\.articleIDs))
        articles = articles.filter { live.contains($0.key) }
        lastRefresh = now
        lastRefreshErrors = errors
        rerank()
        phase = .ready
        await persist()
    }

    func rerank() {
        let raw = ranker.rank(stories, profile: library.profile, prefs: library.dna.preferences(base: library.prefs),
                              seen: library.seenStoryIDs, now: Date())
        ranked = library.dna.adjust(raw)
    }

    // MARK: Feeds per tab

    func feed(for tab: HomeTab) -> [RankedStory] {
        switch tab {
        case .forYou: return ranked
        case .top: return ranked.sorted { FeedRanker.importance($0.story) > FeedRanker.importance($1.story) }
        case .latest: return ranked.sorted { $0.story.lastUpdatedAt > $1.story.lastUpdatedAt }
        case .local: return ranked.filter { !Set($0.story.countryCodes).isDisjoint(with: library.prefs.homeCountries) }
        case .finance: return ranked.filter { $0.story.topics.contains(.business) || $0.story.topics.contains(.economy) }
        case .topic(let t): return ranked.filter { $0.story.topics.contains(t) }
        }
    }

    func articles(of story: Story) -> [Article] { story.articleIDs.compactMap { articles[$0] } }

    func publisherName(_ id: String) -> String { publishers[id]?.name ?? id }

    // MARK: Summaries (lazy, cached, fact-guarded)

    func summary(for story: Story, mode: SummaryMode, language: String = "en") async -> StorySummary {
        let key = "\(story.id)|\(mode.rawValue)|\(language)"
        if let s = summaries[key] { return s }
        let arts = articles(of: story)
        let feedsByID = Dictionary(activeFeeds.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Only articles whose source permits AI processing may be summarised.
        let permitted = arts.filter { feedsByID[$0.feedID]?.permissions.aiProcessing == true }
        let input = SummaryInput(storyID: story.id, sources: permitted.prefix(6).map {
            SummaryInput.Source(articleID: $0.id, publisherName: publisherName($0.publisherID), title: $0.title,
                  text: $0.excerpt ?? "", publishedAt: $0.publishedAt)
        }, targetLanguage: language)

        guard !input.sources.isEmpty else {
            // Headline-only sources: show the publisher's headline, no generated text.
            let a = arts.first(where: { $0.imageURL != nil }) ?? arts.first
            return StorySummary(storyID: story.id, mode: mode, languageCode: language, headline: a?.title ?? story.representativeTitle,
                                body: "", engine: .publisherText, sourceArticleIDs: a.map { [$0.id] } ?? [],
                                generatedAt: Date(), factCheck: FactCheckReport())
        }

        let caps = probe.snapshot(userAllowsPCC: allowPrivateCloudCompute)
        let tokens = input.sources.reduce(0) { $0 + ($1.title.count + $1.text.count) / 4 } + 400
        var chain: [any Summarizing] = []
        switch router.route(.summarize(mode: mode, language: language, estimatedTokens: tokens, interactive: true), caps: caps, mode: library.aiMode) {
        case .onDeviceModel:
            #if canImport(FoundationModels)
            chain.append(FoundationModelsSummarizer())
            #endif
        default: break
        }
        var result = await SummaryPipeline(chain: chain).run(input, mode: mode)
        // Evidence gate: every sentence must be supported by permitted sources (fully, for consequential stories).
        if result.isAIGenerated, !evidence(for: story, text: result.body).passes {
            result = await SummaryPipeline(chain: []).run(input, mode: mode)   // extractive fallback
        }
        summaries[key] = result
        return result
    }

    // MARK: Evidence Mode, What Changed?, Catch Me Up

    func evidence(for story: Story, text: String) -> EvidenceReport {
        let feedsByID = Dictionary(activeFeeds.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sources = articles(of: story).map { a in
            EvidenceSource(articleID: a.id, publisherID: a.publisherID, publishedAt: a.publishedAt, text: a.analysableText,
                           simhash: a.simhash, isOfficialSource: publishers[a.publisherID]?.isOfficialSource ?? false,
                           excerptDisplayAllowed: feedsByID[a.feedID]?.permissions.displayExcerpt ?? false)
        }
        let strict = EvidenceEngine.requiresStrictValidation(topics: story.topics, text: story.representativeTitle)
        return EvidenceEngine.analyse(text, sources: sources, strict: strict)
    }

    func markSeen(_ story: Story) {
        library.seen[story.id] = SeenVersion(story: story, articles: articles(of: story), at: Date())
        Task { await store.saveLibrary(library) }
    }

    func whatChanged(_ story: Story) -> StoryDelta? {
        guard let seen = library.seen[story.id] else { return nil }
        let d = WhatChanged.delta(story: story, articles: articles(of: story), seen: seen)
        return d.newArticles.isEmpty ? nil : d
    }

    func catchUp(_ request: CatchUpRequest) -> CatchUpBriefing {
        CatchUpPlanner().plan(request, ranked: ranked, articles: articles, seen: library.seen, now: Date())
    }

    var capabilities: DeviceCapabilities { probe.snapshot(userAllowsPCC: allowPrivateCloudCompute) }

    // MARK: Library actions

    func record(_ signal: InteractionSignal, for story: Story) {
        library.profile.record(signal, story: story)
        library.seenStoryIDs.insert(story.id)
        if case .read(let s) = signal { library.readingStyle.record(dwellSeconds: s, expanded: false, at: Date()) }
        Task { await store.saveLibrary(library) }
    }

    func isBookmarked(_ story: Story) -> Bool { library.bookmarks.contains { $0.storyID == story.id } }

    func toggleBookmark(_ story: Story) {
        if let i = library.bookmarks.firstIndex(where: { $0.storyID == story.id }) {
            library.bookmarks.remove(at: i)
        } else if let a = articles(of: story).first {
            library.bookmarks.insert(.init(storyID: story.id, headline: story.representativeTitle, url: a.url, savedAt: Date()), at: 0)
            record(.bookmarked, for: story)
        }
        Task { await store.saveLibrary(library) }
    }

    func addToReadLater(_ story: Story) {
        guard !library.readLater.contains(story.id) else { return }
        library.readLater.append(story.id)
        Task { await store.saveLibrary(library) }
    }

    func completeOnboarding(topics: Set<Topic>, countries: [String]) {
        library.prefs.followedTopics = Set(topics.map(\.rawValue))
        library.prefs.homeCountries = countries
        library.onboarded = true
        rerank()
        Task { await store.saveLibrary(library) }
    }

    private func persist() async {
        var s = LocalStore.Snapshot()
        s.articles = Array(articles.values)
        s.stories = stories
        s.summaries = summaries
        s.feedHealth = await fetcher.health
        await store.saveSnapshot(s)
    }
}

struct FeedCatalogue: Codable {
    var version: Int
    var publishers: [Publisher]
    var feeds: [FeedSource]
}

enum HomeTab: Hashable, Identifiable {
    case forYou, top, latest, local, finance
    case topic(Topic)
    var id: String { title }
    var title: String {
        switch self {
        case .forYou: "For You"
        case .top: "Top"
        case .latest: "Latest"
        case .local: "Local"
        case .finance: "Finance"
        case .topic(let t): t.rawValue.capitalized
        }
    }
}
