import Foundation

/// The feeds along the top of Home, following Breef's proven set, computed entirely on device
/// from the already-ranked stories. Topic feeds only appear for topics the user chose (a Breef
/// lesson: never show categories someone didn't pick).
public enum FeedLens: Hashable, Sendable, Identifiable {
    case forYou            // personal ranking
    case top               // what matters most right now, regardless of taste
    case local             // the user's city (if set) or home region
    case national          // the user's main country
    case world             // everything outside the user's countries
    case myWorld           // followed stories and followed topics
    case outsideMyBubble   // important stories from topics the user rarely reads
    case latest
    case topic(Topic)

    public var id: String { title }

    public var title: String {
        switch self {
        case .forYou: "For You"
        case .top: "Top"
        case .local: "Local"
        case .national: "National"
        case .world: "World"
        case .myWorld: "My World"
        case .outsideMyBubble: "Outside My Bubble"
        case .latest: "Latest"
        case .topic(let t): t.displayName
        }
    }

    /// One line shown when the feed is empty or first opened, in plain words.
    public var explainer: String {
        switch self {
        case .forYou: "Picked for you from what you read, save and skip."
        case .top: "The biggest stories right now, covered by the most outlets."
        case .local: "News from your area."
        case .national: "News from your country."
        case .world: "News from everywhere else."
        case .myWorld: "Stories and topics you follow, all in one place."
        case .outsideMyBubble: "Important stories from topics you don't usually read."
        case .latest: "Newest first."
        case .topic(let t): "\(t.displayName) stories."
        }
    }

    /// The feed strip: fixed feeds first, then the topics the user chose.
    public static func strip(followedTopics: Set<String>, hasCountry: Bool) -> [FeedLens] {
        var lenses: [FeedLens] = [.forYou, .top]
        if hasCountry { lenses += [.local, .national] }
        lenses += [.world, .myWorld, .outsideMyBubble, .latest]
        lenses += Topic.allCases.filter { followedTopics.contains($0.rawValue) && $0 != .local }.map(FeedLens.topic)
        return lenses
    }

    public static func apply(_ lens: FeedLens, to ranked: [RankedStory], prefs: FeedPreferences,
                             profile: InterestProfile, city: String?, articlesText: (Story) -> String) -> [RankedStory] {
        let home = Set(prefs.homeCountries)
        let main = prefs.homeCountries.first
        switch lens {
        case .forYou:
            return ranked
        case .top:
            return ranked.sorted { (FeedRanker.importance($0.story), $0.story.lastUpdatedAt) > (FeedRanker.importance($1.story), $1.story.lastUpdatedAt) }
        case .latest:
            return ranked.sorted { $0.story.lastUpdatedAt > $1.story.lastUpdatedAt }
        case .national:
            guard let main else { return [] }
            return ranked.filter { $0.story.countryCodes.contains(main) }
        case .local:
            if let city = city?.trimmingCharacters(in: .whitespaces), !city.isEmpty {
                let needle = city.lowercased()
                let hits = ranked.filter { articlesText($0.story).lowercased().contains(needle) || $0.story.topics.contains(.local) && !home.isDisjoint(with: $0.story.countryCodes) }
                if !hits.isEmpty { return hits }
            }
            return ranked.filter { $0.story.topics.contains(.local) && (home.isEmpty || !home.isDisjoint(with: $0.story.countryCodes)) }
        case .world:
            return ranked.filter { !$0.story.countryCodes.isEmpty && home.isDisjoint(with: $0.story.countryCodes) }
        case .myWorld:
            return ranked.filter { r in
                prefs.followedStoryIDs.contains(r.story.id) || r.story.topics.contains { prefs.followedTopics.contains($0.rawValue) }
            }
        case .outsideMyBubble:
            // Important (several outlets) but in topics the reader neither follows nor engages with.
            return ranked.filter { r in
                let s = r.story
                let followed = s.topics.contains { prefs.followedTopics.contains($0.rawValue) }
                return !followed && profile.affinity(s) <= 0.05 && FeedRanker.importance(s) >= 0.35
            }
            .sorted { FeedRanker.importance($0.story) > FeedRanker.importance($1.story) }
        case .topic(let t):
            return ranked.filter { $0.story.topics.contains(t) }
        }
    }
}

extension Topic {
    /// Plain display name ("Technology", "Science"), never a raw identifier.
    public var displayName: String {
        switch self {
        case .world: "World"
        case .politics: "Politics"
        case .business: "Business"
        case .economy: "Economy"
        case .technology: "Technology"
        case .science: "Science"
        case .health: "Health"
        case .climate: "Climate"
        case .sport: "Sport"
        case .culture: "Culture"
        case .entertainment: "Entertainment"
        case .local: "Local"
        }
    }
}

/// "Show less like this" with a reason (Breef's feedback model), mapped to what the feed learns.
public enum FeedbackReason: String, CaseIterable, Sendable, Identifiable, Codable {
    case notInterested, seenIt, dontTrustSource, tooSensational, tooUpsetting, wrongCountry

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .notInterested: "Not interested in this topic"
        case .seenIt: "I've already seen this"
        case .dontTrustSource: "I don't trust this source"
        case .tooSensational: "Too sensational"
        case .tooUpsetting: "Too upsetting right now"
        case .wrongCountry: "Not relevant to where I live"
        }
    }

    public var symbol: String {
        switch self {
        case .notInterested: "hand.thumbsdown"
        case .seenIt: "eye"
        case .dontTrustSource: "exclamationmark.shield"
        case .tooSensational: "megaphone"
        case .tooUpsetting: "heart.slash"
        case .wrongCountry: "mappin.slash"
        }
    }
}
