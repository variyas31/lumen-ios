import Foundation

/// Input to every summariser: only text we are permitted to process, with ids for grounding.
public struct SummaryInput: Sendable {
    public struct Source: Sendable {
        public var articleID: String
        public var publisherName: String
        public var title: String
        public var text: String
        public var publishedAt: Date
        public init(articleID: String, publisherName: String, title: String, text: String, publishedAt: Date) {
            self.articleID = articleID; self.publisherName = publisherName; self.title = title
            self.text = text; self.publishedAt = publishedAt
        }
    }
    public var storyID: String
    public var sources: [Source]
    public var targetLanguage: String
    public init(storyID: String, sources: [Source], targetLanguage: String) {
        self.storyID = storyID; self.sources = sources; self.targetLanguage = targetLanguage
    }
}

public struct SummaryDraft: Sendable, Equatable {
    public var headline: String
    public var body: String
    public init(headline: String, body: String) { self.headline = headline; self.body = body }
}

/// Implemented by: ExtractiveSummarizer (core, every device), FoundationModelsSummarizer (app, Apple
/// Intelligence devices), PrivateCloudSummarizer (app, opt-in).
public protocol Summarizing: Sendable {
    var engine: SummaryEngine { get }
    func summarize(_ input: SummaryInput, mode: SummaryMode) async throws -> SummaryDraft
}

/// Selects source sentences; never writes new ones. Runs on any iPhone in milliseconds.
/// Scoring: centrality (token overlap with the rest of the story), position, multi-source support.
public struct ExtractiveSummarizer: Summarizing {
    public let engine: SummaryEngine = .extractive
    public init() {}

    public func summarize(_ input: SummaryInput, mode: SummaryMode) async throws -> SummaryDraft {
        summarizeSync(input, mode: mode)
    }

    public func summarizeSync(_ input: SummaryInput, mode: SummaryMode) -> SummaryDraft {
        struct Candidate { var text: String; var tokens: Set<String>; var sourceIndex: Int; var position: Int }
        var candidates: [Candidate] = []
        for (si, src) in input.sources.enumerated() {
            for (pi, sentence) in TextKit.sentences(src.text).enumerated() {
                let toks = Set(TextKit.contentTokens(sentence))
                let words = sentence.split(separator: " ").count
                guard toks.count >= 3, words <= 45 else { continue }
                if sentence.hasSuffix("?") || sentence.lowercased().hasPrefix("read more") { continue }
                candidates.append(Candidate(text: sentence, tokens: toks, sourceIndex: si, position: pi))
            }
        }
        let headline = Self.pickHeadline(input)
        guard !candidates.isEmpty else { return SummaryDraft(headline: headline, body: "") }

        var scored: [(Candidate, Double)] = candidates.map { c in
            var centrality = 0.0
            var supportingSources = Set<Int>()
            for o in candidates where o.sourceIndex != c.sourceIndex || o.position != c.position {
                let j = TextKit.jaccard(c.tokens, o.tokens)
                centrality += j
                if j > 0.25 && o.sourceIndex != c.sourceIndex { supportingSources.insert(o.sourceIndex) }
            }
            let positionBoost = 1.0 / Double(1 + c.position)
            let support = Double(supportingSources.count)
            return (c, centrality + 0.6 * positionBoost + 0.3 * support)
        }
        scored.sort { $0.1 == $1.1 ? $0.0.text < $1.0.text : $0.1 > $1.1 }

        // Greedy selection under the word budget, skipping near-duplicate sentences.
        let budget = mode.targetWords
        var chosen: [Candidate] = []
        var words = 0
        for (c, _) in scored {
            let w = c.text.split(separator: " ").count
            if words > 0 && words + w > Int(Double(budget) * 1.15) { continue }
            if chosen.contains(where: { TextKit.jaccard($0.tokens, c.tokens) > 0.5 }) { continue }
            chosen.append(c); words += w
            if words >= Int(Double(budget) * 0.8) { break }
        }
        // Present in the original reading order of the lead source for coherence.
        chosen.sort { ($0.sourceIndex, $0.position) < ($1.sourceIndex, $1.position) }
        let body: String
        if mode == .bullets {
            body = chosen.map { "\u{2022} " + $0.text }.joined(separator: "\n")
        } else {
            body = chosen.map(\.text).joined(separator: " ")
        }
        return SummaryDraft(headline: headline, body: mode == .ultra ? Self.trim(body, toWords: 25) : body)
    }

    /// The most representative source headline (shares most tokens with the others), unmodified.
    public static func pickHeadline(_ input: SummaryInput) -> String {
        let titles = input.sources.map(\.title)
        guard titles.count > 1 else { return titles.first ?? "" }
        let sets = titles.map { Set(TextKit.contentTokens($0)) }
        var best = 0, bestScore = -1.0
        for i in titles.indices {
            let s = sets.indices.filter { $0 != i }.reduce(0.0) { $0 + TextKit.jaccard(sets[i], sets[$1]) }
            if s > bestScore { bestScore = s; best = i }
        }
        return titles[best]
    }

    static func trim(_ text: String, toWords n: Int) -> String {
        let words = text.split(separator: " ")
        guard words.count > n else { return text }
        // Cut at a sentence boundary if one exists within the limit, otherwise at n words with an ellipsis.
        let first = TextKit.sentences(text).first ?? text
        if first.split(separator: " ").count <= n { return first }
        return words.prefix(n).joined(separator: " ") + "\u{2026}"
    }
}

/// Runs a chain of summarisers and keeps the first result that passes the fact guard.
/// The extractive summariser always terminates the chain, so a story is never left without text.
public struct SummaryPipeline: Sendable {
    public var chain: [any Summarizing]
    public init(chain: [any Summarizing]) {
        self.chain = chain.contains(where: { $0.engine == .extractive }) ? chain : chain + [ExtractiveSummarizer()]
    }

    public func run(_ input: SummaryInput, mode: SummaryMode, wordLimit: Int? = nil, now: Date = Date()) async -> StorySummary {
        let sources = input.sources.map { $0.title + ". " + $0.text }
        var lastReport = FactCheckReport()
        for summarizer in chain {
            guard let draft = try? await summarizer.summarize(input, mode: mode) else { continue }
            let report = FactGuard.check(summary: draft.body, headline: draft.headline, sources: sources,
                                         wordLimit: wordLimit ?? mode.targetWords)
            lastReport = report
            if report.passed || summarizer.engine == .extractive {
                return StorySummary(storyID: input.storyID, mode: mode, languageCode: input.targetLanguage,
                                    headline: draft.headline, body: draft.body, engine: summarizer.engine,
                                    sourceArticleIDs: input.sources.map(\.articleID), generatedAt: now,
                                    factCheck: report)
            }
        }
        return StorySummary(storyID: input.storyID, mode: mode, languageCode: input.targetLanguage,
                            headline: input.sources.first?.title ?? "", body: input.sources.first?.text ?? "",
                            engine: .publisherText, sourceArticleIDs: input.sources.prefix(1).map(\.articleID),
                            generatedAt: now, factCheck: lastReport)
    }
}
