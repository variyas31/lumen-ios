import Foundation
import LumenCore

/// On-device persistence (Application Support/Lumen).
///
/// Fail-safes:
/// - Every write is verified, atomic, and keeps the previous good copy as `.bak` (SafeFileStore).
/// - A corrupt file is quarantined and the backup restored; the app never crash-loops on bad data.
/// - Tolerant decoding: an app update that adds, renames or retypes a field costs that one field,
///   never the user's bookmarks or settings.
/// - Ordered saves: an older library copy can never overwrite a newer one.
/// - Low disk: when free space is under 150 MB the news cache isn't written (it can be rebuilt);
///   the library always is (it's small and irreplaceable).
/// - Bounded growth via RetentionPolicy before every save.
///
/// The library moves to SwiftData + CloudKit in Phase 4 when iCloud sync is added; this API stays.
actor LocalStore {
    struct Snapshot: Codable, Sendable {
        var schemaVersion = 2
        var savedAt = Date()
        var articles: [Article] = []
        var stories: [Story] = []
        var summaries: [String: StorySummary] = [:]      // key: storyID|mode|lang
        var feedHealth: [String: SourceHealth] = [:]

        enum CodingKeys: String, CodingKey { case schemaVersion, savedAt, articles, stories, summaries, feedHealth }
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
        var settings = ReaderSettings()
        var disabledFeedIDs: Set<String> = []
        var userFeedNames: [String: String] = [:]       // publisher id -> name, for feeds added by link

        enum CodingKeys: String, CodingKey {
            case bookmarks, readLater, seenStoryIDs, profile, readingStyle, prefs, onboarded, userFeeds,
                 aiMode, dna, seen, lastSessionAt, myWorld, assistantAudit, settings, disabledFeedIDs, userFeedNames
        }
    }
    struct Bookmark: Codable, Sendable, Hashable, Identifiable {
        var id: String { storyID }
        var storyID: String
        var headline: String
        var url: URL
        var savedAt: Date
        var collection: String?
    }

    static let lowDiskThreshold: Int64 = 150 * 1024 * 1024

    let directory: URL
    private let files: SafeFileStore
    private var lastLibraryGeneration = -1
    private(set) var log: EventLog

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Lumen", isDirectory: true)
        let f = SafeFileStore(directory: dir)
        self.directory = dir
        self.files = f
        self.log = f.load(EventLog.self, name: "events.json").value ?? EventLog()
    }

    // MARK: Load

    func loadSnapshot() -> Snapshot {
        let (value, outcome) = files.load(Snapshot.self, name: "snapshot.json")
        note(outcome, file: "news cache")
        return value ?? Snapshot()
    }

    func loadLibrary() -> Library {
        let (value, outcome) = files.load(Library.self, name: "library.json")
        note(outcome, file: "library")
        return value ?? Library()
    }

    private func note(_ outcome: SafeFileStore.LoadOutcome, file: String) {
        switch outcome {
        case .loaded, .missing: break
        case .recoveredFromBackup(let why): record(.warning, "storage", "\(file) was damaged (\(why)); restored the previous copy")
        case .reset(let why): record(.error, "storage", "\(file) was damaged (\(why)) and no backup was usable; started fresh")
        }
    }

    // MARK: Save

    func saveSnapshot(_ s: Snapshot) {
        if let free = freeSpace(), free < Self.lowDiskThreshold {
            record(.warning, "storage", "Low storage (\(free / 1_048_576) MB free): skipped saving the news cache")
            return
        }
        do {
            try files.save(s, name: "snapshot.json")
            excludeFromBackup("snapshot.json")
        } catch {
            record(.error, "storage", "Couldn't save news cache: \(error)")
        }
    }

    /// - Parameter generation: increases with every change; stale copies are ignored.
    func saveLibrary(_ l: Library, generation: Int) {
        guard generation > lastLibraryGeneration else { return }
        lastLibraryGeneration = generation
        do { try files.save(l, name: "library.json") } catch {
            record(.error, "storage", "Couldn't save your library: \(error)")
        }
    }

    // MARK: Recovery

    /// RecoveryLevel.resetCaches: drop rebuildable data, keep the library.
    func quarantineCaches() {
        files.remove(name: "snapshot.json")
        record(.warning, "recovery", "Cleared the news cache after repeated unclean launches")
    }

    /// Settings > Data & privacy > Reset everything.
    func eraseAll() {
        for name in ["snapshot.json", "library.json", "events.json"] { files.remove(name: name) }
        lastLibraryGeneration = Int.max - 1   // block in-flight saves of the old library
        log = EventLog()
    }

    func allowSavesAfterErase() { lastLibraryGeneration = -1 }

    // MARK: Diagnostics log

    func record(_ level: EventLog.Level, _ area: String, _ message: String) {
        log.record(level, area, message)
        _ = try? files.save(log, name: "events.json")
    }

    func clearLog() {
        log = EventLog()
        files.remove(name: "events.json")
    }

    // MARK: Disk

    nonisolated func freeSpace() -> Int64? {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private func excludeFromBackup(_ name: String) {
        var url = directory.appendingPathComponent(name)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

// MARK: - Tolerant decoding (defined in extensions so the memberwise `init()` defaults survive)

extension LocalStore.Library {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LocalStore.Library()
        self.init()
        bookmarks = c.lenientArray(LocalStore.Bookmark.self, .bookmarks, default: d.bookmarks)
        readLater = c.lenient([String].self, .readLater, default: d.readLater)
        seenStoryIDs = c.lenient(Set<String>.self, .seenStoryIDs, default: d.seenStoryIDs)
        profile = c.lenient(InterestProfile.self, .profile, default: d.profile)
        readingStyle = c.lenient(ReadingStyleModel.self, .readingStyle, default: d.readingStyle)
        prefs = c.lenient(FeedPreferences.self, .prefs, default: d.prefs)
        onboarded = c.lenient(Bool.self, .onboarded, default: d.onboarded)
        userFeeds = c.lenientArray(FeedSource.self, .userFeeds, default: d.userFeeds)
        aiMode = c.lenient(AIMode.self, .aiMode, default: d.aiMode)
        dna = c.lenient(NewsDNA.self, .dna, default: d.dna)
        seen = c.lenientDictionary(SeenVersion.self, .seen, default: d.seen)
        lastSessionAt = c.lenient(Date?.self, .lastSessionAt, default: nil)
        myWorld = c.lenient(MyWorldLayout.self, .myWorld, default: d.myWorld)
        assistantAudit = c.lenientArray(ActionAuditEntry.self, .assistantAudit, default: d.assistantAudit)
        settings = c.lenient(ReaderSettings.self, .settings, default: d.settings)
        disabledFeedIDs = c.lenient(Set<String>.self, .disabledFeedIDs, default: [])
        userFeedNames = c.lenient([String: String].self, .userFeedNames, default: [:])
    }
}

extension LocalStore.Snapshot {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        schemaVersion = c.lenient(Int.self, .schemaVersion, default: 1)
        savedAt = c.lenient(Date.self, .savedAt, default: .distantPast)
        articles = c.lenientArray(Article.self, .articles, default: [])
        stories = c.lenientArray(Story.self, .stories, default: [])
        summaries = c.lenientDictionary(StorySummary.self, .summaries, default: [:])
        // v1 stored health in a different shape; it is safely dropped (feeds are simply re-fetched).
        feedHealth = c.lenientDictionary(SourceHealth.self, .feedHealth, default: [:])
    }
}

