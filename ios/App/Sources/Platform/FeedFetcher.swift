import Foundation
import LumenCore

/// Fetches feeds directly from publishers. No servers of ours are involved.
///
/// Fail-safes:
/// - Conditional GET (ETag / Last-Modified): unchanged feeds cost a few hundred bytes.
/// - Hard limits: 15 s per request (10 s in background), 3 MB body, 4 feeds at once, 2 per host.
/// - Captive-portal detection: an HTML page instead of XML is not blamed on the publisher.
/// - Two-phase health update: when *every* feed fails with a network error we're offline, so no
///   feed is penalised and all of them are retried the moment the connection returns.
/// - Per-feed exponential backoff with jitter; Retry-After honoured; 410 Gone / repeated 403
///   pause a feed and surface it in Settings > Diagnostics instead of retrying forever.
/// - Deadline: stops starting new fetches when the background budget runs out.
actor FeedFetcher {
    enum Outcome: Sendable { case updated(ParsedFeed), notModified, skipped, failed(FetchFailure) }

    private let session: URLSession
    private(set) var health: [String: SourceHealth]
    private let maxBytes = 3 * 1024 * 1024

    init(health: [String: SourceHealth] = [:]) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        config.requestCachePolicy = .reloadIgnoringLocalCacheData   // we manage validators ourselves
        config.httpAdditionalHeaders = [
            "User-Agent": "Lumen/0.1 (iOS feed reader)",
            "Accept": "application/rss+xml, application/atom+xml, application/xml;q=0.9, text/xml;q=0.8",
        ]
        session = URLSession(configuration: config)
        self.health = health
    }

    /// Settings > Diagnostics > "Try again" on a paused feed.
    func resume(_ feedID: String) {
        if let h = health[feedID] { health[feedID] = FetchHealthPolicy.resume(h) }
    }

    func forget(except liveIDs: Set<String>) {
        health = health.filter { liveIDs.contains($0.key) }
    }

    private struct Raw: Sendable {
        var outcome: Outcome
        var etag: String?
        var lastModified: String?
    }

    nonisolated private func fetchRaw(_ feed: FeedSource, validators: SourceHealth, timeout: TimeInterval) async -> Raw {
        var request = URLRequest(url: feed.url, timeoutInterval: timeout)
        if let e = validators.etag { request.setValue(e, forHTTPHeaderField: "If-None-Match") }
        if let m = validators.lastModified { request.setValue(m, forHTTPHeaderField: "If-Modified-Since") }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { return Raw(outcome: .failed(.network)) }
            let etag = http.value(forHTTPHeaderField: "ETag")
            let lastModified = http.value(forHTTPHeaderField: "Last-Modified")
            if http.statusCode == 304 { return Raw(outcome: .notModified, etag: etag, lastModified: lastModified) }
            guard (200..<300).contains(http.statusCode) else {
                let ra = FetchHealthPolicy.retryAfter(http.value(forHTTPHeaderField: "Retry-After"), now: Date())
                return Raw(outcome: .failed(.http(status: http.statusCode, retryAfter: ra)))
            }
            if http.expectedContentLength > Int64(maxBytes) { return Raw(outcome: .failed(.tooLarge)) }
            var data = Data()
            data.reserveCapacity(64 * 1024)
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { return Raw(outcome: .failed(.tooLarge)) }
                if Task.isCancelled { return Raw(outcome: .failed(.network)) }
            }
            if FetchHealthPolicy.looksLikeHTML(contentType: http.value(forHTTPHeaderField: "Content-Type"), firstBytes: data.prefix(512)) {
                return Raw(outcome: .failed(.unexpectedContent))
            }
            guard let parsed = try? FeedParser.parse(data) else { return Raw(outcome: .failed(.unparseable)) }
            return Raw(outcome: .updated(parsed), etag: etag, lastModified: lastModified)
        } catch {
            return Raw(outcome: .failed(.network))
        }
    }

    /// Fetches many feeds with bounded concurrency, then updates health with the full picture.
    func fetchAll(_ feeds: [FeedSource], userInitiated: Bool, background: Bool, deadline: Date,
                  maxConcurrent: Int = 4) async -> [(FeedSource, Outcome)] {
        let now = Date()
        let timeout: TimeInterval = background ? 10 : 15
        var skipped: [(FeedSource, Outcome)] = []
        var due: [(FeedSource, SourceHealth)] = []
        for f in feeds {
            let h = health[f.id] ?? SourceHealth()
            if FetchHealthPolicy.shouldFetch(h, now: now, userInitiated: userInitiated) { due.append((f, h)) }
            else { skipped.append((f, .skipped)) }
        }

        let raws: [(FeedSource, Raw)] = await withTaskGroup(of: (FeedSource, Raw).self) { group in
            var results: [(FeedSource, Raw)] = []
            var iterator = due.makeIterator()
            func next() -> Bool {
                guard Date() < deadline, let item = iterator.next() else { return false }
                let f = item.0, h = item.1
                group.addTask { (f, await self.fetchRaw(f, validators: h, timeout: timeout)) }
                return true
            }
            for _ in 0..<maxConcurrent { if !next() { break } }
            while let r = await group.next() {
                results.append(r)
                _ = next()
            }
            return results
        }

        let succeeded = raws.contains { r in
            switch r.1.outcome { case .updated, .notModified: true; default: false }
        }
        let finished = Date()
        var out = skipped
        for (feed, raw) in raws {
            let h = health[feed.id] ?? SourceHealth()
            switch raw.outcome {
            case .updated, .notModified:
                health[feed.id] = FetchHealthPolicy.afterSuccess(h, now: finished, etag: raw.etag, lastModified: raw.lastModified)
            case .failed(let failure):
                health[feed.id] = FetchHealthPolicy.afterFailure(h, failure, now: finished, othersSucceeded: succeeded,
                                                                 jitter: Double.random(in: 0...1))
            case .skipped:
                break
            }
            out.append((feed, raw.outcome))
        }
        // Feeds never started because the deadline passed are reported as skipped, unpenalised.
        let started = Set(raws.map { $0.0.id })
        for (f, _) in due where !started.contains(f.id) { out.append((f, .skipped)) }
        return out
    }
}
