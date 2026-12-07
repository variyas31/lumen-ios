import Foundation

// Ask AI core: conversation memory, hybrid retrieval, structured answers and request-to-action
// parsing. Pure logic (no Apple frameworks) so every rule here is unit-tested; the app supplies
// embeddings and runs the model.

// MARK: - Conversation memory

/// What the companion remembers within one conversation. Lives in AppModel, so it survives
/// rotation, folding and tab switches.
public struct Conversation: Sendable, Equatable {
    public struct Turn: Sendable, Equatable {
        public var question: String
        public var answerText: String
        public var citedStoryIDs: [String]
        public init(question: String, answerText: String, citedStoryIDs: [String]) {
            self.question = question; self.answerText = answerText; self.citedStoryIDs = citedStoryIDs
        }
    }
    public var turns: [Turn] = []
    /// The story the user was reading when they asked (from a story's "Ask" button), if any.
    public var focusStoryID: String?
    public init(focusStoryID: String? = nil) { self.focusStoryID = focusStoryID }

    /// Stories the conversation is currently about: the focus story, then the latest answer's sources.
    public var activeStoryIDs: [String] {
        var out: [String] = []
        for id in [focusStoryID].compactMap({ $0 }) + (turns.last?.citedStoryIDs ?? []) where !out.contains(id) { out.append(id) }
        return out
    }

    private static let followUpOpeners: Set<String> = ["why", "how", "and", "what", "so", "does", "is", "will", "who", "when", "where", "explain", "more", "tell"]
    private static let referringWords: Set<String> = ["it", "they", "them", "that", "this", "those", "these", "he", "she", "his", "her", "their", "there"]

    /// True when the question leans on what came before ("why did they hold rates?", "and for renters?").
    public func isFollowUp(_ question: String) -> Bool {
        guard !turns.isEmpty || focusStoryID != nil else { return false }
        let words = TextKit.tokens(question)
        if words.contains(where: Self.referringWords.contains) { return true }
        let content = TextKit.contentTokens(question)
        return content.count <= 3 && (words.first.map(Self.followUpOpeners.contains) ?? false)
    }

    /// The query used for retrieval: a follow-up borrows the previous question's content words.
    public func retrievalQuery(for question: String) -> String {
        guard isFollowUp(question), let last = turns.last else { return question }
        return question + " " + TextKit.contentTokens(last.question).joined(separator: " ")
    }

    /// Compact history for the prompt: the last few exchanges, answers trimmed, newest last.
    public func promptHistory(maxTurns: Int = 3, maxAnswerChars: Int = 400) -> String {
        turns.suffix(maxTurns).map { t in
            "USER: \(t.question.prefix(300))\nASSISTANT: \(t.answerText.prefix(maxAnswerChars))"
        }.joined(separator: "\n")
    }

    public mutating func record(_ turn: Turn, keepLast: Int = 8) {
        turns.append(turn)
        if turns.count > keepLast { turns.removeFirst(turns.count - keepLast) }
    }
}

// MARK: - Hybrid retrieval

/// One article as the retriever sees it.
public struct RetrievalDoc: Sendable {
    public var storyID: String
    public var articleID: String
    public var publisherID: String
    public var text: String
    public var publishedAt: Date
    /// The outlet's terms allow AI processing of this text. Only these may go to a model.
    public var aiAllowed: Bool
    public init(storyID: String, articleID: String, publisherID: String, text: String, publishedAt: Date, aiAllowed: Bool) {
        self.storyID = storyID; self.articleID = articleID; self.publisherID = publisherID
        self.text = text; self.publishedAt = publishedAt; self.aiAllowed = aiAllowed
    }
}

public struct RetrievalHit: Sendable, Equatable {
    public var storyID: String
    public var score: Double
    /// Up to `perStory` articles from different outlets, best first, so several perspectives are used.
    public var articleIDs: [String]
    public init(storyID: String, score: Double, articleIDs: [String]) {
        self.storyID = storyID; self.score = score; self.articleIDs = articleIDs
    }
}

