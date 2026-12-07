import Foundation

/// Why one feed fetch failed, classified so the right fail-safe applies.
public enum FetchFailure: Sendable, Equatable {
    /// Offline, DNS, TLS, timeout, connection lost. Usually our network, not the publisher.
    case network
    /// A web page came back instead of a feed (captive Wi-Fi portal, paywall, CDN challenge).
    case unexpectedContent
    case http(status: Int, retryAfter: TimeInterval?)
    case tooLarge
    case unparseable

    /// True when the failure most likely says nothing about the publisher's feed.
    public var isEnvironmental: Bool { self == .network || self == .unexpectedContent }

    public var label: String {
        switch self {
        case .network: "network unavailable"
        case .unexpectedContent: "got a web page instead of a feed (Wi-Fi login page?)"
        case .http(let s, _): "HTTP \(s)"
        case .tooLarge: "feed larger than 3 MB"
        case .unparseable: "feed could not be read"
        }
    }
}

/// Per-source health, persisted with the cache.
public struct SourceHealth: Codable, Sendable, Equatable {
    public enum PauseReason: String, Codable, Sendable {
        case gone               // HTTP 410: the publisher retired the feed
        case forbidden          // repeated 401/403: we may not fetch it
        case repeatedlyBroken   // weeks of 404s / unreadable content
        public var explanation: String {
            switch self {
            case .gone: "The publisher has removed this feed."
            case .forbidden: "The publisher is refusing access to this feed."
            case .repeatedlyBroken: "This feed has failed for a long time."
            }
        }
    }

    public var etag: String?
    public var lastModified: String?
    public var consecutiveFailures = 0
    public var nextAllowed: Date = .distantPast
    /// Server-mandated wait (Retry-After). A pull-to-refresh never overrides it.
    public var hardNotBefore: Date = .distantPast
    public var lastError: String?
    public var lastSuccess: Date?
    public var paused: PauseReason?

    enum CodingKeys: String, CodingKey {
        case etag, lastModified, consecutiveFailures, nextAllowed, hardNotBefore, lastError, lastSuccess, paused
    }

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        etag = c.lenient(String?.self, .etag, default: nil)
        lastModified = c.lenient(String?.self, .lastModified, default: nil)
        consecutiveFailures = c.lenient(Int.self, .consecutiveFailures, default: 0)
        nextAllowed = c.lenient(Date.self, .nextAllowed, default: .distantPast)
        hardNotBefore = c.lenient(Date.self, .hardNotBefore, default: .distantPast)
        lastError = c.lenient(String?.self, .lastError, default: nil)
        lastSuccess = c.lenient(Date?.self, .lastSuccess, default: nil)
        paused = c.lenient(PauseReason?.self, .paused, default: nil)
    }
}

public enum FetchHealthPolicy {
    public static let maxBackoff: TimeInterval = 6 * 3600
    public static let maxRetryAfter: TimeInterval = 24 * 3600

    /// Whether to contact this feed now. Paused feeds and Retry-After are always respected. A
    /// user-initiated refresh may skip our own backoff for feeds with only a few failures, so a
    /// pull-to-refresh after reconnecting works instantly, without hammering broken feeds.
    public static func shouldFetch(_ h: SourceHealth, now: Date, userInitiated: Bool) -> Bool {
        if h.paused != nil { return false }
        if now < h.hardNotBefore { return false }
        if now >= h.nextAllowed { return true }
        return userInitiated && h.consecutiveFailures < 3
    }

    public static func afterSuccess(_ h: SourceHealth, now: Date, etag: String?, lastModified: String?) -> SourceHealth {
        var n = h
        n.consecutiveFailures = 0
        n.nextAllowed = .distantPast
        n.lastError = nil
        n.lastSuccess = now
        if let etag { n.etag = etag }
        if let lastModified { n.lastModified = lastModified }
        return n
    }

