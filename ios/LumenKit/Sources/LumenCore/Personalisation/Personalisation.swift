import Foundation

/// Signals the app records locally. Nothing here leaves the device unless the user turns on
/// iCloud sync, and even then it goes to their private CloudKit database, never to us.
public enum InteractionSignal: Sendable, Equatable {
    case opened
    case read(seconds: Double)          // dwell time on the story card / reader
    case skipped(seconds: Double)       // swiped past quickly
    case liked
    case disliked
    case bookmarked
    case shared
    case hidTopic
}

/// On-device interest model: exponentially decaying affinities per topic, publisher and country.
/// Small, explainable, and cheap; no LLM involved.
public struct InterestProfile: Codable, Sendable, Equatable {
    public var topic: [String: Double] = [:]
    public var publisher: [String: Double] = [:]
    public var country: [String: Double] = [:]
    public var hiddenTopics: Set<String> = []
    public var lastDecay: Date
    /// Half-life of learned interest. Explicit follows are separate and never decay.
    public var halfLifeDays: Double = 21
    public var isPaused: Bool = false

    public init(now: Date = Date()) { lastDecay = now }

    public static func weight(of signal: InteractionSignal) -> Double {
        switch signal {
        case .opened: 0.6
        case .read(let s): min(2.0, 0.3 + s / 30.0)       // ~2.0 at 50 s+
        case .skipped(let s): s < 1.5 ? -0.5 : -0.15
        case .liked: 2.5
        case .disliked: -3.0
        case .bookmarked: 2.0
        case .shared: 2.0
        case .hidTopic: -6.0
        }
    }

    public mutating func record(_ signal: InteractionSignal, story: Story, now: Date = Date()) {
        guard !isPaused else { return }
        decay(to: now)
        let w = Self.weight(of: signal)
        // Spread weight over the story's facets so multi-topic stories don't over-teach.
        let topics = story.topics.prefix(3)
        for t in topics { topic[t.rawValue, default: 0] += w / Double(max(1, topics.count)) }
        for c in story.countryCodes.prefix(2) { country[c, default: 0] += w * 0.5 / Double(max(1, min(2, story.countryCodes.count))) }
        for p in story.publisherIDs { publisher[p, default: 0] += w * 0.3 / Double(story.publisherIDs.count) }
        if case .hidTopic = signal, let t = story.topics.first { hiddenTopics.insert(t.rawValue) }
        clamp()
    }

    public mutating func decay(to now: Date) {
        let days = now.timeIntervalSince(lastDecay) / 86_400
        guard days > 0.01 else { return }
        let factor = pow(0.5, days / halfLifeDays)
        topic = topic.mapValues { $0 * factor }.filter { abs($0.value) > 0.01 }
        publisher = publisher.mapValues { $0 * factor }.filter { abs($0.value) > 0.01 }
        country = country.mapValues { $0 * factor }.filter { abs($0.value) > 0.01 }
        lastDecay = now
    }

    public mutating func reset(now: Date = Date()) {
        self = InterestProfile(now: now)
    }

    private mutating func clamp() {
        topic = topic.mapValues { min(20, max(-20, $0)) }
        publisher = publisher.mapValues { min(20, max(-20, $0)) }
        country = country.mapValues { min(20, max(-20, $0)) }
    }

    /// Squashed affinity in [-1, 1].
    public func affinity(_ story: Story) -> Double {
        let t = story.topics.prefix(3).map { topic[$0.rawValue] ?? 0 }
        let c = story.countryCodes.prefix(2).map { country[$0] ?? 0 }
        let p = story.publisherIDs.map { publisher[$0] ?? 0 }
        let raw = (t.max() ?? 0) * 1.0 + (c.max() ?? 0) * 0.6 + (p.max() ?? 0) * 0.3
        return tanh(raw / 6)
    }
}