/// BM25 over article text + embedding similarity + named-entity match, aggregated per story.
/// Recency only breaks ties among relevant stories, and "today"/"this week" narrows the time
/// window instead of replacing relevance (the old retriever returned random recent news for
/// "what happened today with X?").
public struct HybridRetriever: Sendable {
    public struct Config: Sendable {
        public var k1 = 1.2, b = 0.75
        public var lexicalWeight = 0.55, semanticWeight = 0.35, entityWeight = 0.10
        public var recencyTieBreak = 0.05
        public var minScore = 0.12
        public var perStory = 3
        public init() {}
    }
    public var config: Config
    public init(config: Config = Config()) { self.config = config }

    /// Time window implied by the question, if any.
    public static func timeWindow(for question: String) -> TimeInterval? {
        let q = question.lowercased()
        if q.contains("today") || q.contains("last 24") || q.contains("this morning") || q.contains("tonight") { return 24 * 3600 }
        if q.contains("yesterday") { return 48 * 3600 }
        if q.contains("this week") || q.contains("past week") { return 7 * 24 * 3600 }
        return nil
    }

    /// Capitalised words and acronyms, folded: "RBA", "Modi", "SpaceX".
    public static func entities(_ text: String) -> Set<String> {
        var out = Set<String>()
        for raw in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let w = String(raw)
            guard w.count > 1, let f = w.first, f.isUppercase else { continue }
            out.insert(w.lowercased())
        }
        return out
    }

    /// Questions that only ask for "the news" (no topic): everything in the window is relevant.
    public static func isOpenEnded(_ question: String) -> Bool {
        let generic: Set<String> = ["news", "happened", "happening", "today", "latest", "headlines", "going", "biggest", "story", "stories", "world", "summary", "summarise", "summarize", "catch", "missed", "important", "yesterday", "week"]
        let content = TextKit.contentTokens(question)
        return content.allSatisfy { generic.contains($0) }
    }

    public func retrieve(query: String, docs: [RetrievalDoc], queryVector: [Float]? = nil,
                         vectors: [String: [Float]] = [:], importance: [String: Double] = [:],
                         now: Date, limit: Int = 8) -> [RetrievalHit] {
        let window = Self.timeWindow(for: query)
        let pool = docs.filter { window == nil || now.timeIntervalSince($0.publishedAt) <= window! }
        guard !pool.isEmpty else { return [] }
        let openEnded = Self.isOpenEnded(query)

        // BM25
        let qTerms = Array(Set(TextKit.contentTokens(query)))
        let docTokens = pool.map { TextKit.contentTokens($0.text) }
        let avgLen = max(1, Double(docTokens.reduce(0) { $0 + $1.count }) / Double(pool.count))
        var df: [String: Int] = [:]
        for toks in docTokens { for t in Set(toks) where qTerms.contains(t) { df[t, default: 0] += 1 } }
        let n = Double(pool.count)
        var lexical = [Double](repeating: 0, count: pool.count)
        for (i, toks) in docTokens.enumerated() {
            let tf = toks.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
            var s = 0.0
            for t in qTerms {
                guard let f = tf[t].map(Double.init), let d = df[t] else { continue }
                let dd: Double = Double(d)
                let idf: Double = log(1.0 + (n - dd + 0.5) / (dd + 0.5))
                let k1: Double = config.k1
                let b: Double = config.b
                let lenRatio: Double = Double(toks.count) / avgLen
                let norm: Double = k1 * (1.0 - b + b * lenRatio)
                let numer: Double = f * (k1 + 1.0)
                s += idf * numer / (f + norm)
            }
            lexical[i] = s
        }
        let maxLex = lexical.max() ?? 0
        let qEntities = Self.entities(query)

        var perStory: [String: (score: Double, docs: [(Double, RetrievalDoc)])] = [:]
        for (i, d) in pool.enumerated() {
            let lex = maxLex > 0 ? lexical[i] / maxLex : 0
            var sem = 0.0
            if let qv = queryVector, let dv = vectors[d.articleID] { sem = max(0, (VectorMath.cosine(qv, dv) - 0.3) / 0.7) }
            var ent: Double = 0
            if !qEntities.isEmpty {
                let shared: Int = qEntities.intersection(Self.entities(d.text)).count
                ent = Double(shared) / Double(qEntities.count)
            }
            let wLex: Double = config.lexicalWeight * lex
            let wSem: Double = config.semanticWeight * sem
            let wEnt: Double = config.entityWeight * ent
            var relevance: Double = wLex + wSem + wEnt
            if openEnded {
                let imp: Double = importance[d.storyID] ?? 0
                relevance = max(relevance, 0.3 + 0.4 * imp)
            }
            guard relevance >= config.minScore else { continue }
            let ageH = max(0, now.timeIntervalSince(d.publishedAt) / 3600)
            let fresh: Double = pow(0.5, ageH / 24.0)
            let score: Double = relevance + config.recencyTieBreak * fresh
            var entry = perStory[d.storyID] ?? (0, [])
            entry.score = max(entry.score, score)
            entry.docs.append((score, d))
            perStory[d.storyID] = entry
        }
        return perStory.map { id, e in
            var seenPublishers = Set<String>()
            let best = e.docs.sorted { $0.0 > $1.0 }.compactMap { pair -> String? in
                guard !seenPublishers.contains(pair.1.publisherID) else { return nil }
                seenPublishers.insert(pair.1.publisherID)
                return pair.1.articleID
            }
            // Breadth bonus: several outlets matching is better evidence than one.
            let breadth = min(0.1, 0.03 * Double(seenPublishers.count - 1))
            return RetrievalHit(storyID: id, score: e.score + breadth, articleIDs: Array(best.prefix(config.perStory)))
        }
        .sorted { $0.score == $1.score ? $0.storyID < $1.storyID : $0.score > $1.score }
        .prefix(limit).map { $0 }
    }
}