    /// - Parameter othersSucceeded: whether any other feed succeeded in the same refresh. An
    ///   environmental failure only counts against a feed when the network demonstrably worked.
    public static func afterFailure(_ h: SourceHealth, _ failure: FetchFailure, now: Date,
                                    othersSucceeded: Bool, jitter: Double) -> SourceHealth {
        var n = h
        n.lastError = failure.label
        if failure.isEnvironmental && !othersSucceeded {
            // Our connection is down (or a Wi-Fi login page is intercepting). No penalty: when the
            // network returns, every feed must be fetched immediately.
            return n
        }
        n.consecutiveFailures += 1
        switch failure {
        case .http(410, _):
            n.paused = .gone
        case .http(let s, _) where s == 401 || s == 403:
            if n.consecutiveFailures >= 3 { n.paused = .forbidden }
        case .http(let s, let retryAfter) where s == 429 || s == 503:
            let wait = min(maxRetryAfter, max(retryAfter ?? 0, Backoff.delay(attempt: n.consecutiveFailures, base: 600, cap: maxBackoff, jitter: jitter)))
            n.hardNotBefore = now.addingTimeInterval(wait)
        default:
            break
        }
        // ~2 weeks of failures at the backoff cap: stop and tell the user rather than retry forever.
        if n.paused == nil && n.consecutiveFailures >= 60 { n.paused = .repeatedlyBroken }
        n.nextAllowed = now.addingTimeInterval(Backoff.delay(attempt: n.consecutiveFailures, base: 300, cap: maxBackoff, jitter: jitter))
        return n
    }

    /// The user tapped "Try again" on a paused source in Settings > Diagnostics.
    public static func resume(_ h: SourceHealth) -> SourceHealth {
        var n = h
        n.paused = nil
        n.consecutiveFailures = 0
        n.nextAllowed = .distantPast
        n.hardNotBefore = .distantPast
        return n
    }

    /// Parses Retry-After as seconds or an HTTP date.
    public static func retryAfter(_ value: String?, now: Date) -> TimeInterval? {
        guard let v = value?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
        if let s = TimeInterval(v) { return max(0, s) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: v).map { max(0, $0.timeIntervalSince(now)) }
    }

    /// Captive portals and CDN challenges answer feed URLs with HTML.
    public static func looksLikeHTML(contentType: String?, firstBytes: Data) -> Bool {
        if let ct = contentType?.lowercased(), ct.contains("text/html") {
            // Some publishers mislabel valid RSS as text/html; trust the bytes if they say XML.
            return !startsLikeXML(firstBytes)
        }
        let head = String(decoding: firstBytes.prefix(512), as: UTF8.self).lowercased()
        return head.contains("<!doctype html") || head.contains("<html")
    }

    static func startsLikeXML(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(256), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
            .lowercased()
        return head.hasPrefix("<?xml") || head.hasPrefix("<rss") || head.hasPrefix("<feed") || head.hasPrefix("<rdf")
    }
}

/// What the whole refresh tells us, so the UI can be honest about freshness.
public enum FreshnessStatus: Sendable, Equatable {
    case fresh
    case partial(failed: Int, total: Int)          // some sources didn't update
    case stale(since: Date)                        // nothing new for a while, network fine
    case offline(since: Date?)                     // showing cached news
    case captivePortal                             // Wi-Fi needs a login

    public static func evaluate(lastSuccess: Date?, now: Date, networkAvailable: Bool,
                                failures: [FetchFailure], attempted: Int, staleAfter: TimeInterval = 3 * 3600) -> FreshnessStatus {
        if !networkAvailable { return .offline(since: lastSuccess) }
        if attempted > 0 {
            let portal = failures.filter { $0 == .unexpectedContent }.count
            let env = failures.filter(\.isEnvironmental).count
            if portal > 0 && env == attempted { return .captivePortal }
            if env == attempted { return .offline(since: lastSuccess) }
        }
        if let last = lastSuccess, now.timeIntervalSince(last) > staleAfter { return .stale(since: last) }
        if lastSuccess == nil && attempted > 0 && failures.count == attempted { return .offline(since: nil) }
        if !failures.isEmpty && attempted > 0 { return .partial(failed: failures.count, total: attempted) }
        return .fresh
    }

    /// A one-line banner, or nil when everything is fine.
    public func banner(now: Date) -> String? {
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .full
        switch self {
        case .fresh: return nil
        case .partial(let f, let t): return f * 2 >= t ? "\(f) of \(t) sources didn't update. Showing what we have." : nil
        case .stale(let d): return "No new stories since \(rel.localizedString(for: d, relativeTo: now)). Pull to refresh."
        case .offline(let d):
            if let d { return "You're offline. Showing news from \(rel.localizedString(for: d, relativeTo: now))." }
            return "You're offline. New stories will load when you reconnect."
        case .captivePortal: return "This Wi-Fi network needs you to sign in before news can load."
        }
    }
}
