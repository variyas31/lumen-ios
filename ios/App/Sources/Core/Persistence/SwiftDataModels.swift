import Foundation
import SwiftData
import LumenCore

// SwiftData schema (spec §3, §38). Versioned from day one so later changes ship as lightweight or
// custom migrations instead of wiping users' libraries.
//
// Status: defined, not yet wired. Phase 1 persists through LocalStore (atomic JSON) which is proven
// simple and crash-safe; Phase 2 moves articles/stories/library here, and the library syncs through
// the CloudKit private database when the user enables iCloud (all properties optional or defaulted,
// no unique constraints on synced models, as CloudKit requires).

enum LumenSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] {
        [StoredArticle.self, StoredStory.self, StoredSummary.self, SeenRecord.self,
         SavedItem.self, LibraryCollection.self, FollowRecord.self, AssistantActionRecord.self]
    }

    /// Cache (device-only, rebuildable from feeds).
    @Model final class StoredArticle {
        @Attribute(.unique) var id: String
        var feedID: String
        var publisherID: String
        var url: URL
        var title: String
        var excerpt: String?
        var publishedAt: Date
        var updatedAt: Date?
        var languageCode: String?
        var topics: [String]
        var countryCodes: [String]
        var imageURL: URL?
        var simhash: Int64
        /// Corrections propagate: an article marked corrected/retracted invalidates summaries and briefings that used it.
        var stateRaw: String = "active"     // active | updated | corrected | retracted | removed
        init(_ a: Article) {
            id = a.id; feedID = a.feedID; publisherID = a.publisherID; url = a.url; title = a.title; excerpt = a.excerpt
            publishedAt = a.publishedAt; updatedAt = a.updatedAt; languageCode = a.languageCode
            topics = a.topics.map(\.rawValue); countryCodes = a.countryCodes; imageURL = a.imageURL
            simhash = Int64(bitPattern: a.simhash)
        }
    }

    @Model final class StoredStory {
        @Attribute(.unique) var id: String
        var articleIDs: [String]
        var publisherIDs: [String]
        var firstReportedAt: Date
        var lastUpdatedAt: Date
        var topics: [String]
        var countryCodes: [String]
        var representativeTitle: String
        var centroidSimhash: Int64
        init(_ s: Story) {
            id = s.id; articleIDs = s.articleIDs; publisherIDs = Array(s.publisherIDs); firstReportedAt = s.firstReportedAt
            lastUpdatedAt = s.lastUpdatedAt; topics = s.topics.map(\.rawValue); countryCodes = s.countryCodes
            representativeTitle = s.representativeTitle; centroidSimhash = Int64(bitPattern: s.centroidSimhash)
        }
    }

    /// One validated summary per (story, mode, language), keyed so identical work is never repeated.
    @Model final class StoredSummary {
        @Attribute(.unique) var key: String          // storyID|mode|language|sourceHash
        var storyID: String
        var modeRaw: String
        var languageCode: String
        var headline: String
        var body: String
        var engineRaw: String
        var sourceArticleIDs: [String]
        var generatedAt: Date
        var invalidated: Bool = false                // set when any source article is corrected/retracted
        init(key: String, summary s: StorySummary) {
            self.key = key; storyID = s.storyID; modeRaw = s.mode.rawValue; languageCode = s.languageCode
            headline = s.headline; body = s.body; engineRaw = s.engine.rawValue; sourceArticleIDs = s.sourceArticleIDs
            generatedAt = s.generatedAt
        }
    }

    /// What the user saw of a story (powers "What Changed?").
    @Model final class SeenRecord {
        var storyID: String = ""
        var seenAt: Date = Date.distantPast
        var articleIDs: [String] = []
        var figures: [String] = []
        var keyTerms: [String] = []
        init() {}
    }

    // Library (syncable via CloudKit private database when enabled).
    @Model final class SavedItem {
        var storyID: String = ""
        var headline: String = ""
        var url: URL?
        var savedAt: Date = Date()
        var readLater: Bool = false
        var note: String?
        var collection: LibraryCollection?
        init() {}
    }

    @Model final class LibraryCollection {
        var name: String = ""
        var createdAt: Date = Date()
        @Relationship(deleteRule: .nullify, inverse: \SavedItem.collection) var items: [SavedItem]? = []
        init() {}
    }

    @Model final class FollowRecord {
        var kindRaw: String = "topic"              // topic | story | publisher | entity | country
        var key: String = ""
        var notify: Bool = true
        var createdAt: Date = Date()
        init() {}
    }

    /// Local audit history of assistant actions (spec §18).
    @Model final class AssistantActionRecord {
        var at: Date = Date()
        var actionJSON: Data = Data()
        var confirmedByUser: Bool = false
        var undone: Bool = false
        init() {}
    }
}

enum LumenMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [LumenSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

enum PersistenceFactory {
    /// Separate stores: the cache never syncs; the library syncs only when the user turns on iCloud.
    static func container(iCloudSync: Bool) throws -> ModelContainer {
        let cache = ModelConfiguration("Cache",
                                       schema: Schema([LumenSchemaV1.StoredArticle.self, LumenSchemaV1.StoredStory.self,
                                                       LumenSchemaV1.StoredSummary.self, LumenSchemaV1.SeenRecord.self]),
                                       cloudKitDatabase: .none)
        let library = ModelConfiguration("Library",
                                         schema: Schema([LumenSchemaV1.SavedItem.self, LumenSchemaV1.LibraryCollection.self,
                                                         LumenSchemaV1.FollowRecord.self, LumenSchemaV1.AssistantActionRecord.self]),
                                         cloudKitDatabase: iCloudSync ? .automatic : .none)
        return try ModelContainer(for: Schema(versionedSchema: LumenSchemaV1.self),
                                  migrationPlan: LumenMigrationPlan.self, configurations: cache, library)
    }
}