// MARK: - Structured answers

public struct CompanionCitation: Sendable, Equatable, Identifiable {
    public var id: Int { index }
    public var index: Int
    public var storyID: String
    public var articleID: String
    public var publisher: String
    public var title: String
    public var url: URL
    public var publishedAt: Date
    public init(index: Int, storyID: String, articleID: String, publisher: String, title: String, url: URL, publishedAt: Date) {
        self.index = index; self.storyID = storyID; self.articleID = articleID; self.publisher = publisher
        self.title = title; self.url = url; self.publishedAt = publishedAt
    }
}

public struct CompanionAnswer: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case generated          // written by the model, every fact checked against the cited sources
        case sourcesOnly        // no generation: the matching reports themselves
        case actions            // the request was an instruction to the app
        case nothingFound
    }
    public var kind: Kind
    public var text: String
    public var citations: [CompanionCitation]
    /// Why the answer isn't AI-written, in plain words (AI off, unsupported, couldn't verify...).
    public var limitation: String?
    public var followUps: [String]
    public var actionsDone: [AppAction]
    public var actionsToConfirm: [AppAction]
    public init(kind: Kind, text: String, citations: [CompanionCitation] = [], limitation: String? = nil,
                followUps: [String] = [], actionsDone: [AppAction] = [], actionsToConfirm: [AppAction] = []) {
        self.kind = kind; self.text = text; self.citations = citations; self.limitation = limitation
        self.followUps = followUps; self.actionsDone = actionsDone; self.actionsToConfirm = actionsToConfirm
    }

    /// Citation numbers actually used in the text ("[2]" or "[1, 3]"), in order of first use.
    public static func citedIndices(in text: String) -> [Int] {
        var out: [Int] = []
        for m in FactGuard.citationRanges(in: text) {
            for n in text[m].split(whereSeparator: { !$0.isNumber }).compactMap({ Int($0) }) where !out.contains(n) { out.append(n) }
        }
        return out
    }

    public static func followUps(hasStory: Bool) -> [String] {
        hasStory ? ["Explain it simply", "What happened before this?", "How do the outlets differ?"]
                 : ["What else happened today?", "Explain the biggest story simply"]
    }
}

