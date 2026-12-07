import Foundation

// MARK: - Tolerant decoding: an app update must never wipe a user's bookmarks

extension KeyedDecodingContainer {
    /// Decodes a field, falling back to `default` when it is missing, null, or no longer decodes
    /// (renamed enum case, changed type). One bad field costs that field, not the whole file.
    public func lenient<T: Decodable>(_ type: T.Type, _ key: Key, default value: @autoclosure () -> T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? value()
    }

    /// Decodes an array, dropping only the elements that fail.
    public func lenientArray<T: Decodable>(_ type: T.Type, _ key: Key, default value: @autoclosure () -> [T]) -> [T] {
        guard let wrapped = try? decodeIfPresent([Lossy<T>].self, forKey: key) else { return value() }
        return wrapped.compactMap(\.value)
    }

    /// Decodes a dictionary, dropping only the entries that fail.
    public func lenientDictionary<T: Decodable>(_ type: T.Type, _ key: Key, default value: @autoclosure () -> [String: T]) -> [String: T] {
        guard let wrapped = try? decodeIfPresent([String: Lossy<T>].self, forKey: key) else { return value() }
        return wrapped.compactMapValues(\.value)
    }
}

/// Wraps one element so a decoding failure becomes nil instead of failing the whole collection.
public struct Lossy<T: Decodable>: Decodable {
    public let value: T?
    public init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
}

// MARK: - Crash-loop protection

/// How much of the app to switch off after unclean launches.
public enum RecoveryLevel: Int, Codable, Sendable, Comparable {
    case normal          // everything on
    case reducedAI       // 1 unclean launch: AI and heavy enrichment off for this session
    case safeMode        // 2: also skip the news cache and widgets; library only
    case resetCaches     // 3+: quarantine caches, start from bundled defaults (bookmarks kept)

    public static func < (a: RecoveryLevel, b: RecoveryLevel) -> Bool { a.rawValue < b.rawValue }

    public var userMessage: String? {
        switch self {
        case .normal: nil
        case .reducedAI: "Lumen closed unexpectedly last time, so smart summaries are paused until you reopen it."
        case .safeMode: "Lumen is in safe mode after closing unexpectedly. Your saved stories are safe."
        case .resetCaches: "Lumen cleared its news cache to recover from repeated problems. Your saved stories and settings are kept."
        }
    }
}

public struct LaunchHistory: Codable, Sendable, Equatable {
    /// Launches that started but never reached "stable". Survives the crash because it is written
    /// before any risky work starts.
    public var unfinishedLaunches = 0
    public var lastStableAt: Date?
    public var lastRecovery: RecoveryLevel = .normal
    public var lastRecoveryAt: Date?
    public init() {}
}

public enum LaunchGuard {
    /// Call first thing at launch, persist the result synchronously, then do risky work.
    public static func beginLaunch(_ h: inout LaunchHistory, now: Date) -> RecoveryLevel {
        let prior = h.unfinishedLaunches
        h.unfinishedLaunches += 1
        let level: RecoveryLevel = switch prior {
        case 0: .normal
        case 1: .reducedAI
        case 2: .safeMode
        default: .resetCaches
        }
        if level > .normal { h.lastRecovery = level; h.lastRecoveryAt = now }
        return level
    }

    /// Call once the app has been usable for a few seconds, or when it moves to the background
    /// normally. Being killed in the background later is not a crash loop.
    public static func markStable(_ h: inout LaunchHistory, now: Date) {
        h.unfinishedLaunches = 0
        h.lastStableAt = now
    }
}

// MARK: - Link and source safety

public enum LinkSafety {
    /// Links from feeds are untrusted. Only plain web links open; never javascript:, file:, data:,
    /// custom app schemes, or URLs that hide credentials ("https://bank.com@evil.example").
    public static func isSafeToOpen(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        guard let host = url.host, !host.isEmpty else { return false }
        if url.user != nil || url.password != nil { return false }
        return url.absoluteString.count <= 4096
    }

    /// The safest version of a link to open: http upgraded to https.
    public static func upgraded(_ url: URL) -> URL? {
        guard isSafeToOpen(url) else { return nil }
        guard url.scheme?.lowercased() == "http", var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        c.scheme = "https"
        return c.url ?? url
    }

    public enum FeedURLProblem: Error, Equatable, Sendable {
        case notHTTPS, invalid, localNetwork, credentialsInURL
        public var message: String {
            switch self {
            case .notHTTPS: "Feed addresses must start with https://"
            case .invalid: "That doesn't look like a web address."
            case .localNetwork: "Feeds on your local network or this device can't be added."
            case .credentialsInURL: "Remove the user name or password from the address."
            }
        }
    }

