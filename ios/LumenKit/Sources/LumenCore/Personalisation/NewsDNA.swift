import Foundation

/// News DNA: the user-visible, user-editable shape of their feed. Every slider maps to a concrete
/// ranking weight, so "why am I seeing this" stays true.
public struct NewsDNA: Codable, Sendable, Equatable {
    public var name: String
    public var topicDial: [String: Double] = [:]        // -1 (much less) ... +1 (much more), per Topic.rawValue
    public var localVsWorld: Double = 0.5               // 0 world ... 1 local
    public var discovery: Double = 0.3                  // familiar ... new
    public var importanceVsPersonal: Double = 0.5       // 0 = my interests, 1 = what matters most today
    public var depth: Double = 0.5                      // 0 short ... 1 detailed (default summary length)
    public var breakingVsAnalysis: Double = 0.5         // 0 latest developments ... 1 deeper pieces (older, more sources)
    public var publisherDiversity: Double = 0.5         // 0 relaxed ... 1 strongly mixed sources
    public var hideSensitive = false
    public var hiddenPublishers: Set<String> = []

    public init(name: String) { self.name = name }

    /// Built-in presets ("Work Mode" etc.). Switching automatically only happens if the user enables it.
    public static let presets: [NewsDNA] = {
        var work = NewsDNA(name: "Work"); work.topicDial = ["business": 0.6, "economy": 0.6, "technology": 0.4, "entertainment": -0.8, "sport": -0.5]
        work.depth = 0.3; work.importanceVsPersonal = 0.6
        var weekend = NewsDNA(name: "Weekend"); weekend.topicDial = ["culture": 0.5, "sport": 0.5, "science": 0.4, "business": -0.3]
        weekend.depth = 0.8; weekend.breakingVsAnalysis = 0.8; weekend.discovery = 0.5
        var business = NewsDNA(name: "Business"); business.topicDial = ["business": 1, "economy": 1, "technology": 0.3]
        var global = NewsDNA(name: "Global Affairs"); global.topicDial = ["world": 1, "politics": 0.5, "climate": 0.4]; global.localVsWorld = 0.1
        var tech = NewsDNA(name: "Technology"); tech.topicDial = ["technology": 1, "science": 0.6]
        var local = NewsDNA(name: "Local News"); local.localVsWorld = 0.95
        var minimal = NewsDNA(name: "Minimal"); minimal.importanceVsPersonal = 0.9; minimal.depth = 0.0; minimal.discovery = 0
        return [work, weekend, business, global, tech, local, minimal]
    }()

    /// Ranking weights derived from the dials (weights always sum to 1).
    public func weights(base: FeedRanker.Weights = .init()) -> FeedRanker.Weights {
        var w = base
        let imp = 0.15 + 0.4 * importanceVsPersonal
        let aff = 0.45 - 0.35 * importanceVsPersonal
        let fresh = 0.40 - 0.2 * breakingVsAnalysis
        let local = 0.10
        let total = imp + aff + fresh + local
        w.importance = imp / total; w.affinity = aff / total; w.freshness = fresh / total; w.local = local / total
        w.freshnessHalfLifeHours = 4 + 20 * breakingVsAnalysis
        w.diversityPenalty = 0.04 + 0.2 * publisherDiversity
        return w
    }

    public func preferences(base: FeedPreferences) -> FeedPreferences {
        var p = base
        p.localVsWorld = localVsWorld
        p.discovery = discovery * 0.5
        p.hideSensitive = hideSensitive
        p.mutedPublishers.formUnion(hiddenPublishers)
        return p
    }

    public var defaultSummaryMode: SummaryMode { depth < 0.25 ? .ultra : depth > 0.75 ? .detailed : .standard }

    /// Applies topic dials as a multiplier on a ranked score: +1 => x1.5, -1 => x0.4.
    public func adjust(_ ranked: [RankedStory]) -> [RankedStory] {
        ranked.map { r in
            var r = r
            let dial = r.story.topics.prefix(2).compactMap { topicDial[$0.rawValue] }.max() ?? 0
            r.score *= dial >= 0 ? 1 + 0.5 * dial : 1 + 0.6 * dial
            return r
        }.sorted { $0.score == $1.score ? $0.story.id < $1.story.id : $0.score > $1.score }
    }
}

// MARK: - My World dashboard

public enum MyWorldModule: String, Codable, CaseIterable, Sendable {
    case greetingBriefing, worldInFiveMinutes, importantDevelopments, followedStories, whatChangedOvernight
    case trendingNearYou, aroundTheWorld, recommended, discoverSomethingNew, continueReading, savedStories, listen
}

public struct MyWorldLayout: Codable, Sendable, Equatable {
    public var order: [MyWorldModule] = MyWorldModule.allCases
    public var hidden: Set<MyWorldModule> = []
    public var large: Set<MyWorldModule> = [.greetingBriefing, .importantDevelopments]
    public init() {}
}

public struct MyWorldContext: Sendable {
    public var now: Date
    public var hasFollowedUpdates: Bool
    public var unreadSaved: Int
    public var inProgressStoryIDs: [String]
    public var homeCountryStoryCount: Int
    public var importantStoryCount: Int
    public var overnightChanges: Int
    public var audioAvailable: Bool
    public init(now: Date, hasFollowedUpdates: Bool = false, unreadSaved: Int = 0, inProgressStoryIDs: [String] = [],
                homeCountryStoryCount: Int = 0, importantStoryCount: Int = 0, overnightChanges: Int = 0, audioAvailable: Bool = false) {
        self.now = now; self.hasFollowedUpdates = hasFollowedUpdates; self.unreadSaved = unreadSaved
        self.inProgressStoryIDs = inProgressStoryIDs; self.homeCountryStoryCount = homeCountryStoryCount
        self.importantStoryCount = importantStoryCount; self.overnightChanges = overnightChanges; self.audioAvailable = audioAvailable
    }
}

public enum MyWorldPlanner {
    /// Modules to show, in the user's order, dropping any that would be empty (no fake filler or invented stats).
    public static func modules(layout: MyWorldLayout, context c: MyWorldContext, calendar: Calendar = .current) -> [MyWorldModule] {
        let hour = calendar.component(.hour, from: c.now)
        return layout.order.filter { m in
            guard !layout.hidden.contains(m) else { return false }
            switch m {
            case .greetingBriefing: return c.importantStoryCount > 0
            case .worldInFiveMinutes, .importantDevelopments, .aroundTheWorld, .recommended, .discoverSomethingNew:
                return c.importantStoryCount > 0
            case .followedStories: return c.hasFollowedUpdates
            case .whatChangedOvernight: return hour < 12 && c.overnightChanges > 0
            case .trendingNearYou: return c.homeCountryStoryCount > 0
            case .continueReading: return !c.inProgressStoryIDs.isEmpty
            case .savedStories: return c.unreadSaved > 0
            case .listen: return c.audioAvailable
            }
        }
    }

    public static func greeting(at date: Date, calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        case 17..<22: "Good evening"
        default: "Late edition"
        }
    }
}
