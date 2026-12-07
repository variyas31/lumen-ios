import Foundation
import LumenCore

/// On-device persistence. JSON snapshots written atomically in Application Support, with
/// corrupt-file eviction (a lesson from Breef: one bad cache entry must never brick launch).
/// The library (bookmarks, collections, follows) moves to SwiftData + CloudKit private database
/// in Phase 4 when iCloud sync is added; the API below stays the same.
actor LocalStore {
    struct Snapshot: Codable, Sendable {
        var schemaVersion = 1
        var savedAt = Date()
        var articles: [Article] = []
        var stories: [Story] = []
        var summaries: [String: StorySummary] = [:]      // key: storyID|mode|lang
        var feedHealth: [String: FeedFetcher.FeedHealth] = [:]
    }
    struct Library: Codable, Sendable {
        var bookmarks: [Bookmark] = []
        var readLater: [String] = []                     // story ids, in queue order
        var seenStoryIDs: Set<String> = []
        var profile = InterestProfile()
        var readingStyle = ReadingStyleModel()
        var prefs = FeedPreferences()
        var onboarded = false
        var userFeeds: [FeedSource] = []
        var aiMode: AIMode = .automatic
        var dna = NewsDNA(name: "My News")
        var seen: [String: SeenVersion] = [:]           // What Changed?
        var lastSessionAt: Date?
        var myWorld = MyWorldLayout()
        var assistantAudit: [ActionAuditEntry] = []
    }
    struct Bookmark: Codable, Sendable, Hashable, Identifiable {
        var id: String { storyID }
        var storyID: String
        var headline: String
        var url: URL
        var savedAt: Date
        var collection: String?
    }

    private let dir: URL
    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("Lumen", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func loadSnapshot() -> Snapshot { load("snapshot.json") ?? Snapshot() }
    func saveSnapshot(_ s: Snapshot) { save(s, "snapshot.json") }
    func loadLibrary() -> Library { load("library.json") ?? Library() }
    func saveLibrary(_ l: Library) { save(l, "library.json") }

    /// Settings > Data & Privacy > Delete reading history / Reset everything.
    func eraseAll() {
        for name in ["snapshot.json", "library.json"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
    }

    private func load<T: Decodable>(_ name: String) -> T? {
        let url = dir.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(T.self, from: data)
        } catch {
            // Corrupt or from an incompatible version: move aside and start clean rather than crash-loop.
            try? FileManager.default.moveItem(at: url, to: dir.appendingPathComponent(name + ".corrupt-\(Int(Date().timeIntervalSince1970))"))
            return nil
        }
    }

    private func save<T: Encodable>(_ value: T, _ name: String) {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: dir.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
