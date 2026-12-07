import Foundation

/// Language detection is platform-specific (NLLanguageRecognizer on iOS); the core stays testable.
public protocol LanguageDetecting: Sendable {
    func detect(_ text: String) -> (code: String, confidence: Double)?
}

/// Turns raw feed entries into permission-respecting `Article`s.
///
/// Rules applied here, in order:
///  1. Entries older than `maxAge` or dated in the future (> 15 min clock skew) are dropped.
///  2. URLs are canonicalised and ids derived from them, so re-fetches are idempotent.
///  3. Excerpts and images are kept only if the feed's permissions allow them.
///  4. Language: feed-declared language wins when detection is unsure.
public struct ArticleBuilder: Sendable {
    public var maxAge: TimeInterval
    public var languageDetector: (any LanguageDetecting)?
    public var classifier: TopicClassifier

    public init(maxAge: TimeInterval = 72 * 3600, languageDetector: (any LanguageDetecting)? = nil,
                classifier: TopicClassifier = TopicClassifier()) {
        self.maxAge = maxAge; self.languageDetector = languageDetector; self.classifier = classifier
    }

    public func build(entries: [FeedEntry], feed: FeedSource, feedLanguage: String?, now: Date) -> [Article] {
        var seen = Set<String>()
        var out: [Article] = []
        for entry in entries {
            guard let published = entry.published ?? entry.updated else { continue }  // undated items can't be ranked honestly
            if published > now.addingTimeInterval(15 * 60) { continue }
            if now.timeIntervalSince(published) > maxAge { continue }

            let canonical = URLCanonicalizer.canonical(entry.link)
            let id = URLCanonicalizer.articleID(for: canonical)
            guard seen.insert(id).inserted else { continue }

            let excerpt: String? = feed.permissions.displayExcerpt
                ? entry.summaryHTML.map(TextKit.plainText(fromHTML:)).flatMap { $0.isEmpty ? nil : String($0.prefix(1200)) }
                : nil
            let text = [entry.title, excerpt].compactMap { $0 }.joined(separator: ". ")

            var language = feed.languageCode ?? feedLanguage.map { String($0.prefix(2)).lowercased() }
            if let detected = languageDetector?.detect(text), detected.confidence >= 0.8 || language == nil {
                language = detected.code
            }

            var topics = classifier.classify(title: entry.title, excerpt: excerpt, categories: entry.categories)
            if let hint = feed.topicHint, !topics.contains(hint) { topics.insert(hint, at: 0) }

            var countries = CountryGazetteer.countries(in: text)
            if let c = feed.countryCode, !countries.contains(c) { countries.append(c) }

            out.append(Article(
                id: id, feedID: feed.id, publisherID: feed.publisherID, url: canonical,
                title: entry.title, excerpt: excerpt, author: entry.author,
                publishedAt: published, updatedAt: entry.updated, languageCode: language,
                countryCodes: countries, topics: Array(topics.prefix(3)),
                imageURL: feed.permissions.displayImages ? entry.imageURL : nil,
                simhash: SimHash.fingerprint(text)
            ))
        }
        return out
    }
}

/// Fast keyword classifier used on every device. On Apple Intelligence devices the app can
/// refine topics with the on-device model, but the feed never waits for it.
public struct TopicClassifier: Sendable {
    public var keywords: [Topic: Set<String>]

    public init(keywords: [Topic: Set<String>] = TopicClassifier.defaultKeywords) { self.keywords = keywords }

    public func classify(title: String, excerpt: String?, categories: [String]) -> [Topic] {
        let titleTokens = Set(TextKit.tokens(title))
        let bodyTokens = Set(TextKit.tokens(excerpt ?? ""))
        let catTokens = Set(categories.flatMap { TextKit.tokens($0) })
        var scores: [Topic: Double] = [:]
        for (topic, words) in keywords {
            let s = 2.0 * Double(titleTokens.intersection(words).count)
                + 1.0 * Double(bodyTokens.intersection(words).count)
                + 3.0 * Double(catTokens.intersection(words).count + (catTokens.contains(topic.rawValue) ? 1 : 0))
            if s >= 2 { scores[topic] = s }
        }
        return scores.sorted { $0.value == $1.value ? $0.key.rawValue < $1.key.rawValue : $0.value > $1.value }.map(\.key)
    }

