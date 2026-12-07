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
    /// Honest freshness for the banner (offline, Wi-Fi login page, stale, partial).
    private(set) var freshness: FreshnessStatus = .fresh
    /// Set at launch by the crash-loop guard; switches features off for this session only.
    private(set) var recovery: RecoveryLevel = .normal
    /// Opens after repeated model failures so a broken model can't drain the battery.
    private(set) var modelBreaker = CircuitBreaker(failureThreshold: 3, cooldown: 600)
    private(set) var feedHealth: [String: SourceHealth] = [:]
    /// Stories that arrived in the latest refresh while older ones were already on screen.
    private(set) var newStoryIDs: Set<String> = []
    var library = LocalStore.Library()
    @ObservationIgnored private var libraryGeneration = 0
    @ObservationIgnored private var inFlightSummaries: [String: Task<StorySummary, Never>] = [:]
    private var lastSuccessfulRefresh: Date?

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

    // MARK: Launch: crash-loop guarded, cached-first, never blocks on the network

    @ObservationIgnored private var launched = false

    /// Foreground launch from the UI.
    func launch() async {
        // .task can fire again when the scene is recreated; bootstrap runs once, refresh is cheap
        // (conditional GETs) and coalesced.
        if !launched { await bootstrap(foreground: true) }
        await refresh()
    }

    /// Loads local state. Background launches (BGAppRefresh with no UI) don't count towards
    /// crash-loop detection, because iOS may suspend them at any moment.
    private func bootstrap(foreground: Bool) async {
        guard !launched else { return }
        launched = true
        if TestMode.isOn {
            // UI tests: fixture outlets, a fresh library, nothing read from disk.
            let fx = TestMode.catalogue()
            catalogue = fx.feeds
            publishers = Dictionary(fx.publishers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            library = TestMode.library()
            rerank()
            phase = .ready
            return
        }
        if foreground {
            // Written to disk *before* any risky work, so a crash below is detected next launch.
            recovery = LaunchRecorder.begin()
            if recovery >= .resetCaches { await store.quarantineCaches() }
            if let msg = recovery.userMessage { await store.record(.warning, "recovery", msg) }
        }

        loadCatalogue()
        library = await store.loadLibrary()
        if recovery < .safeMode {
            let snapshot = await store.loadSnapshot()
            let liveIDs = Set(snapshot.stories.flatMap(\.articleIDs))
            articles = Dictionary(snapshot.articles.filter { liveIDs.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            stories = snapshot.stories
            summaries = RetentionPolicy.prune(summaries: snapshot.summaries, liveStoryIDs: Set(snapshot.stories.map(\.id)))
            feedHealth = snapshot.feedHealth
            fetcher = FeedFetcher(health: snapshot.feedHealth)
            clusterer = StoryClusterer(embedder: NLSentenceEmbedder(), existing: snapshot.stories)
            if !snapshot.stories.isEmpty { lastSuccessfulRefresh = snapshot.savedAt; lastRefresh = snapshot.savedAt }
        }
        rerank()
        phase = .ready
        probe.warmUp()
        probe.onReconnect = { [weak self] in
            guard let self, self.phase == .offline || self.freshness != .fresh else { return }
            Task { await self.refresh() }
        }
        if foreground { scheduleStableMark() }
    }

    /// The launch counts as clean once the app has been usable for 6 seconds.
    private func scheduleStableMark() {
        Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            LaunchRecorder.markStable()
        }
    }

    /// The AI mode actually in force: the user's choice, unless recovery has switched AI off.
    var effectiveAIMode: AIMode { recovery >= .reducedAI ? .disabled : library.aiMode }

    /// Settings > Diagnostics > "Leave safe mode".
    func leaveSafeMode() {
        recovery = .normal
        LaunchRecorder.markStable()
        Task { await refresh(userInitiated: true) }
    }

    private func loadCatalogue() {
        guard let url = Bundle.main.url(forResource: "feed_catalogue", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(FeedCatalogue.self, from: data) else { return }
        catalogue = decoded.feeds
        publishers = Dictionary(decoded.publishers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    var activeFeeds: [FeedSource] {
        // User-added feeds are re-validated on every use (https, no local-network hosts).
        let user = library.userFeeds.filter {
            if case .success = LinkSafety.validateUserFeed($0.url.absoluteString) { return true }
            return false
        }
        return (catalogue + user).filter { $0.isFetchable(releaseBuild: isReleaseBuild) && !library.disabledFeedIDs.contains($0.id) }
    }

    // MARK: Sources (Settings > News sources)

    /// Built-in sources that are on by default, whether or not the user switched them off.
    var builtInSources: [FeedSource] { catalogue.filter { $0.isFetchable(releaseBuild: isReleaseBuild) } }

    /// Big outlets whose terms only allow personal use: one tap adds them as the user's own feed,
    /// which is what lets their photos and summaries show (the user chose to add them).
    var suggestedOutlets: [FeedSource] {
        let added = Set(library.userFeeds.map(\.url))
        return catalogue.filter { $0.licence == .userAddOnly && !added.contains($0.url) }
    }

    /// Adds many outlets at once (onboarding preset, "Add all") with one save and one refresh.
    func addOutlets(_ feeds: [FeedSource]) {
        let existing = Set(library.userFeeds.map(\.url))
        var added = 0
        for feed in feeds where !existing.contains(feed.url) {
            library.userFeeds.append(Self.asUserFeed(feed))
            added += 1
        }
        guard added > 0 else { return }
        saveLibrary()
        Task { await refresh(userInitiated: true) }
    }

    /// Popular outlets for the chosen countries, plus a few international ones, for one-tap setup.
    func presetOutlets(countries: [String], topics: Set<Topic>, limitPerCountry: Int = 6) -> [FeedSource] {
        let pool = suggestedOutlets
        var picked: [FeedSource] = []
        var seenPublishers = Set<String>()
        func take(_ candidates: [FeedSource], max n: Int) {
            var count = 0
            // General news first, then the user's topics, one feed per outlet.
            let ordered = candidates.sorted { a, b in
                let ra = a.topicHint == nil ? 0 : (topics.contains(a.topicHint!) ? 1 : 2)
                let rb = b.topicHint == nil ? 0 : (topics.contains(b.topicHint!) ? 1 : 2)
                return ra < rb
            }
            for f in ordered where count < n && !seenPublishers.contains(f.publisherID) {
                if let t = f.topicHint, !topics.contains(t), t != .world { continue }
                picked.append(f); seenPublishers.insert(f.publisherID); count += 1
            }
        }
        for c in countries.prefix(3) { take(pool.filter { $0.countryCode == c }, max: limitPerCountry) }
        let international = ["aljazeera", "france24", "euronews", "bbc", "guardian"]
        take(pool.filter { f in international.contains { f.publisherID.hasPrefix($0) } }, max: 2)
        return picked
    }

    private static func asUserFeed(_ feed: FeedSource) -> FeedSource {
        var f = feed
        f.id = "user-" + feed.id
        f.origin = .userAdded
        f.permissions = .userAdded
        return f
    }

    func addSuggested(_ feed: FeedSource) {
        library.userFeeds.append(Self.asUserFeed(feed))
        saveLibrary()
        Task { await refresh(userInitiated: true) }
    }

    /// Adds any RSS/Atom link. Checks it's safe, fetches it once, and confirms it really is a feed.
    func addFeed(link: String) async -> String? {
        let url: URL
        switch LinkSafety.validateUserFeed(link) {
        case .failure(let problem): return problem.message
        case .success(let u): url = u
        }
        if library.userFeeds.contains(where: { $0.url == url }) { return "You've already added this feed." }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Lumen/0.1 (iOS feed reader)", forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: req) else { return "Couldn't reach that address. Check the link and your connection." }
        let (data, response) = result
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false, data.count < 3 << 20 else {
            return "That site didn't return a feed."
        }
        guard let parsed = try? FeedParser.parse(data), !parsed.entries.isEmpty else {
            return "That link is a web page, not a news feed. Look for an RSS link on the site."
        }
        var host = url.host ?? "feed"
        for prefix in ["www.", "feeds.", "rss.", "feed."] where host.hasPrefix(prefix) { host.removeFirst(prefix.count) }
        let publisherID = "user-" + host
        if publishers[publisherID] == nil, let homepage = URL(string: "https://\(host)") {
            publishers[publisherID] = Publisher(id: publisherID, name: parsed.title ?? host, homepage: homepage)
        }
        library.userFeeds.append(FeedSource(id: "user-\(host)-\(abs(url.absoluteString.hashValue % 100_000))", publisherID: publisherID,
                                            url: url, kind: .rss, licence: .userAddOnly, permissions: .userAdded,
                                            origin: .userAdded, attribution: parsed.title ?? host))
        library.userFeedNames[publisherID] = parsed.title ?? host
        saveLibrary()
        await refresh(userInitiated: true)
        return nil
    }

    func removeUserFeed(_ feed: FeedSource) {
        library.userFeeds.removeAll { $0.id == feed.id }
        saveLibrary()
        rerank()
    }

    func setSource(_ feed: FeedSource, enabled: Bool) {
        if enabled { library.disabledFeedIDs.remove(feed.id) } else { library.disabledFeedIDs.insert(feed.id) }
        saveLibrary()
        if enabled { Task { await refresh(userInitiated: true) } }
    }

    // MARK: Refresh

    /// - Parameters:
    ///   - userInitiated: pull-to-refresh; may retry feeds in short backoff.
    ///   - background: BGAppRefresh; shorter timeouts, hard time budget.
    ///   - budget: seconds after which no new fetches start (iOS gives background refresh ~30 s).
    func refresh(userInitiated: Bool = false, background: Bool = false, budget: TimeInterval = 45) async {
        if !launched { await bootstrap(foreground: false) }
        guard phase != .refreshing, phase != .launching else { return }   // another caller is mid-launch
        let previous = phase
        phase = .refreshing
        defer { if phase == .refreshing { phase = previous == .offline ? .offline : .ready } }   // never stuck spinning

        let caps = probe.snapshot(userAllowsPCC: allowPrivateCloudCompute)
        guard caps.networkAvailable || TestMode.isOn else {
            phase = .offline
            freshness = .offline(since: lastSuccessfulRefresh)
            return
        }

        let now = Date()
        let feeds = activeFeeds
        let perf = Perf.begin("refresh")
        defer { Perf.end(perf) }
        let results = TestMode.isOn
            ? TestMode.fetch(feeds, now: now)
            : await fetcher.fetchAll(feeds, userInitiated: userInitiated, background: background,
                                     deadline: now.addingTimeInterval(budget))
        var fresh: [Article] = []
        var errors: [String] = []
        var failures: [FetchFailure] = []
        var attempted = 0
        var anySuccess = false
        for (feed, outcome) in results {
            switch outcome {
            case .updated(let parsed):
                attempted += 1; anySuccess = true
                fresh += builder.build(entries: parsed.entries, feed: feed, feedLanguage: parsed.language, now: now)
            case .notModified:
                attempted += 1; anySuccess = true
            case .failed(let why):
                attempted += 1
                failures.append(why)
                errors.append("\(feed.id): \(why.label)")
            case .skipped:
                break
            }
        }
        feedHealth = await fetcher.health
        if Task.isCancelled { await persist(); return }   // background time ran out: keep what we have

        // Clustering (NLEmbedding vectors) is the heaviest step: run it off the main thread so the
        // UI never freezes and the launch watchdog can never kill the app for a slow refresh.
        do {
            let base = clusterer
            let newArticles = fresh.filter { articles[$0.id] == nil }
            let cutoff = now.addingTimeInterval(-72 * 3600)
            let updated = await Task.detached(priority: .userInitiated) { () -> StoryClusterer in
                let p = Perf.begin("cluster")
                defer { Perf.end(p) }
                var c = base
                c.add(newArticles)
                c.prune(olderThan: cutoff)
                return c
            }.value
            for a in newArticles { articles[a.id] = a }
            clusterer = updated
            let before = Set(stories.map(\.id))
            stories = updated.stories
            if !before.isEmpty { newStoryIDs.formUnion(Set(stories.map(\.id)).subtracting(before)) }
            let live = Set(stories.flatMap(\.articleIDs))
            articles = articles.filter { live.contains($0.key) }
        }
        if anySuccess { lastSuccessfulRefresh = now; lastRefresh = now }
        lastRefreshErrors = errors
        freshness = FreshnessStatus.evaluate(lastSuccess: lastSuccessfulRefresh, now: now, networkAvailable: true,
                                             failures: failures, attempted: attempted)
        if case .captivePortal = freshness { await store.record(.warning, "network", "Wi-Fi login page detected; no feeds penalised") }
        else if !errors.isEmpty { await store.record(.warning, "feeds", "\(errors.count) of \(attempted) feeds failed: " + errors.prefix(5).joined(separator: "; ")) }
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

    /// Breef-style feeds along the top of the Feed tab.
    var lenses: [FeedLens] {
        FeedLens.strip(followedTopics: library.prefs.followedTopics, hasCountry: !library.prefs.homeCountries.isEmpty)
    }

    func feed(_ lens: FeedLens) -> [RankedStory] {
        let arts = articles
        return FeedLens.apply(lens, to: ranked, prefs: library.prefs, profile: library.profile, city: library.settings.city) { story in
            story.articleIDs.compactMap { arts[$0] }.map { $0.title + " " + ($0.excerpt ?? "") }.joined(separator: " ")
        }
    }

    var financeStories: [RankedStory] {
        ranked.filter { $0.story.topics.contains(.business) || $0.story.topics.contains(.economy) }
    }

    func search(_ query: String) -> [RankedStory] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard q.count >= 2 else { return [] }
        let words = q.split(separator: " ").map(String.init)
        return ranked.filter { r in
            let text = (r.story.representativeTitle + " " + articles(of: r.story).map { $0.title + " " + ($0.excerpt ?? "") }.joined(separator: " ")).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    func acknowledgeNewStories() { newStoryIDs = [] }

    // MARK: Ask (conversation + app actions)

    /// The current Ask conversation. Kept here, not in a view, so it survives rotation, folding
    /// and switching tabs.
    var conversation = Conversation()
    var askTurns: [AskTurn] = []
    /// The real stage the current answer is at, shown while waiting.
    var askStage = "Understanding your question"

    /// Opening Ask from a story starts a conversation about it; opening the Ask tab continues the
    /// current one.
    func startConversation(about story: Story) {
        guard conversation.focusStoryID != story.id else { return }
        conversation = Conversation(focusStoryID: story.id)
        askTurns = []
    }

    func newConversation() {
        conversation = Conversation()
        askTurns = []
    }

    /// Runs one validated action. Only the user's own request reaches here (ActionPolicy checks
    /// origin); risky actions arrive only after the user tapped to confirm.
    func perform(_ action: AppAction) {
        switch action {
        case .adjustTopic(let t, let delta):
            library.profile.topic[t, default: 0] += delta * 10
            if delta < 0 { library.prefs.followedTopics.remove(t) }
        case .followTopic(let t): library.prefs.followedTopics.insert(t)
        case .unfollowTopic(let t): library.prefs.followedTopics.remove(t)
        case .setAppearance(let a): library.settings.appearance = ReaderSettings.Appearance(rawValue: a) ?? .system
        case .adjustTextSize(let steps):
            let order: [ReaderSettings.TextSize] = [.smaller, .system, .larger, .largest]
            let i = order.firstIndex(of: library.settings.textSize) ?? 1
            library.settings.textSize = order[max(0, min(order.count - 1, i + steps))]
        case .bookmark(let id): if let s = story(id: id), !isBookmarked(s) { toggleBookmark(s) }
        case .refreshNews: Task { await refresh(userInitiated: true) }
        case .deleteReadingHistory: clearReadingHistory()
        case .resetRecommendations: library.profile.reset()
        case .setReadingMode(let mode):
            switch mode {
            case .bullets: library.settings.length = .bullets
            case .simple: library.settings.length = .simple
            case .detailed: library.settings.length = .detailed
            case .ultra: library.settings.length = .short
            case .standard: library.settings.length = .standard
            }
        default: return
        }
        library.assistantAudit.append(ActionAuditEntry(at: Date(), action: action, confirmedByUser: ActionPolicy().risk(of: action) != .safe))
        rerank()
        saveLibrary()
    }

    // MARK: Summary quality check (Settings > Troubleshooting)

    struct SummaryCheckRow: Sendable, Identifiable {
        var id: String { storyID }
        let storyID: String, headline: String, engine: SummaryEngine, words: Int
        let passed: Bool, issues: [String], seconds: Double, outlets: Int, body: String
    }

    /// Writes fresh summaries for the top stories on this iPhone and grades them: did the model write
    /// it, did every number, name and quote trace back to a source, did it stay in length, how long it
    /// took. Used to tune the prompt against real articles without sending anything anywhere.
    func checkSummaries(limit: Int = 50, mode: SummaryMode = .standard, progress: @MainActor (Int, Int) -> Void) async -> [SummaryCheckRow] {
        let targets = Array(ranked.prefix(limit).map(\.story))
        var rows: [SummaryCheckRow] = []
        for (i, story) in targets.enumerated() {
            if Task.isCancelled { break }
            progress(i, targets.count)
            let key = "check|\(story.id)|\(mode.rawValue)|\(summaryLanguage)"
            let started = Date()
            let s = await makeSummary(for: story, mode: mode, language: summaryLanguage, key: key)
            summaries[key] = nil
            rows.append(SummaryCheckRow(storyID: story.id, headline: s.headline, engine: s.engine, words: s.wordCount,
                                        passed: s.factCheck.passed, issues: s.factCheck.issues.map { "\($0)" },
                                        seconds: Date().timeIntervalSince(started), outlets: story.publisherCount, body: s.body))
        }
        progress(targets.count, targets.count)
        return rows
    }

    /// Warms the next few cards: summaries (coalesced, so a card that appears mid-way just awaits the
    /// same work) and photos at card size. Bounded so a fast flick through 30 cards doesn't queue 30
    /// model calls: only the next 2 summaries and 3 photos, at low priority.
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    func prefetch(after id: String?, in items: [RankedStory]) {
        let start = id.flatMap { id in items.firstIndex { $0.story.id == id } }.map { $0 + 1 } ?? 0
        let next = Array(items.dropFirst(start).prefix(3).map(\.story))
        guard !next.isEmpty, recovery < .safeMode else { return }
        prefetchTask?.cancel()
        let mode = cardSummaryMode
        let photos = showPhotos ? next.compactMap { s in articles(of: s).first { $0.imageURL != nil }?.imageURL } : []
        prefetchTask = Task(priority: .utility) { [weak self] in
            for url in photos { if Task.isCancelled { return }; _ = await ImageLoader.shared.load(url, maxPixel: 1_300) }
            for s in next.prefix(2) {
                if Task.isCancelled { return }
                _ = await self?.summary(for: s, mode: mode)
            }
        }
    }

    func articles(of story: Story) -> [Article] { story.articleIDs.compactMap { articles[$0] } }

    func publisherName(_ id: String) -> String { publishers[id]?.name ?? library.userFeedNames[id] ?? id }

    // MARK: Reading settings applied

    /// Photos per the user's setting: always, Wi-Fi only (not on cellular or Low Data Mode), or never.
    var showPhotos: Bool {
        switch library.settings.photos {
        case .always: true
        case .never: false
        case .wifiOnly: !capabilities.networkExpensive
        }
    }

    /// The summary length for cards: the user's choice, or learned from their reading by time of day.
    var cardSummaryMode: SummaryMode { library.settings.summaryMode ?? library.readingStyle.suggestedMode(at: Date()) }

    var summaryLanguage: String {
        let chosen = library.settings.summaryLanguage
        return chosen.isEmpty ? String((Locale.preferredLanguages.first ?? "en").prefix(2)) : chosen
    }

    // MARK: Feedback with a reason (Breef model)

    func feedback(_ reason: FeedbackReason, on story: Story) {
        switch reason {
        case .notInterested:
            model_record(.hidTopic, story)
        case .seenIt:
            library.seenStoryIDs.insert(story.id)
        case .dontTrustSource:
            if let p = articles(of: story).first?.publisherID { library.prefs.mutedPublishers.insert(p) }
            model_record(.disliked, story)
        case .tooSensational, .wrongCountry:
            model_record(.disliked, story)
        case .tooUpsetting:
            library.prefs.hideSensitive = true
            model_record(.disliked, story)
        }
        saveLibrary()
        rerank()
    }

    private func model_record(_ s: InteractionSignal, _ story: Story) { record(s, for: story) }

    func isFollowing(_ story: Story) -> Bool { library.prefs.followedStoryIDs.contains(story.id) }

    func toggleFollow(_ story: Story) {
        if isFollowing(story) { library.prefs.followedStoryIDs.remove(story.id) }
        else { library.prefs.followedStoryIDs.insert(story.id); record(.liked, for: story) }
        saveLibrary()
    }

    func removeFromReadLater(_ id: String) {
        library.readLater.removeAll { $0 == id }
        saveLibrary()
    }

    func removeBookmark(_ id: String) {
        library.bookmarks.removeAll { $0.storyID == id }
        saveLibrary()
    }

    func story(id: String) -> Story? { stories.first { $0.id == id } }

    // MARK: Privacy & data

    /// Forget reading history and what was learned; keep bookmarks, sources and settings.
    func clearReadingHistory() {
        library.profile.reset()
        library.readingStyle = ReadingStyleModel()
        library.seenStoryIDs = []
        library.seen = [:]
        library.lastSessionAt = nil
        saveLibrary()
        rerank()
    }

    /// Everything Lumen keeps about you, as a readable JSON file you can save or share.
    func exportMyData() -> URL? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(library) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Lumen-my-data.json")
        return (try? data.write(to: url, options: .atomic)) != nil ? url : nil
    }

    // MARK: Summaries (lazy, cached, fact-guarded)

    func summary(for story: Story, mode: SummaryMode, language: String? = nil) async -> StorySummary {
        let language = language ?? summaryLanguage
        let key = "\(story.id)|\(mode.rawValue)|\(language)"
        if let s = summaries[key] { return s }
        // Coalesce: the card, the detail view and the widget asking at once trigger one generation.
        if let running = inFlightSummaries[key] { return await running.value }
        let task = Task { await self.makeSummary(for: story, mode: mode, language: language, key: key) }
        inFlightSummaries[key] = task
        let result = await task.value
        inFlightSummaries[key] = nil
        return result
    }

    private func makeSummary(for story: Story, mode: SummaryMode, language: String, key: String) async -> StorySummary {
        let perf = Perf.begin("summary")
        defer { Perf.end(perf) }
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
        let tokens = input.sources.reduce(0) { $0 + TokenBudget.estimate($1.title + ". " + $1.text) } + 400
        var chain: [any Summarizing] = []
        switch router.route(.summarize(mode: mode, language: language, estimatedTokens: tokens, interactive: true), caps: caps, mode: effectiveAIMode) {
        case .onDeviceModel where modelBreaker.allows():
            #if canImport(FoundationModels)
            chain.append(MonitoredSummarizer(FoundationModelsSummarizer()) { [weak self] failure, detail in
                Task { @MainActor in self?.modelOutcome(failure, detail: detail) }
            })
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

    /// The last reason a summary couldn't be written, in plain words (Settings > Smart summaries).
    private(set) var lastModelProblem: String?

    private func modelOutcome(_ failure: ModelFailureKind?, detail: String? = nil) {
        guard let failure else { modelBreaker.recordSuccess(); lastModelProblem = nil; return }
        lastModelProblem = Self.plainReason(failure)
        Task { await store.record(.warning, "ai", "On-device model: \(failure.rawValue) [\(detail ?? "no detail")]; used key sentences instead") }
        guard failure.countsTowardBreaker else { return }
        let wasAllowed = modelBreaker.allows()
        modelBreaker.recordFailure()
        if wasAllowed && !modelBreaker.allows() {
            Task { await store.record(.error, "ai", "Paused AI summaries for 10 minutes after repeated failures") }
        }
    }

    static func plainReason(_ f: ModelFailureKind) -> String {
        switch f {
        case .timeout: "Your iPhone took too long, so key sentences were used."
        case .contextTooLong: "Some stories were too long for the on-device model."
        case .guardrail, .refusal: "Apple's model won't summarise some sensitive stories. Key sentences are used for those."
        case .unsupportedLanguage: "Apple Intelligence doesn't support this language yet. Try setting Summary language to English in Reading."
        case .busy: "Apple Intelligence was busy. It'll try again shortly."
        case .assetsUnavailable: "Apple Intelligence is still downloading. Keep your iPhone on Wi-Fi and charging."
        case .other: "Apple Intelligence couldn't write a summary. Check it's on in iPhone Settings > Apple Intelligence & Siri, and that its language matches your iPhone's."
        }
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
        saveLibrary()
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
        saveLibrary()
    }

    func isBookmarked(_ story: Story) -> Bool { library.bookmarks.contains { $0.storyID == story.id } }

    func toggleBookmark(_ story: Story) {
        if let i = library.bookmarks.firstIndex(where: { $0.storyID == story.id }) {
            library.bookmarks.remove(at: i)
        } else if let a = articles(of: story).first {
            library.bookmarks.insert(.init(storyID: story.id, headline: story.representativeTitle, url: a.url, savedAt: Date()), at: 0)
            record(.bookmarked, for: story)
        }
        saveLibrary()
    }

    func addToReadLater(_ story: Story) {
        guard !library.readLater.contains(story.id) else { return }
        library.readLater.append(story.id)
        saveLibrary()
    }

    func completeOnboarding(topics: Set<Topic>, countries: [String]) {
        library.prefs.followedTopics = Set(topics.map(\.rawValue))
        library.prefs.homeCountries = countries
        library.onboarded = true
        rerank()
        saveLibrary()
    }

    // MARK: Persistence and recovery

    func saveLibrary() {
        guard !TestMode.isOn else { return }
        libraryGeneration += 1
        let copy = library
        let generation = libraryGeneration
        Task { await store.saveLibrary(copy, generation: generation) }
    }

    /// Called when the app goes to the background: settings changed through bindings are saved,
    /// growth is trimmed, and the launch is marked clean.
    func persistNow() async {
        guard !TestMode.isOn else { return }
        let liveStories = Set(stories.map(\.id))
        library.seen = RetentionPolicy.prune(seen: library.seen, now: Date())
        library.assistantAudit = RetentionPolicy.prune(audit: library.assistantAudit)
        library.seenStoryIDs = RetentionPolicy.prune(seenStoryIDs: library.seenStoryIDs, liveStoryIDs: liveStories)
        libraryGeneration += 1
        await store.saveLibrary(library, generation: libraryGeneration)
        await persist()
        await Task.detached(priority: .utility) { LaunchRecorder.markStable() }.value
    }

    private func persist() async {
        guard recovery < .safeMode, !TestMode.isOn else { return }      // safe mode never writes the cache it skipped
        summaries = RetentionPolicy.prune(summaries: summaries, liveStoryIDs: Set(stories.map(\.id)))
        await fetcher.forget(except: Set(activeFeeds.map(\.id)))
        var s = LocalStore.Snapshot()
        s.articles = Array(articles.values)
        s.stories = stories
        s.summaries = summaries
        s.feedHealth = await fetcher.health
        await store.saveSnapshot(s)
    }

    /// Memory warning: drop what can be rebuilt. Summaries for the top of the feed are kept.
    func trimMemory() {
        let keep = Set(ranked.prefix(30).map(\.story.id))
        summaries = summaries.filter { keep.contains($0.value.storyID) }
        Task { await ImageLoader.shared.purge() }
    }

    /// Settings > Data & privacy > "Clear cached news" (keeps bookmarks, settings and learning).
    func clearCachedNews() async {
        articles = [:]; stories = []; ranked = []; summaries = [:]
        clusterer = StoryClusterer(embedder: NLSentenceEmbedder())
        fetcher = FeedFetcher()
        feedHealth = [:]
        lastSuccessfulRefresh = nil
        await store.saveSnapshot(LocalStore.Snapshot())
        await store.record(.info, "storage", "Cached news cleared by the user")
        await refresh(userInitiated: true)
    }

    /// Settings > Data & privacy > "Reset everything": memory and disk, then back to onboarding.
    func eraseEverything() async {
        await store.eraseAll()
        articles = [:]; stories = []; ranked = []; summaries = [:]
        clusterer = StoryClusterer(embedder: NLSentenceEmbedder())
        fetcher = FeedFetcher()
        feedHealth = [:]
        lastSuccessfulRefresh = nil
        library = LocalStore.Library()
        await store.allowSavesAfterErase()
    }

    func resumeFeed(_ id: String) async {
        await fetcher.resume(id)
        feedHealth = await fetcher.health
        await refresh(userInitiated: true)
    }

    /// Feed links are untrusted: only http(s), no hidden credentials, upgraded to https.
    func safeURL(_ url: URL) -> URL? { LinkSafety.upgraded(url) }
}

struct FeedCatalogue: Codable {
    var version: Int
    var publishers: [Publisher]
    var feeds: [FeedSource]
}

