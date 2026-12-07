import Foundation
import LumenCore

/// Fetches feeds directly from publishers. No servers of ours are involved.
/// - Conditional GET (ETag / Last-Modified) so unchanged feeds cost a few hundred bytes.
/// - Hard limits: 15 s timeout, 3 MB body, 4 concurrent hosts, honest User-Agent.
/// - Exponential backoff per feed after failures, persisted in `FeedHealth`.
actor FeedFetcher {
    struct Validators: Codable, Sendable { var etag: String?; var lastModified: String? }
    struct FeedHealth: Codable, Sendable {
        var validators = Validators()
        var consecutiveFailures = 0
        var nextAllowed: Date = .distantPast
        var lastError: String?
    }
    enum Outcome: Sendable { case updated(ParsedFeed), notModified, skipped, failed(String) }

    private let session: URLSession
    private(set) var health: [String: FeedHealth]
    private let maxBytes = 3 * 1024 * 1024

    init(health: [String: FeedHealth] = [:]) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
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

    func fetch(_ feed: FeedSource, now: Date = Date(), lowData: Bool) async -> Outcome {
        var h = health[feed.id] ?? FeedHealth()
        guard now >= h.nextAllowed else { return .skipped }
        var request = URLRequest(url: feed.url)
        // Feeds are small and always allowed; images obey Low Data Mode separately (ImageLoader).
        if let e = h.validators.etag { request.setValue(e, forHTTPHeaderField: "If-None-Match") }
        if let m = h.validators.lastModified { request.setValue(m, forHTTPHeaderField: "If-Modified-Since") }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 304 { succeed(&h, http); health[feed.id] = h; return .notModified }
            guard (200..<300).contains(http.statusCode) else { throw URLError(.init(rawValue: http.statusCode)) }
            var data = Data()
            data.reserveCapacity(64 * 1024)
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { throw URLError(.dataLengthExceedsMaximum) }
            }
            let parsed = try FeedParser.parse(data)
            succeed(&h, http)
            health[feed.id] = h
            return .updated(parsed)
        } catch {
            h.consecutiveFailures += 1
            h.lastError = String(describing: error)
            // 5 min, 10, 20, ... capped at 6 h.
            let backoff = min(6 * 3600, 300 * pow(2, Double(h.consecutiveFailures - 1)))
            h.nextAllowed = now.addingTimeInterval(backoff)
            health[feed.id] = h
            return .failed(h.lastError ?? "error")
        }
    }

    private func succeed(_ h: inout FeedHealth, _ http: HTTPURLResponse) {
        h.consecutiveFailures = 0
        h.lastError = nil
        h.nextAllowed = .distantPast
        if let e = http.value(forHTTPHeaderField: "ETag") { h.validators.etag = e }
        if let m = http.value(forHTTPHeaderField: "Last-Modified") { h.validators.lastModified = m }
    }

    /// Fetches many feeds with bounded concurrency.
    func fetchAll(_ feeds: [FeedSource], lowData: Bool, maxConcurrent: Int = 4) async -> [(FeedSource, Outcome)] {
        await withTaskGroup(of: (FeedSource, Outcome).self) { group in
            var results: [(FeedSource, Outcome)] = []
            var iterator = feeds.makeIterator()
            for _ in 0..<maxConcurrent {
                guard let f = iterator.next() else { break }
                group.addTask { (f, await self.fetch(f, lowData: lowData)) }
            }
            while let r = await group.next() {
                results.append(r)
                if let f = iterator.next() { group.addTask { (f, await self.fetch(f, lowData: lowData)) } }
            }
            return results
        }
    }
}
