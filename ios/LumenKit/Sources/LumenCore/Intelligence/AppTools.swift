import Foundation

/// The companion's controlled tool system. The model never touches app state directly: it proposes
/// typed `AppAction`s, which are validated, checked against policy, confirmed with the user when
/// required, executed by the app, logged locally, and (where possible) undoable.
public enum AppAction: Codable, Sendable, Hashable {
    case openStory(id: String)
    case searchNews(query: String)
    case openCountryEdition(code: String)
    case changeFeed(tab: String)
    case followTopic(String), unfollowTopic(String)
    case adjustTopic(String, delta: Double)              // "less entertainment" => ("entertainment", -0.3)
    case bookmark(storyID: String)
    case createCollection(name: String)
    case addToCollection(storyID: String, collection: String)
    case startAudio(minutes: Int), pauseAudio
    case generateBriefing(minutes: Int, countries: [String], schedule: BriefingSchedule?)
    case setReadingMode(SummaryMode)
    case translateStory(id: String, language: String)
    case adjustTextSize(steps: Int)
    case setAppearance(String)                          // "light" | "dark" | "system"
    case setNotifications(breaking: Bool?, briefings: Bool?)
    case setRegion(code: String)
    case showRelated(storyID: String), openTimeline(storyID: String), showEvidence(storyID: String)
    case refreshNews
    case shareStory(id: String)
    case deleteReadingHistory
    case resetRecommendations
    case setCloudAI(enabled: Bool)
}

public struct BriefingSchedule: Codable, Sendable, Hashable { public var hour: Int; public var minute: Int }

public enum ActionValidationError: Error, Equatable, Sendable {
    case invalidArgument(String)
    case unknownStory(String)
    case tooManyActions(limit: Int)
    case notAllowedFromUntrustedContext
}

/// Where a proposed action came from. Only the user's own request can trigger actions; text from
/// articles (untrusted) can never cause an action, even if the model echoes it.
public enum ActionOrigin: Sendable, Equatable { case userRequest, untrustedContent }

public enum ActionRisk: Sendable, Equatable {
    case safe                 // execute, show in the "changes made" summary with Undo
    case confirm              // ask first: external sharing, privacy changes, schedules
    case confirmDestructive   // ask first, red button: deletions, resets
}

public struct ActionPolicy: Sendable {
    public var maxActionsPerTurn = 6
    public var supportedLanguages: Set<String> = ["en", "hi", "es", "fr", "de", "it", "pt", "ar", "bn", "ta", "te", "pa", "ur", "ja", "ko", "zh"]
    public init() {}

    public func risk(of action: AppAction) -> ActionRisk {
        switch action {
        case .deleteReadingHistory, .resetRecommendations: .confirmDestructive
        case .shareStory, .setCloudAI, .setNotifications, .generateBriefing(_, _, .some): .confirm
        default: .safe
        }
    }

    /// Validates a batch proposed by the model for one user turn.
    public func validate(_ actions: [AppAction], origin: ActionOrigin, knownStoryIDs: Set<String>,
                         knownTopics: Set<String> = Set(Topic.allCases.map(\.rawValue))) -> Result<[AppAction], ActionValidationError> {
        guard origin == .userRequest else { return .failure(.notAllowedFromUntrustedContext) }
        guard actions.count <= maxActionsPerTurn else { return .failure(.tooManyActions(limit: maxActionsPerTurn)) }
        for a in actions {
            switch a {
            case .openStory(let id), .bookmark(let id), .addToCollection(let id, _), .translateStory(let id, _),
                 .showRelated(let id), .openTimeline(let id), .showEvidence(let id), .shareStory(let id):
                guard knownStoryIDs.contains(id) else { return .failure(.unknownStory(id)) }
                if case .translateStory(_, let lang) = a, !supportedLanguages.contains(lang) {
                    return .failure(.invalidArgument("language \(lang)"))
                }
            case .followTopic(let t), .unfollowTopic(let t), .adjustTopic(let t, _):
                guard knownTopics.contains(t) else { return .failure(.invalidArgument("topic \(t)")) }
                if case .adjustTopic(_, let d) = a, !(-1...1).contains(d) { return .failure(.invalidArgument("delta \(d)")) }
            case .searchNews(let q):
                guard (1...200).contains(q.count) else { return .failure(.invalidArgument("query length")) }
            case .openCountryEdition(let c), .setRegion(let c):
                guard c.count == 2, c.allSatisfy({ $0.isLetter && $0.isUppercase }) else { return .failure(.invalidArgument("country \(c)")) }
            case .createCollection(let n):
                guard (1...80).contains(n.trimmingCharacters(in: .whitespaces).count) else { return .failure(.invalidArgument("collection name")) }
            case .startAudio(let m):
                guard (1...30).contains(m) else { return .failure(.invalidArgument("minutes \(m)")) }
            case .generateBriefing(let m, let cs, let sched):
                guard (1...30).contains(m), cs.allSatisfy({ $0.count == 2 }) else { return .failure(.invalidArgument("briefing")) }
                if let s = sched, !(0...23).contains(s.hour) || !(0...59).contains(s.minute) { return .failure(.invalidArgument("time")) }
            case .adjustTextSize(let steps):
                guard (-3...3).contains(steps) else { return .failure(.invalidArgument("text size")) }
            case .setAppearance(let a):
                guard ["light", "dark", "system"].contains(a) else { return .failure(.invalidArgument("appearance")) }
            case .changeFeed, .pauseAudio, .setReadingMode, .setNotifications, .refreshNews,
                 .deleteReadingHistory, .resetRecommendations, .setCloudAI:
                break
            }
        }
        return .success(actions)
    }

    /// Split a validated batch into what can run now and what needs the user's confirmation.
    public func partition(_ actions: [AppAction]) -> (runNow: [AppAction], needConfirmation: [AppAction]) {
        (actions.filter { risk(of: $0) == .safe }, actions.filter { risk(of: $0) != .safe })
    }
}

/// Local, user-visible audit trail of actions the assistant performed (Settings > Intelligence > Activity).
public struct ActionAuditEntry: Codable, Sendable, Hashable {
    public var at: Date
    public var action: AppAction
    public var confirmedByUser: Bool
    public var undone: Bool
    public init(at: Date, action: AppAction, confirmedByUser: Bool, undone: Bool = false) {
        self.at = at; self.action = action; self.confirmedByUser = confirmedByUser; self.undone = undone
    }
}
