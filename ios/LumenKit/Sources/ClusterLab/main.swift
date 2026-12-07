// ClusterLab: runs the real story grouping on today's live feeds and reports what it did, so the
// thresholds are tuned on real news, not guesses. Developer tool only; never shipped in the app.
//
//   swift run -c release ClusterLab ../App/Resources/feed_catalogue.json > clusters.md
//
// Reports, for several thresholds: number of stories, multi-outlet stories, singletons, and
// "suspect merges" (stories whose headlines share little vocabulary and span several topics).
import Foundation
import LumenCore
#if canImport(NaturalLanguage)
import NaturalLanguage

struct LabEmbedder: TextEmbedding, @unchecked Sendable {
    let lock = NSLock()
    nonisolated(unsafe) static var cache: [String: NLEmbedding] = [:]
    func vector(for text: String, language: String?) -> [Float]? {
        guard let code = language else { return nil }
        lock.lock(); defer { lock.unlock() }
        let e: NLEmbedding
        if let c = Self.cache[code] { e = c }
        else if let c = NLEmbedding.sentenceEmbedding(for: NLLanguage(rawValue: code)) { Self.cache[code] = c; e = c }
        else { return nil }
        return e.vector(for: text).map { $0.map(Float.init) }
    }
}

struct LabLanguage: LanguageDetecting {
    func detect(_ text: String) -> (code: String, confidence: Double)? {
        let r = NLLanguageRecognizer(); r.processString(text)
        guard let l = r.dominantLanguage else { return nil }
        return (String(l.rawValue.prefix(2)), r.languageHypotheses(withMaximum: 1)[l] ?? 0)
    }
}

struct Catalogue: Decodable { let feeds: [FeedSource] }

let path = CommandLine.arguments.dropFirst().first ?? "../App/Resources/feed_catalogue.json"
let catalogue = try JSONDecoder().decode(Catalogue.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
let session = URLSession(configuration: .ephemeral)
let now = Date()
let builder = ArticleBuilder(languageDetector: LabLanguage())

var articles: [Article] = []
await withTaskGroup(of: [Article].self) { group in
    for feed in catalogue.feeds {
        group.addTask { [builder, session, now] in
            var req = URLRequest(url: feed.url, timeoutInterval: 20)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 27_1 like Mac OS X)", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await session.data(for: req), let parsed = try? FeedParser.parse(data) else { return [] }
            // Headline-only feeds still cluster: the lab ignores display permissions (nothing is shown).
            var f = feed; f.permissions = .userAdded
            return builder.build(entries: parsed.entries, feed: f, feedLanguage: parsed.language, now: now)
        }
    }
    for await batch in group { articles += batch }
}
let byID = Dictionary(articles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
let recent = articles.filter { now.timeIntervalSince($0.publishedAt) < 36 * 3600 }
print("# ClusterLab: \(recent.count) articles from the last 36 h, \(Set(recent.map(\.publisherID)).count) outlets\n")

func words(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 3 }) }

func suspect(_ s: Story) -> Bool {
    let titles = s.articleIDs.compactMap { byID[$0]?.title }
    guard titles.count > 2 else { return false }
    let sets = titles.map(words)
    var pairs = 0, weak = 0
    for i in 0..<sets.count { for j in (i + 1)..<sets.count {
        pairs += 1
        if sets[i].intersection(sets[j]).isEmpty { weak += 1 }
    } }
    return Double(weak) / Double(max(pairs, 1)) > 0.6
}

print("| Config | Stories | Multi-outlet | Largest | Suspect merges |")
print("|---|---|---|---|---|")
var detail: StoryClusterer?
var legacy = StoryClusterer.Config()
legacy.maxKeywords = 40; legacy.minSharedKeywords = 0; legacy.strongCosine = 2; legacy.samePublisherPenalty = 0
var configs: [(String, StoryClusterer.Config)] = [("legacy (before 2026-12-07)", legacy)]
for t in [0.42, 0.46, 0.50] {
    var c = StoryClusterer.Config(); c.threshold = t
    configs.append(("current, threshold \(t)", c))
}
for cosine in [0.86, 0.95] {
    var c = StoryClusterer.Config(); c.strongCosine = cosine
    configs.append(("current, cosine anchor \(cosine)", c))
}
for k in [12, 24] {
    var c = StoryClusterer.Config(); c.maxKeywords = k
    configs.append(("current, \(k) keywords", c))
}
for (name, config) in configs {
    var c = StoryClusterer(config: config, embedder: LabEmbedder())
    c.add(recent)
    let multi = c.stories.filter { $0.publisherCount > 1 }
    print("| \(name) | \(c.stories.count) | \(multi.count) | \(c.stories.map(\.sourceCount).max() ?? 0) | \(c.stories.filter(suspect).count) |")
    if name == "current, threshold \(StoryClusterer.Config().threshold)" { detail = c }
}
if let detail {
    print("\n## Suspect merges at the current threshold\n")
    for s in detail.stories.filter(suspect).prefix(15) {
        print("- **\(s.representativeTitle)**")
        for id in s.articleIDs.prefix(8) { if let a = byID[id] { print("  - \(a.publisherID): \(a.title)") } }
    }
    print("\n## Biggest multi-outlet stories at the current threshold\n")
    for s in detail.stories.sorted(by: { $0.publisherCount > $1.publisherCount }).prefix(15) {
        print("- **\(s.representativeTitle)** (\(s.publisherCount) outlets)")
        for id in s.articleIDs.prefix(6) { if let a = byID[id] { print("  - \(a.publisherID): \(a.title)") } }
    }
    // Likely misses: single-outlet stories whose headline shares 3+ words with another single.
    print("\n## Possible missed merges (similar headlines left apart)\n")
    let singles = detail.stories.filter { $0.sourceCount == 1 }
    var shown = 0
    outer: for i in singles.indices { for j in singles.indices where j > i {
        let a = words(singles[i].representativeTitle), b = words(singles[j].representativeTitle)
        if a.intersection(b).count >= 3, singles[i].publisherIDs != singles[j].publisherIDs {
            print("- \(singles[i].representativeTitle)\n  - vs \(singles[j].representativeTitle)")
            shown += 1
            if shown >= 15 { break outer }
        }
    } }
}
#else
print("ClusterLab needs NaturalLanguage (macOS).")
#endif
