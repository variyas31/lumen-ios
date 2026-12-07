import Foundation

/// Sentence embeddings, provided on iOS by NLEmbedding / NLContextualEmbedding or a Core AI model.
/// Synchronous on purpose: clustering runs in a background task over a few hundred items.
public protocol TextEmbedding: Sendable {
    /// Unit-length vector, or nil if the language isn't supported on this device.
    func vector(for text: String, language: String?) -> [Float]?
}

public enum VectorMath {
    public static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<a.count { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        let denom = (na.squareRoot() * nb.squareRoot())
        return denom == 0 ? 0 : Double(dot / denom)
    }

    public static func mean(_ a: [Float], weight wa: Int, _ b: [Float]) -> [Float] {
        guard a.count == b.count else { return b }
        let w = Float(wa)
        return zip(a, b).map { ($0 * w + $1) / (w + 1) }
    }
}

/// Incremental, deterministic event clustering.
///
/// Every new article is compared with stories active in the last `window`. It joins the best
/// match above `threshold`, otherwise it starts a new story. Signals:
///  * SimHash similarity  - catches syndicated wire copy and lightly edited reposts.
///  * Title/excerpt token Jaccard against the story's keyword bag - lexical overlap.
///  * Embedding cosine (when available on device) - catches paraphrases and other languages.
///  * Shared country - small bonus; different countries + low overlap is a strong "no".
public struct StoryClusterer: Sendable {
    public struct Config: Sendable {
        public var window: TimeInterval = 36 * 3600
        public var threshold: Double = 0.46
        public var nearDuplicateSimHash: Double = 0.90
        /// Tuned on live feeds with ClusterLab (2026-12-07, 2,343 articles / 72 outlets): a 40-word
        /// keyword bag let big stories snowball (one "story" swallowed 80 unrelated articles), and one
        /// outlet's unrelated features chained together. A smaller bag, a two-word anchor and a
        /// same-outlet penalty stop both without losing real cross-outlet matches. Lab result on 2,354
        /// live articles: legacy 180 multi-outlet stories / largest 78 / 23 suspect merges; these
        /// settings at 0.46: 184 / 36 / 11. NLEmbedding cosines run high for unrelated features, so
        /// embedding-only anchoring needs 0.92.
        public var maxKeywords: Int = 16
        /// An article must share at least this many content words with the story (or be a near-copy,
        /// or have a very close embedding) before the blended score is considered at all.
        public var minSharedKeywords: Int = 2
        /// Raw cosine above which an embedding alone anchors a match (paraphrases, other languages).
        public var strongCosine: Double = 0.92
        /// Outlets rarely file two different articles on one event within hours; a second article
        /// from the same outlet needs a clearly better match.
        public var samePublisherPenalty: Double = 0.10
        public init() {}
    }

    struct Cluster: Sendable {
        var story: Story
        var keywords: [String: Int]          // token -> frequency across member articles
        var centroid: [Float]?
    }

    public var config: Config
    public var embedder: (any TextEmbedding)?
    private(set) var clusters: [Cluster] = []

    public init(config: Config = Config(), embedder: (any TextEmbedding)? = nil, existing: [Story] = []) {
        self.config = config
        self.embedder = embedder
        self.clusters = existing.map { Cluster(story: $0, keywords: Self.bag(TextKit.contentTokens($0.representativeTitle)), centroid: nil) }
    }

    public var stories: [Story] { clusters.map(\.story) }

