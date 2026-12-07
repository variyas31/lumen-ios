import Foundation

// MARK: - Rush mode: "I'm in a rush, what happened in the last 24 hours?"

/// Builds a time-boxed catch-up: the most important stories of the window that fit the user's
/// time budget, mixed across topics, with must-know stories guaranteed a place.
public struct RushPlanner: Sendable {
    public struct Plan: Sendable, Equatable {
        public var stories: [RankedStory]
        public var estimatedSeconds: Double
        public var mode: SummaryMode
    }

    public var wordsPerMinute: Double = 230          // typical adult silent reading of news copy
    public var perCardOverheadSeconds: Double = 2.5  // glance at image, headline, swipe
    public init() {}

    public func plan(ranked: [RankedStory], budgetSeconds: Double, window: TimeInterval = 24 * 3600, now: Date) -> Plan {
        let mode: SummaryMode = budgetSeconds <= 90 ? .ultra : .standard
        let perStory = perCardOverheadSeconds + Double(mode.targetWords + 12) / wordsPerMinute * 60   // +12 ~ headline
        let recent = ranked.filter { now.timeIntervalSince($0.story.lastUpdatedAt) <= window }
        let capacity = max(1, Int(budgetSeconds / perStory))

        // Must-know first (broad coverage), then the user's ranked order, max 2 per topic until capacity is tight.
        let mustKnow = recent.filter { FeedRanker.importance($0.story) >= 0.75 }
            .sorted { FeedRanker.importance($0.story) > FeedRanker.importance($1.story) }
        var chosen: [RankedStory] = []
        var perTopic: [Topic: Int] = [:]
        func take(_ r: RankedStory, topicCap: Int) -> Bool {
            guard chosen.count < capacity, !chosen.contains(where: { $0.story.id == r.story.id }) else { return false }
            let t = r.story.topics.first ?? .world
            guard perTopic[t, default: 0] < topicCap else { return false }
            chosen.append(r); perTopic[t, default: 0] += 1
            return true
        }
        for r in mustKnow.prefix(max(1, capacity / 2)) { _ = take(r, topicCap: .max) }
        for r in recent { _ = take(r, topicCap: 2) }
        for r in recent where chosen.count < capacity { _ = take(r, topicCap: .max) }

        // Present in ranked order so the strongest personal + importance mix leads.
        let order = Dictionary(uniqueKeysWithValues: recent.enumerated().map { ($1.story.id, $0) })
        chosen.sort { (order[$0.story.id] ?? 0) < (order[$1.story.id] ?? 0) }
        return Plan(stories: chosen, estimatedSeconds: Double(chosen.count) * perStory, mode: mode)
    }
}

// MARK: - Event timelines (e.g. an air accident unfolding over hours)

public struct StoryTimelineEntry: Sendable, Equatable, Identifiable {
    public var id: String { articleID }
    public var articleID: String
    public var publisherID: String
    public var time: Date
    public var headline: String
    public var url: URL
    public var claim: ClaimKind
    public var isMilestone: Bool              // brings new facts (new numbers or key terms)
    public var newFigures: [String]           // e.g. a changed casualty count, shown as "Update: 158"
    public var alsoReportedBy: [String]       // publisher ids that carried the same update
}

/// Turns a story's articles into a chronological, de-duplicated timeline.
/// Pure text heuristics; on Apple Intelligence devices the app may add a one-line model
/// caption per milestone, which must still pass FactGuard against that article.
public enum TimelineBuilder {
    public static func build(_ articles: [Article], duplicateSimilarity: Double = 0.88) -> [StoryTimelineEntry] {
        var entries: [StoryTimelineEntry] = []
        var knownTokens = Set<String>()
        var knownFigures = Set<String>()
        for a in articles.sorted(by: { ($0.publishedAt, $0.id) < ($1.publishedAt, $1.id) }) {
            let text = a.analysableText
            if let i = entries.lastIndex(where: { e in
                guard let prior = articles.first(where: { $0.id == e.articleID }) else { return false }
                return SimHash.similarity(prior.simhash, a.simhash) >= duplicateSimilarity
                    || TextKit.jaccard(Set(TextKit.contentTokens(prior.title)), Set(TextKit.contentTokens(a.title))) >= 0.7
            }) {
                if !entries[i].alsoReportedBy.contains(a.publisherID) && entries[i].publisherID != a.publisherID {
                    entries[i].alsoReportedBy.append(a.publisherID)
                }
                continue
            }
            let tokens = Set(TextKit.contentTokens(text))
            let figures = Set(FactGuard.numbers(in: text)).filter { $0.count < 7 }   // skip years/ids noise later
            let newTokens = tokens.subtracting(knownTokens)
            let newFigures = figures.subtracting(knownFigures).sorted()
            let milestone = entries.isEmpty || !newFigures.isEmpty || newTokens.count >= 4
            entries.append(StoryTimelineEntry(articleID: a.id, publisherID: a.publisherID, time: a.publishedAt,
                                         headline: a.title, url: a.url, claim: ClaimCueTagger.kind(of: text),
                                         isMilestone: milestone, newFigures: entries.isEmpty ? [] : newFigures,
                                         alsoReportedBy: []))
            knownTokens.formUnion(tokens)
            knownFigures.formUnion(figures)
        }
        return entries
    }
}