/// User-facing controls from Settings > Intelligence.
public struct FeedPreferences: Codable, Sendable, Equatable {
    public var homeCountries: [String] = []
    public var localVsWorld: Double = 0.5           // 0 = world only, 1 = local only
    public var discovery: Double = 0.3              // share of slots for unfamiliar topics
    public var followedTopics: Set<String> = []
    public var followedStoryIDs: Set<String> = []
    public var mutedPublishers: Set<String> = []
    public var hideSensitive: Bool = false
    public init() {}
}

/// Why a story is where it is. Rendered as "Because you follow Technology · Covered by 6 publishers".
public struct RankingExplanation: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case majorStory(publishers: Int)
        case followedTopic(Topic)
        case followedStory
        case yourCountry(String)
        case readsSimilar(Topic)
        case discovery
        case fresh
    }
    public var reasons: [Reason]
}

public struct RankedStory: Sendable, Equatable {
    public var story: Story
    public var score: Double
    public var explanation: RankingExplanation
}

/// Feed ranking. Score = freshness + editorial importance + personal affinity + local relevance,
/// then a diversity pass (MMR-style) and a public-interest floor so the top of every feed
/// contains the day's biggest stories regardless of personal taste.
public struct FeedRanker: Sendable {
    public struct Weights: Sendable {
        public var freshness = 0.30
        public var importance = 0.35
        public var affinity = 0.25
        public var local = 0.10
        public var freshnessHalfLifeHours = 8.0
        public var diversityPenalty = 0.12
        public var publicInterestSlots = 3          // within the first 10 items
        public var publicInterestMinPublishers = 4
        public init() {}
    }

    public var weights: Weights
    public init(weights: Weights = Weights()) { self.weights = weights }

    public static func importance(_ s: Story) -> Double {
        // Independent publisher count is the strongest proxy we have on device; wire copy republished
        // by many outlets is already collapsed by clustering, so this rewards breadth, not volume.
        let breadth = min(1, log2(Double(s.publisherCount) + 1) / log2(9))      // 8+ publishers -> 1
        let depth = min(1, Double(s.sourceCount) / 12)
        return 0.8 * breadth + 0.2 * depth
    }

    public func rank(_ stories: [Story], profile: InterestProfile, prefs: FeedPreferences,
                     seen: Set<String>, now: Date) -> [RankedStory] {
        var candidates: [RankedStory] = []
        for s in stories {
            if !prefs.mutedPublishers.isDisjoint(with: s.publisherIDs) && s.publisherIDs.isSubset(of: prefs.mutedPublishers) { continue }
            if s.topics.contains(where: { profile.hiddenTopics.contains($0.rawValue) }) && Self.importance(s) < 0.8 { continue }
            if prefs.hideSensitive && s.topics.contains(where: \.isSensitive) && Self.importance(s) < 0.8 { continue }

            var reasons: [RankingExplanation.Reason] = []
            let ageH = max(0, now.timeIntervalSince(s.lastUpdatedAt) / 3600)
            let fresh = pow(0.5, ageH / weights.freshnessHalfLifeHours)
            let imp = Self.importance(s)
            var aff = profile.isPaused ? 0 : profile.affinity(s)
            if let t = s.topics.first(where: { prefs.followedTopics.contains($0.rawValue) }) {
                aff = max(aff, 0.8); reasons.append(.followedTopic(t))
            }
            if prefs.followedStoryIDs.contains(s.id) { aff = 1; reasons.append(.followedStory) }
            let localHit = s.countryCodes.first(where: { prefs.homeCountries.contains($0) })
            let local = localHit != nil ? prefs.localVsWorld : (1 - prefs.localVsWorld) * 0.5

            var score = weights.freshness * fresh + weights.importance * imp
                + weights.affinity * aff + weights.local * local
            if seen.contains(s.id) { score *= 0.35 }

            if imp >= 0.6 { reasons.append(.majorStory(publishers: s.publisherCount)) }
            if let c = localHit { reasons.append(.yourCountry(c)) }
            if aff > 0.3, reasons.isEmpty, let t = s.topics.first { reasons.append(.readsSimilar(t)) }
            if reasons.isEmpty && fresh > 0.8 { reasons.append(.fresh) }
            candidates.append(RankedStory(story: s, score: score, explanation: RankingExplanation(reasons: reasons)))
        }
        return diversify(candidates, prefs: prefs)
    }

