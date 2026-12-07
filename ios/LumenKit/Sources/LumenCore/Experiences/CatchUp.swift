import Foundation

// MARK: - What Changed?

/// What the user had seen of a story the last time they read it. Stored locally per story.
public struct SeenVersion: Codable, Sendable, Equatable {
    public var storyID: String
    public var seenAt: Date
    public var articleIDs: Set<String>
    public var figures: Set<String>
    public var keyTerms: Set<String>

    public init(story: Story, articles: [Article], at date: Date) {
        storyID = story.id
        seenAt = date
        articleIDs = Set(story.articleIDs)
        let text = articles.map(\.analysableText).joined(separator: " ")
        figures = Set(FactGuard.numbers(in: text))
        keyTerms = Set(TextKit.contentTokens(text))
    }
}

/// "Updated since you last read": only the developments that are new to this user.
public struct StoryDelta: Sendable, Equatable {
    public var storyID: String
    public var newArticles: [Article]             // chronological
    public var newFigures: [String]               // e.g. a revised casualty count
    public var newTerms: [String]                 // salient words not seen before (for highlighting)
    public var since: Date
    public var hasMeaningfulChange: Bool { !newFigures.isEmpty || newTerms.count >= 3 }
}

public enum WhatChanged {
    public static func delta(story: Story, articles: [Article], seen: SeenVersion) -> StoryDelta {
        let fresh = articles.filter { !seen.articleIDs.contains($0.id) }.sorted { $0.publishedAt < $1.publishedAt }
        let text = fresh.map(\.analysableText).joined(separator: " ")
        let figures = Set(FactGuard.numbers(in: text)).subtracting(seen.figures).sorted()
        var counts: [String: Int] = [:]
        for t in TextKit.contentTokens(text) where !seen.keyTerms.contains(t) { counts[t, default: 0] += 1 }
        let terms = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(8).map(\.key)
        return StoryDelta(storyID: story.id, newArticles: fresh, newFigures: figures, newTerms: Array(terms), since: seen.seenAt)
    }
}

// MARK: - Catch Me Up

public struct CatchUpRequest: Sendable, Equatable {
    public enum Since: Sendable, Equatable {
        case lastSession(Date)
        case yesterday
        case thisMorning
        case lastWeek
        case date(Date)
        case followedStory(id: String, since: Date)
    }
    public var since: Since
    public var budgetSeconds: Double             // 60, 120, 300, 600, 900 or custom
    public init(since: Since, budgetSeconds: Double) { self.since = since; self.budgetSeconds = budgetSeconds }

    public func windowStart(now: Date, calendar: Calendar = .current) -> Date {
        switch since {
        case .lastSession(let d), .date(let d): return d
        case .followedStory(_, let d): return d
        case .yesterday: return calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(-86_400)
        case .thisMorning: return calendar.date(bySettingHour: 5, minute: 0, second: 0, of: now) ?? now.addingTimeInterval(-6 * 3600)
        case .lastWeek: return now.addingTimeInterval(-7 * 86_400)
        }
    }
}

public struct CatchUpBriefing: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public var ranked: RankedStory
        public var isUpdate: Bool                // the user has read this story before; show only what changed
        public var delta: StoryDelta?
    }
    public var items: [Item]
    public var mode: SummaryMode
    public var estimatedSeconds: Double
    public var coverageStart: Date
    public var latestSourceAt: Date?             // shown: "Covers 7:00 to 12:40, latest source 12:38"
}

/// Generalises Rush mode: any window, any budget, skips stories already read unless they changed,
/// and always includes the biggest public-interest stories.
public struct CatchUpPlanner: Sendable {
    public var rush = RushPlanner()
    public init() {}

    public func plan(_ request: CatchUpRequest, ranked: [RankedStory], articles: [String: Article],
                     seen: [String: SeenVersion], now: Date, calendar: Calendar = .current) -> CatchUpBriefing {
        let start = request.windowStart(now: now, calendar: calendar)
        var eligible: [RankedStory] = []
        var deltas: [String: StoryDelta] = [:]
        for r in ranked where r.story.lastUpdatedAt >= start {
            if case .followedStory(let id, _) = request.since, r.story.id != id { continue }
            if let s = seen[r.story.id] {
                let d = WhatChanged.delta(story: r.story, articles: r.story.articleIDs.compactMap { articles[$0] }, seen: s)
                guard d.hasMeaningfulChange else { continue }      // already read and nothing new: skip
                deltas[r.story.id] = d
            }
            eligible.append(r)
        }
        let window = now.timeIntervalSince(start)
        let plan = rush.plan(ranked: eligible, budgetSeconds: request.budgetSeconds, window: window, now: now)
        let items = plan.stories.map { CatchUpBriefing.Item(ranked: $0, isUpdate: deltas[$0.story.id] != nil, delta: deltas[$0.story.id]) }
        return CatchUpBriefing(items: items, mode: plan.mode, estimatedSeconds: plan.estimatedSeconds,
                               coverageStart: start, latestSourceAt: items.map(\.ranked.story.lastUpdatedAt).max())
    }
}