// MARK: - Launch history: written synchronously before any risky work

enum LaunchRecorder {
    private static var store: SafeFileStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SafeFileStore(directory: base.appendingPathComponent("Lumen", isDirectory: true))
    }

    static func begin(now: Date = Date()) -> RecoveryLevel {
        var h = store.load(LaunchHistory.self, name: "launch.json").value ?? LaunchHistory()
        let level = LaunchGuard.beginLaunch(&h, now: now)
        _ = try? store.save(h, name: "launch.json")
        return level
    }

    static func markStable(now: Date = Date()) {
        var h = store.load(LaunchHistory.self, name: "launch.json").value ?? LaunchHistory()
        guard h.unfinishedLaunches > 0 else { return }
        LaunchGuard.markStable(&h, now: now)
        _ = try? store.save(h, name: "launch.json")
    }

    static func history() -> LaunchHistory {
        store.load(LaunchHistory.self, name: "launch.json").value ?? LaunchHistory()
    }
}

// MARK: - Settings the user controls (Settings tab). Every field changes real behaviour.

struct ReaderSettings: Codable, Sendable, Equatable {
    enum TextSize: String, Codable, CaseIterable, Sendable { case system, smaller, larger, largest }
    enum Appearance: String, Codable, CaseIterable, Sendable { case system, light, dark }
    enum Photos: String, Codable, CaseIterable, Sendable { case always, wifiOnly, never }
    enum Length: String, Codable, CaseIterable, Sendable { case automatic, short, standard, detailed, bullets, simple }