    /// Greedy re-rank: penalise repeating the same topic/publisher back-to-back, reserve
    /// discovery slots and public-interest slots.
    func diversify(_ items: [RankedStory], prefs: FeedPreferences) -> [RankedStory] {
        var pool = items.sorted { $0.score == $1.score ? $0.story.id < $1.story.id : $0.score > $1.score }
        var result: [RankedStory] = []
        var topicCounts: [Topic: Int] = [:]
        var publisherCounts: [String: Int] = [:]

        // Public-interest floor: the biggest stories must appear in the first 10.
        let major = pool.filter { $0.story.publisherCount >= weights.publicInterestMinPublishers }
            .sorted { Self.importance($0.story) > Self.importance($1.story) }
            .prefix(weights.publicInterestSlots).map(\.story.id)

        while !pool.isEmpty {
            let position = result.count
            var bestIndex = 0
            var bestValue = -Double.infinity
            for (i, c) in pool.enumerated() {
                let topicRepeat = c.story.topics.first.map { Double(topicCounts[$0, default: 0]) } ?? 0
                let pubRepeat = c.story.publisherIDs.map { Double(publisherCounts[$0, default: 0]) }.max() ?? 0
                var v = c.score - weights.diversityPenalty * (topicRepeat + 0.5 * pubRepeat)
                if position < 10, major.contains(c.story.id) { v += 1 }            // guarantee floor
                let isDiscoverySlot = prefs.discovery > 0 && position > 0
                    && position % max(2, Int((1 / prefs.discovery).rounded())) == 0
                if isDiscoverySlot, topicRepeat == 0, c.explanation.reasons.isEmpty { v += 0.15 }
                if v > bestValue { bestValue = v; bestIndex = i }
            }
            var chosen = pool.remove(at: bestIndex)
            if chosen.explanation.reasons.isEmpty { chosen.explanation.reasons = [.discovery] }
            if let t = chosen.story.topics.first { topicCounts[t, default: 0] += 1 }
            for p in chosen.story.publisherIDs { publisherCounts[p, default: 0] += 1 }
            result.append(chosen)
        }
        return result
    }
}

/// Learns how the user reads (skimmer vs deep reader, by time of day) and suggests a default
/// summary length. The user's explicit choice in Settings always overrides it.
public struct ReadingStyleModel: Codable, Sendable, Equatable {
    /// Exponential moving average of seconds spent per card, per 6-hour daypart (0:night,1:morning,2:afternoon,3:evening).
    public var dwellEMA: [Double] = [0, 0, 0, 0]
    public var samples: [Int] = [0, 0, 0, 0]
    public var expandRate: [Double] = [0, 0, 0, 0] // per daypart: share of cards where the user opened "more"
    public init() {}

    static func daypart(_ date: Date, calendar: Calendar) -> Int { calendar.component(.hour, from: date) / 6 }

    public mutating func record(dwellSeconds: Double, expanded: Bool, at date: Date, calendar: Calendar = .current) {
        let d = Self.daypart(date, calendar: calendar)
        let clamped = min(120, max(0, dwellSeconds))
        dwellEMA[d] = samples[d] == 0 ? clamped : dwellEMA[d] * 0.9 + clamped * 0.1
        samples[d] += 1
        expandRate[d] = expandRate[d] * 0.95 + (expanded ? 0.05 : 0)
    }

    /// Needs ~20 cards in a daypart before it changes anything.
    public func suggestedMode(at date: Date, calendar: Calendar = .current) -> SummaryMode {
        let d = Self.daypart(date, calendar: calendar)
        guard samples[d] >= 20 else { return .standard }
        if dwellEMA[d] < 7 && expandRate[d] < 0.05 { return .ultra }        // skims: ~20 words
        if dwellEMA[d] > 22 || expandRate[d] > 0.3 { return .detailed }      // reads deeply
        return .standard
    }
}