    public static let defaultKeywords: [Topic: Set<String>] = [
        .politics: ["election", "parliament", "senate", "congress", "minister", "president", "vote", "party",
                    "government", "opposition", "lok", "sabha", "mp", "mps", "campaign", "coalition", "policy"],
        .business: ["company", "shares", "profit", "revenue", "ceo", "merger", "acquisition", "earnings",
                    "startup", "investors", "stock", "ipo", "market", "markets"],
        .economy: ["inflation", "gdp", "interest", "rates", "rate", "central", "bank", "unemployment",
                   "recession", "budget", "tariff", "tariffs", "cpi", "monetary", "fiscal", "economy"],
        .technology: ["ai", "software", "apple", "google", "microsoft", "chip", "chips", "semiconductor",
                      "cyber", "app", "smartphone", "iphone", "data", "tech", "technology", "openai", "robot"],
        .science: ["nasa", "space", "research", "scientists", "study", "telescope", "physics", "species",
                   "genome", "mission", "launch", "science"],
        .health: ["health", "hospital", "vaccine", "disease", "virus", "outbreak", "cancer", "nhs",
                  "medical", "patients", "drug"],
        .climate: ["climate", "emissions", "carbon", "heatwave", "flood", "floods", "wildfire", "drought",
                   "renewable", "cop", "warming", "storm", "cyclone", "hurricane"],
        .sport: ["cricket", "football", "soccer", "rugby", "tennis", "olympic", "olympics", "match", "cup",
                 "league", "goal", "wicket", "nba", "nfl", "afl", "f1", "sport", "sports"],
        .culture: ["film", "music", "art", "book", "museum", "festival", "culture", "theatre"],
        .entertainment: ["celebrity", "movie", "box", "office", "streaming", "netflix", "album", "actor", "actress"],
        .world: ["un", "nato", "war", "ceasefire", "summit", "foreign", "embassy", "sanctions", "refugees", "world"],
    ]
}

/// Minimal demonym/country gazetteer for initial markets + frequent news countries.
/// Production replaces this with an on-device NER pass (NLTagger .placeName) mapped to ISO codes.
public enum CountryGazetteer {
    static let table: [String: String] = [
        "usa": "US", "american": "US", "washington": "US", "america": "US",
        "uk": "GB", "britain": "GB", "british": "GB", "england": "GB", "scotland": "GB", "wales": "GB", "london": "GB",
        "australia": "AU", "australian": "AU", "sydney": "AU", "melbourne": "AU", "canberra": "AU",
        "india": "IN", "indian": "IN", "delhi": "IN", "mumbai": "IN", "bengaluru": "IN",
        "canada": "CA", "canadian": "CA", "ottawa": "CA", "toronto": "CA",
        "zealand": "NZ", "wellington": "NZ", "auckland": "NZ",
        "singapore": "SG", "singaporean": "SG",
        "germany": "DE", "german": "DE", "berlin": "DE", "france": "FR", "french": "FR", "paris": "FR",
        "italy": "IT", "italian": "IT", "rome": "IT", "spain": "ES", "spanish": "ES", "madrid": "ES",
        "netherlands": "NL", "dutch": "NL", "ireland": "IE", "irish": "IE", "dublin": "IE",
        "china": "CN", "chinese": "CN", "beijing": "CN", "japan": "JP", "japanese": "JP", "tokyo": "JP",
        "ukraine": "UA", "ukrainian": "UA", "kyiv": "UA", "russia": "RU", "russian": "RU", "moscow": "RU",
        "israel": "IL", "israeli": "IL", "gaza": "PS", "palestinian": "PS", "iran": "IR", "iranian": "IR",
        "pakistan": "PK", "pakistani": "PK", "bangladesh": "BD", "brazil": "BR", "mexico": "MX",
    ]

    public static func countries(in text: String) -> [String] {
        let toks = TextKit.tokens(text)
        var out: [String] = []
        for (i, t) in toks.enumerated() {
            var code = table[t]
            if t == "zealand", i == 0 || toks[i - 1] != "new" { code = nil }        // "New Zealand" only
            if t == "u", i + 1 < toks.count, toks[i + 1] == "s" { code = "US" }               // "U.S."
            if t == "u", i + 1 < toks.count, toks[i + 1] == "k" { code = "GB" }               // "U.K."
            if let c = code, !out.contains(c) { out.append(c) }
        }
        return out
    }
}