    // You
    var displayName = ""
    var city = ""
    // Reading
    var textSize: TextSize = .system
    var appearance: Appearance = .system
    var photos: Photos = .always
    var length: Length = .standard           // "60-second read"
    var summaryLanguage = ""                 // "" = same as the iPhone
    var openLinksInApp = true
    var showUpNext = true
    // Feel
    var haptics = true
    var reduceMotion = false
    var showGestureTips = true
    // Alerts
    var alertsForFollowed = false
    var dailyBriefing = false
    var briefingHour = 8
    var briefingMinute = 0
    var quietAtNight = true                  // no alerts 22:00-07:00

    init() {}

    enum CodingKeys: String, CodingKey {
        case displayName, city, textSize, appearance, photos, length, summaryLanguage, openLinksInApp, showUpNext,
             haptics, reduceMotion, showGestureTips, alertsForFollowed, dailyBriefing, briefingHour, briefingMinute, quietAtNight
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ReaderSettings()
        displayName = c.lenient(String.self, .displayName, default: d.displayName)
        city = c.lenient(String.self, .city, default: d.city)
        textSize = c.lenient(TextSize.self, .textSize, default: d.textSize)
        appearance = c.lenient(Appearance.self, .appearance, default: d.appearance)
        photos = c.lenient(Photos.self, .photos, default: d.photos)
        length = c.lenient(Length.self, .length, default: d.length)
        summaryLanguage = c.lenient(String.self, .summaryLanguage, default: d.summaryLanguage)
        openLinksInApp = c.lenient(Bool.self, .openLinksInApp, default: d.openLinksInApp)
        showUpNext = c.lenient(Bool.self, .showUpNext, default: d.showUpNext)
        haptics = c.lenient(Bool.self, .haptics, default: d.haptics)
        reduceMotion = c.lenient(Bool.self, .reduceMotion, default: d.reduceMotion)
        showGestureTips = c.lenient(Bool.self, .showGestureTips, default: d.showGestureTips)
        alertsForFollowed = c.lenient(Bool.self, .alertsForFollowed, default: d.alertsForFollowed)
        dailyBriefing = c.lenient(Bool.self, .dailyBriefing, default: d.dailyBriefing)
        briefingHour = c.lenient(Int.self, .briefingHour, default: d.briefingHour)
        briefingMinute = c.lenient(Int.self, .briefingMinute, default: d.briefingMinute)
        quietAtNight = c.lenient(Bool.self, .quietAtNight, default: d.quietAtNight)
    }

    var summaryMode: SummaryMode? {
        switch length {
        case .automatic: nil
        case .short: .ultra
        case .standard: .standard
        case .detailed: .detailed
        case .bullets: .bullets
        case .simple: .simple
        }
    }
}