// MARK: - Requests that are instructions to the app

/// Turns plain requests into typed actions without a model, so they work with AI off and can't be
/// hijacked by article text. Anything not matched goes to question answering.
public enum CompanionIntentParser {
    public static func actions(for request: String, focusStoryID: String?) -> [AppAction] {
        let q = request.lowercased()
        var out: [AppAction] = []
        let topics: [(String, Topic)] = Topic.allCases.map { ($0.rawValue, $0) } + [
            ("tech", .technology), ("sports", .sport), ("movies", .entertainment), ("celebrity", .entertainment),
            ("markets", .business), ("finance", .business), ("money", .business), ("elections", .politics)]
        func mentionedTopic() -> Topic? {
            topics.first { name, _ in q.range(of: "\\b\(name)\\b", options: .regularExpression) != nil }?.1
        }
        if q.contains("less "), q.contains("show") || q.contains("see") || q.hasPrefix("less"), let t = mentionedTopic() {
            out.append(.adjustTopic(t.rawValue, delta: -0.3))
        } else if q.contains("more "), q.contains("show") || q.contains("see") || q.hasPrefix("more"), let t = mentionedTopic() {
            out.append(.adjustTopic(t.rawValue, delta: 0.3))
        }
        if q.hasPrefix("follow") || q.contains(" follow ") {
            if let t = mentionedTopic() { out.append(.followTopic(t.rawValue)) }
        }
        if q.contains("unfollow"), let t = mentionedTopic() { out.append(.unfollowTopic(t.rawValue)) }
        if q.contains("dark mode") || q.contains("switch to dark") { out.append(.setAppearance("dark")) }
        if q.contains("light mode") || q.contains("switch to light") { out.append(.setAppearance("light")) }
        if q.contains("bigger text") || q.contains("larger text") || q.contains("text bigger") || q.contains("increase text") { out.append(.adjustTextSize(steps: 1)) }
        if q.contains("smaller text") || q.contains("text smaller") || q.contains("decrease text") { out.append(.adjustTextSize(steps: -1)) }
        if let id = focusStoryID, q.range(of: "\\b(save|bookmark) (this|it)\\b", options: .regularExpression) != nil { out.append(.bookmark(storyID: id)) }
        if q.contains("refresh") || q.contains("check for new") { out.append(.refreshNews) }
        if q.contains("delete my reading history") || q.contains("clear my history") { out.append(.deleteReadingHistory) }
        if q.contains("reset my recommendations") || q.contains("reset recommendations") { out.append(.resetRecommendations) }
        if q.range(of: "\\b(bullet points|in points)\\b", options: .regularExpression) != nil, q.contains("summar") { out.append(.setReadingMode(.bullets)) }
        return out
    }

    /// Plain-language description for the "changes made" line and confirmation buttons.
    public static func describe(_ a: AppAction) -> String {
        switch a {
        case .adjustTopic(let t, let d): return d < 0 ? "Showing less \(Topic(rawValue: t)?.displayName ?? t)" : "Showing more \(Topic(rawValue: t)?.displayName ?? t)"
        case .followTopic(let t): return "Following \(Topic(rawValue: t)?.displayName ?? t)"
        case .unfollowTopic(let t): return "Stopped following \(Topic(rawValue: t)?.displayName ?? t)"
        case .setAppearance(let s): return s == "dark" ? "Switched to dark mode" : s == "light" ? "Switched to light mode" : "Appearance follows your iPhone"
        case .adjustTextSize(let n): return n > 0 ? "Made text larger" : "Made text smaller"
        case .bookmark: return "Saved this story"
        case .refreshNews: return "Checking for new stories"
        case .deleteReadingHistory: return "Delete your reading history"
        case .resetRecommendations: return "Reset what Lumen has learned about you"
        case .setReadingMode: return "Summaries as bullet points"
        default: return "Done"
        }
    }
}