/// Labels the epistemic status of a headline/excerpt from explicit language cues.
/// Conservative by design: it only ever *downgrades* certainty, never upgrades it.
public enum ClaimCueTagger {
    static let cues: [(ClaimKind, [String])] = [
        (.unverified, ["unconfirmed", "unverified", "rumour", "rumor", "social media posts", "cannot be independently verified",
                       "could not be independently verified", "viral video"]),
        (.allegation, ["alleged", "allegedly", "accused", "accuses", "claims", "claimed", "lawsuit alleges"]),
        (.developing, ["breaking", "developing", "live:", "live updates", "early reports", "reportedly", "reports say",
                       "according to reports", "more to follow"]),
        (.opinion, ["opinion:", "comment:", "op-ed", "editorial:", "column:", "view:"]),
        (.analysis, ["analysis:", "explainer:", "explained:", "what we know", "why it matters"]),
        (.estimate, ["estimated", "an estimated", "estimates suggest", "approximately", "roughly"]),
        (.prediction, ["forecast", "expected to", "could reach", "projected to", "set to"]),
    ]

    public static func kind(of text: String) -> ClaimKind {
        let lower = text.lowercased()
        for (kind, phrases) in cues where phrases.contains(where: { lower.contains($0) }) { return kind }
        return .confirmed.downgradedUnlessAttributed(lower)
    }
}

extension ClaimKind {
    /// A headline with no cue is "reported", not proven. We only call it confirmed when it is
    /// attributed to an official or named source; otherwise it is shown as `developing`.
    func downgradedUnlessAttributed(_ lower: String) -> ClaimKind {
        let attributions = ["said", "says", "confirmed", "announced", "according to", "statement", "told reporters",
                            "spokesperson", "spokesman", "spokeswoman", "ministry", "police said", "officials"]
        return attributions.contains(where: { lower.contains($0) }) ? .confirmed : .developing
    }
}

// MARK: - Finance: link stories to instruments

public struct Instrument: Codable, Hashable, Sendable {
    public var symbol: String          // provider-neutral, e.g. "AAPL", "RELIANCE.NS", "^AXJO"
    public var name: String
    public var aliases: [String]
    public var exchange: String
    public init(symbol: String, name: String, aliases: [String] = [], exchange: String) {
        self.symbol = symbol; self.name = name; self.aliases = aliases; self.exchange = exchange
    }
}

/// Finds instruments mentioned in a story: cashtags ($AAPL) and company-name aliases from a
/// bundled, editable list. Requires two signals for ambiguous single-word names (e.g. "Apple"
/// only links when the text also has a business cue), so fruit stories don't show AAPL.
public struct TickerLinker: Sendable {
    public var instruments: [Instrument]
    public init(instruments: [Instrument]) { self.instruments = instruments }

    static let businessCues: Set<String> = ["shares", "stock", "stocks", "earnings", "revenue", "profit", "ceo",
                                            "investors", "market", "quarter", "sales", "valuation", "nasdaq",
                                            "nyse", "asx", "nse", "bse", "ftse", "results", "company", "iphone"]

    public func link(_ text: String) -> [Instrument] {
        let tokens = TextKit.tokens(text)
        let tokenSet = Set(tokens)
        let hasBusinessCue = !tokenSet.isDisjoint(with: Self.businessCues)
        var found: [Instrument] = []

        // Cashtags are unambiguous.
        let cashtags = Set(text.split(separator: " ").compactMap { word -> String? in
            guard word.hasPrefix("$"), word.count >= 2 else { return nil }
            let sym = word.dropFirst().trimmingCharacters(in: .punctuationCharacters)
            return sym.allSatisfy({ $0.isLetter || $0 == "." }) ? sym.uppercased() : nil
        })
        for inst in instruments where cashtags.contains(inst.symbol.uppercased()) { found.append(inst) }

        let joined = " " + tokens.joined(separator: " ") + " "
        for inst in instruments where !found.contains(inst) {
            for alias in [inst.name] + inst.aliases {
                let aliasTokens = TextKit.tokens(alias)
                guard !aliasTokens.isEmpty, joined.contains(" " + aliasTokens.joined(separator: " ") + " ") else { continue }
                if aliasTokens.count >= 2 || hasBusinessCue { found.append(inst); break }
            }
        }
        return found
    }
}

public struct Quote: Codable, Hashable, Sendable {
    public var symbol: String
    public var price: Decimal
    public var change: Decimal
    public var changePercent: Decimal
    public var currency: String
    public var asOf: Date
    public var delayMinutes: Int           // shown to the user: "Delayed 15 min"
    public var providerName: String         // shown to the user for attribution
}

/// Market data is optional and never blocks a story. Implementations:
///  * `NoMarketData` - default until a licensed provider is configured.
///  * `UserKeyProvider` (app) - the user pastes their own API key from a provider whose terms allow
///    personal use; the key lives in the Keychain and is sent only to that provider.
///  * A commercially licensed provider - needs a contract with display rights. Note: such vendors
///    issue one secret key per customer, which cannot safely ship inside an app binary; see
///    docs/EXTERNAL_DEPENDENCIES.md for the trade-off.
public protocol MarketDataProviding: Sendable {
    var displayName: String { get }
    func quotes(for symbols: [String]) async throws -> [Quote]
}

public struct NoMarketData: MarketDataProviding {
    public let displayName = "Not configured"
    public init() {}
    public func quotes(for symbols: [String]) async throws -> [Quote] { [] }
}