    /// Validates a feed URL typed or pasted by the user. Blocks local-network targets so a pasted
    /// link can't make the phone probe the user's router or trigger the Local Network prompt.
    public static func validateUserFeed(_ text: String) -> Result<URL, FeedURLProblem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host?.lowercased(), !host.isEmpty else { return .failure(.invalid) }
        guard url.scheme?.lowercased() == "https" else { return .failure(.notHTTPS) }
        if url.user != nil || url.password != nil { return .failure(.credentialsInURL) }
        if isLocalHost(host) { return .failure(.localNetwork) }
        return .success(url)
    }

    static func isLocalHost(_ host: String) -> Bool {
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".localhost") || h.hasSuffix(".internal") || h.hasSuffix(".lan") || h.hasSuffix(".home.arpa") { return true }
        if h.contains(":") { return true }   // IPv6 literal: never a legitimate public feed address
        let parts = h.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, h.split(separator: ".").count == 4 else { return false }
        let (a, b) = (parts[0], parts[1])
        return a == 10 || a == 127 || a == 0 || (a == 169 && b == 254) || (a == 172 && (16...31).contains(b))
            || (a == 192 && b == 168) || (a == 100 && (64...127).contains(b)) || a >= 224
    }
}

// MARK: - Model context budgeting

/// Token estimates per script. The on-device model has 8,192 tokens of context. Assuming 4
/// characters per token is right for English but 3-4x too optimistic for Chinese, Japanese,
/// Korean, Hindi or Arabic, which is exactly how "exceeded context window" errors happen.
public enum TokenBudget {
    public static func charsPerToken(language: String?) -> Double {
        let code = String((language ?? "").prefix(2)).lowercased()
        return switch code {
        case "zh", "ja", "ko": 1.0
        case "hi", "bn", "ta", "te", "mr", "th", "ar", "fa", "ur", "he", "ru", "uk", "el": 2.0
        default: 3.5
        }
    }

    public static func estimate(_ text: String, language: String?) -> Int {
        Int((Double(text.count) / charsPerToken(language: language)).rounded(.up))
    }

    /// Estimates from the text itself (sources are often in a different language from the
    /// summary): CJK ~1 char/token, other non-Latin scripts ~2, Latin ~3.5. Deliberately pessimistic.
    public static func estimate(_ text: String) -> Int {
        var cost = 0.0
        for scalar in text.unicodeScalars { cost += scalarCost(scalar) }
        return Int(cost.rounded(.up))
    }

    /// The longest prefix of `text` that fits in `maxTokens`.
    public static func fit(_ text: String, maxTokens: Int) -> String {
        var cost = 0.0
        var end = text.startIndex
        for i in text.indices {
            let c = text[i].unicodeScalars.reduce(0.0) { $0 + scalarCost($1) }
            if cost + c > Double(maxTokens) { break }
            cost += c
            end = text.index(after: i)
        }
        return String(text[..<end])
    }

    static func scalarCost(_ s: Unicode.Scalar) -> Double {
        switch s.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF: return 1.0
        case 0x0000...0x024F: return 1.0 / 3.5
        case 0x0300...0x036F, 0x200B...0x200F, 0xFE00...0xFE0F: return 0     // combining marks, joiners
        default: return 0.5
        }
    }

    /// The character allowance that fits `tokens` for this language.
    public static func characters(forTokens tokens: Int, language: String?) -> Int {
        max(0, Int(Double(tokens) * charsPerToken(language: language)))
    }
}

/// Why a model call failed. Matched on the error's description so it keeps working if Apple
/// renames error types between SDKs (iOS 26 `LanguageModelSession.GenerationError`, iOS 27 `LanguageModelError`).
public enum ModelFailureKind: String, Sendable, Equatable {
    case timeout, contextTooLong, guardrail, refusal, unsupportedLanguage, busy, assetsUnavailable, other

    public static func classify(_ error: any Error) -> ModelFailureKind {
        if error is TimeoutError { return .timeout }
        if error is CancellationError { return .other }
        let d = String(describing: error).lowercased()
        if d.contains("exceededcontextwindow") || d.contains("context window") { return .contextTooLong }
        if d.contains("guardrail") { return .guardrail }
        if d.contains("refusal") { return .refusal }
        if d.contains("unsupportedlanguage") || d.contains("unsupportedlocale") { return .unsupportedLanguage }
        if d.contains("ratelimit") || d.contains("concurrentrequests") { return .busy }
        if d.contains("assetsunavailable") || d.contains("modelnotready") { return .assetsUnavailable }
        return .other
    }

    /// Content-specific failures say nothing about the model's health and must not trip the
    /// circuit breaker (one sensitive story would otherwise switch AI off for everything).
    public var countsTowardBreaker: Bool {
        switch self {
        case .guardrail, .refusal, .unsupportedLanguage, .contextTooLong: false
        case .timeout, .busy, .assetsUnavailable, .other: true
        }
    }
}