    /// Adds articles (any order) and returns the ids of stories that changed.
    @discardableResult
    public mutating func add(_ articles: [Article]) -> Set<String> {
        var changed = Set<String>()
        for article in articles.sorted(by: { $0.publishedAt < $1.publishedAt }) {
            if clusters.contains(where: { $0.story.articleIDs.contains(article.id) }) { continue }
            let tokens = TextKit.contentTokens(article.analysableText)
            let vector = embedder?.vector(for: article.analysableText, language: article.languageCode)

            var best: (index: Int, score: Double)?
            // Stories restored from disk have no embedding centroid (vectors aren't persisted). Without
            // one they could only match on keywords, so after every relaunch the same event split into
            // duplicates. Rebuild the centroid from the headline the first time it's needed.
            if vector != nil, let embedder {
                for i in clusters.indices where clusters[i].centroid == nil
                    && abs(article.publishedAt.timeIntervalSince(clusters[i].story.lastUpdatedAt)) <= config.window {
                    clusters[i].centroid = embedder.vector(for: clusters[i].story.representativeTitle, language: article.languageCode)
                }
            }
            for (i, c) in clusters.enumerated()
            where abs(article.publishedAt.timeIntervalSince(c.story.lastUpdatedAt)) <= config.window {
                let s = score(article: article, tokens: tokens, vector: vector, cluster: c)
                if s >= config.threshold, s > (best?.score ?? 0) { best = (i, s) }
            }

            if let b = best {
                merge(article, tokens: tokens, vector: vector, into: b.index)
                changed.insert(clusters[b.index].story.id)
            } else {
                let story = Story(id: "s-" + article.id, articleIDs: [article.id], publisherIDs: [article.publisherID],
                                  firstReportedAt: article.publishedAt, lastUpdatedAt: article.publishedAt,
                                  topics: article.topics, countryCodes: article.countryCodes,
                                  representativeTitle: article.title, centroidSimhash: article.simhash)
                clusters.append(Cluster(story: story, keywords: Self.bag(tokens), centroid: vector))
                changed.insert(story.id)
            }
        }
        return changed
    }

    /// Drops stories with no activity since `cutoff` (keeps memory bounded on device).
    public mutating func prune(olderThan cutoff: Date) {
        clusters.removeAll { $0.story.lastUpdatedAt < cutoff }
    }

    func score(article: Article, tokens: [String], vector: [Float]?, cluster c: Cluster) -> Double {
        let sim = SimHash.similarity(article.simhash, c.story.centroidSimhash)
        if sim >= config.nearDuplicateSimHash { return 1.0 }

        let topKeywords = Set(c.keywords.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                                .prefix(config.maxKeywords).map(\.key))
        let articleSet = Set(tokens)
        let shared = articleSet.intersection(topKeywords).count
        // Overlap coefficient is fairer than Jaccard when a short headline meets a large keyword bag.
        let overlap = articleSet.isEmpty || topKeywords.isEmpty ? 0
            : Double(shared) / Double(min(articleSet.count, topKeywords.count))
        let cosine: Double? = {
            guard let v = vector, let centroid = c.centroid else { return nil }
            return Double(VectorMath.cosine(v, centroid))
        }()
        // Anchor: without two shared words or a very close meaning, it's a different story.
        guard shared >= config.minSharedKeywords || (cosine ?? 0) >= config.strongCosine else { return 0 }

        var s: Double
        if let cos = cosine {
            s = 0.5 * overlap + 0.5 * max(0, (cos - 0.3) / 0.7)   // rescale: unrelated news sits ~0.3 cosine
        } else {
            s = overlap
        }
        let sharedCountry = !Set(article.countryCodes).isDisjoint(with: c.story.countryCodes)
        let bothHaveCountries = !article.countryCodes.isEmpty && !c.story.countryCodes.isEmpty
        if sharedCountry { s += 0.05 } else if bothHaveCountries { s -= 0.10 }
        if c.story.publisherIDs.contains(article.publisherID) { s -= config.samePublisherPenalty }
        return min(1, max(0, s))
    }

    private mutating func merge(_ a: Article, tokens: [String], vector: [Float]?, into i: Int) {
        var c = clusters[i]
        let n = c.story.articleIDs.count
        c.story.articleIDs.append(a.id)
        c.story.publisherIDs.insert(a.publisherID)
        c.story.lastUpdatedAt = max(c.story.lastUpdatedAt, a.publishedAt)
        c.story.firstReportedAt = min(c.story.firstReportedAt, a.publishedAt)
        for t in a.topics where !c.story.topics.contains(t) { c.story.topics.append(t) }
        for cc in a.countryCodes where !c.story.countryCodes.contains(cc) { c.story.countryCodes.append(cc) }
        for t in tokens { c.keywords[t, default: 0] += 1 }
        if let v = vector { c.centroid = c.centroid.map { VectorMath.mean($0, weight: n, v) } ?? v }
        clusters[i] = c
    }

    static func bag(_ tokens: [String]) -> [String: Int] {
        tokens.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }
}