/// Wraps a summariser and reports each outcome (for the circuit breaker and diagnostics).
public struct MonitoredSummarizer: Summarizing {
    public let inner: any Summarizing
    /// (failure kind, the error's own description) or (nil, nil) on success.
    public let report: @Sendable (ModelFailureKind?, String?) -> Void
    public init(_ inner: any Summarizing, report: @escaping @Sendable (ModelFailureKind?, String?) -> Void) {
        self.inner = inner; self.report = report
    }
    public var engine: SummaryEngine { inner.engine }
    public func summarize(_ input: SummaryInput, mode: SummaryMode) async throws -> SummaryDraft {
        do {
            let draft = try await inner.summarize(input, mode: mode)
            if RefusalDetector.looksLikeRefusal(draft.body) { report(.refusal, "model declined"); throw RefusalError() }
            report(nil, nil)
            return draft
        } catch let e as RefusalError {
            throw e
        } catch {
            report(ModelFailureKind.classify(error), String(String(reflecting: error).prefix(300)))
            throw error
        }
    }
}

public struct RefusalError: Error, Sendable { public init() {} }

/// The on-device model can answer with a polite refusal instead of throwing. Such text must never
/// be shown as a news summary.
public enum RefusalDetector {
    static let openers = [
        "i'm sorry", "i am sorry", "sorry, i", "sorry, but", "i can't help", "i cannot help", "i can't assist",
        "i cannot assist", "i'm unable", "i am unable", "i can't provide", "i cannot provide", "as an ai",
        "i won't be able", "i'm not able to",
    ]

    public static func looksLikeRefusal(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
        if t.isEmpty { return true }
        return openers.contains { t.hasPrefix($0) } || (t.count < 160 && t.contains("can't help with that"))
    }
}

// MARK: - Bounded local data

/// Caps for everything that grows, so months of use can't fill the disk or slow launch.
public enum RetentionPolicy {
    public static let maxSummaries = 600
    public static let seenMaxAge: TimeInterval = 30 * 86400
    public static let maxSeen = 3000
    public static let maxAudit = 200
    public static let maxSeenStoryIDs = 5000

    /// Keeps summaries only for stories that still exist, newest first, up to the cap.
    public static func prune(summaries: [String: StorySummary], liveStoryIDs: Set<String>) -> [String: StorySummary] {
        let live = summaries.filter { liveStoryIDs.contains($0.value.storyID) }
        guard live.count > maxSummaries else { return live }
        let keep = live.sorted { $0.value.generatedAt > $1.value.generatedAt }.prefix(maxSummaries)
        return Dictionary(keep.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    public static func prune(seen: [String: SeenVersion], now: Date) -> [String: SeenVersion] {
        let recent = seen.filter { now.timeIntervalSince($0.value.seenAt) <= seenMaxAge }
        guard recent.count > maxSeen else { return recent }
        let keep = recent.sorted { $0.value.seenAt > $1.value.seenAt }.prefix(maxSeen)
        return Dictionary(keep.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    public static func prune(audit: [ActionAuditEntry]) -> [ActionAuditEntry] {
        Array(audit.sorted { $0.at > $1.at }.prefix(maxAudit))
    }

    /// Seen ids only matter for stories still in the cache; drop the rest beyond the cap.
    public static func prune(seenStoryIDs: Set<String>, liveStoryIDs: Set<String>) -> Set<String> {
        guard seenStoryIDs.count > maxSeenStoryIDs else { return seenStoryIDs }
        return seenStoryIDs.intersection(liveStoryIDs)
    }
}

// MARK: - Local diagnostics

/// A small on-device event log (ring buffer). Never uploaded; the user can choose to share it.
/// Holds no reading history: events record what failed, not what was read.
public struct EventLog: Codable, Sendable, Equatable {
    public enum Level: String, Codable, Sendable { case info, warning, error }
    public struct Event: Codable, Sendable, Equatable, Identifiable {
        public var id = UUID()
        public var at: Date
        public var level: Level
        public var area: String
        public var message: String
    }

    public var capacity: Int
    public private(set) var events: [Event] = []

    public init(capacity: Int = 300) { self.capacity = max(10, capacity) }

    public mutating func record(_ level: Level, _ area: String, _ message: String, at: Date = Date()) {
        // Collapse a repeat of the previous event so a failure loop can't flush useful history.
        if let last = events.last, last.area == area, last.message == message, last.level == level {
            events[events.count - 1].at = at
            return
        }
        events.append(Event(at: at, level: level, area: area, message: String(message.prefix(500))))
        if events.count > capacity { events.removeFirst(events.count - capacity) }
    }

    public func export(header: String) -> String {
        let f = ISO8601DateFormatter()
        return ([header] + events.map { "\(f.string(from: $0.at)) [\($0.level.rawValue)] \($0.area): \($0.message)" })
            .joined(separator: "\n")
    }
}
