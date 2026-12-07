import Foundation

// MARK: - Sources and permissions

/// Documented editorial attributes of a publisher. These are facts with evidence links,
/// never a computed "bias" or "credibility" score.
public struct Publisher: Codable, Hashable, Sendable, Identifiable {
    public enum Ownership: String, Codable, Sendable {
        case publicBroadcaster, stateOwned, listedCompany, privateCompany
        case nonprofit, cooperative, governmentBody, academic, wireService
    }

    public var id: String              // stable slug, e.g. "us-federal-reserve"
    public var name: String
    public var homepage: URL
    public var countryCode: String?     // ISO 3166-1 alpha-2
    public var ownership: Ownership?
    public var ownershipEvidence: URL?
    public var correctionsPolicy: URL?
    public var isOfficialSource: Bool

    public init(id: String, name: String, homepage: URL, countryCode: String? = nil,
                ownership: Ownership? = nil, ownershipEvidence: URL? = nil,
                correctionsPolicy: URL? = nil, isOfficialSource: Bool = false) {
        self.id = id; self.name = name; self.homepage = homepage; self.countryCode = countryCode
        self.ownership = ownership; self.ownershipEvidence = ownershipEvidence
        self.correctionsPolicy = correctionsPolicy; self.isOfficialSource = isOfficialSource
    }
}

/// What we are allowed to do with a source's content. The app enforces these at every step:
/// a feed without `aiProcessing` is shown with the publisher's own text only, never summarised.
public struct ContentPermissions: Codable, Hashable, Sendable {
    public var displayHeadline: Bool
    public var displayExcerpt: Bool
    public var aiProcessing: Bool
    public var displayImages: Bool
    public var offlineCaching: Bool
    public var maxSummaryWords: Int?

    public init(displayHeadline: Bool, displayExcerpt: Bool, aiProcessing: Bool,
                displayImages: Bool, offlineCaching: Bool, maxSummaryWords: Int? = nil) {
        self.displayHeadline = displayHeadline; self.displayExcerpt = displayExcerpt
        self.aiProcessing = aiProcessing; self.displayImages = displayImages
        self.offlineCaching = offlineCaching; self.maxSummaryWords = maxSummaryWords
    }

    /// Feeds the user adds themselves (OPML / URL). Like any feed reader, the user directs
    /// fetching for personal reading; on-device summaries are a personal reading aid.
    public static let userAdded = ContentPermissions(displayHeadline: true, displayExcerpt: true,
                                                     aiProcessing: true, displayImages: true,
                                                     offlineCaching: true)
    public static let headlineOnly = ContentPermissions(displayHeadline: true, displayExcerpt: false,
                                                        aiProcessing: false, displayImages: false,
                                                        offlineCaching: false)
}

public enum LicenceStatus: String, Codable, Sendable {
    /// Verified permission (contract, open licence, public domain). May ship enabled.
    case verified
    /// Plausibly permitted but not yet reviewed. Must not ship enabled in release builds.
    case needsLegalReview
    /// Publisher terms restrict commercial reuse. Only reachable if the user adds it themselves.
    case userAddOnly
}

public struct FeedSource: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case rss, atom }
    public enum Origin: String, Codable, Sendable { case catalogue, userAdded }

    public var id: String
    public var publisherID: String
    public var url: URL
    public var kind: Kind
    public var languageCode: String?
    public var countryCode: String?
    public var topicHint: Topic?
    public var licence: LicenceStatus
    public var licenceEvidence: URL?
    public var permissions: ContentPermissions
    public var origin: Origin
    public var attribution: String

    public init(id: String, publisherID: String, url: URL, kind: Kind, languageCode: String? = nil,
                countryCode: String? = nil, topicHint: Topic? = nil, licence: LicenceStatus,
                licenceEvidence: URL? = nil, permissions: ContentPermissions,
                origin: Origin = .catalogue, attribution: String = "") {
        self.id = id; self.publisherID = publisherID; self.url = url; self.kind = kind
        self.languageCode = languageCode; self.countryCode = countryCode; self.topicHint = topicHint
        self.licence = licence; self.licenceEvidence = licenceEvidence; self.permissions = permissions
        self.origin = origin; self.attribution = attribution
    }

    /// Whether the app may fetch this feed in the given build.
    public func isFetchable(releaseBuild: Bool) -> Bool {
        switch (origin, licence) {
        case (.userAdded, _): return true
        case (.catalogue, .verified): return true
        case (.catalogue, .needsLegalReview): return !releaseBuild
        case (.catalogue, .userAddOnly): return false
        }
    }
}

// MARK: - Topics

public enum Topic: String, Codable, CaseIterable, Sendable {
    case world, politics, business, economy, technology, science, health
    case climate, sport, culture, entertainment, local

    /// Sensitive topics are never used for anything except the user's own ranking.
    public var isSensitive: Bool { self == .politics || self == .health }
}

// MARK: - Articles and stories

public struct Article: Codable, Hashable, Sendable, Identifiable {
    public var id: String               // sha256-ish stable id from canonical URL (see ArticleID)
    public var feedID: String
    public var publisherID: String
    public var url: URL
    public var title: String
    public var excerpt: String?          // publisher-provided description, if permitted
    public var author: String?
    public var publishedAt: Date
    public var updatedAt: Date?
    public var languageCode: String?
    public var countryCodes: [String]
    public var topics: [Topic]
    public var imageURL: URL?
    public var simhash: UInt64

    public init(id: String, feedID: String, publisherID: String, url: URL, title: String,
                excerpt: String? = nil, author: String? = nil, publishedAt: Date, updatedAt: Date? = nil,
                languageCode: String? = nil, countryCodes: [String] = [], topics: [Topic] = [],
                imageURL: URL? = nil, simhash: UInt64) {
        self.id = id; self.feedID = feedID; self.publisherID = publisherID; self.url = url
        self.title = title; self.excerpt = excerpt; self.author = author; self.publishedAt = publishedAt
        self.updatedAt = updatedAt; self.languageCode = languageCode; self.countryCodes = countryCodes
        self.topics = topics; self.imageURL = imageURL; self.simhash = simhash
    }

    /// Text available for analysis: headline + excerpt. Never includes scraped page bodies.
    public var analysableText: String {
        [title, excerpt].compactMap { $0 }.joined(separator: ". ")
    }
}

/// An event made of one or more articles from (ideally) several publishers.
public struct Story: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var articleIDs: [String]
    public var publisherIDs: Set<String>
    public var firstReportedAt: Date
    public var lastUpdatedAt: Date
    public var topics: [Topic]
    public var countryCodes: [String]
    public var representativeTitle: String
    public var centroidSimhash: UInt64

    public var sourceCount: Int { articleIDs.count }
    public var publisherCount: Int { publisherIDs.count }
}

// MARK: - Summaries

public enum SummaryMode: String, Codable, CaseIterable, Sendable {
    case ultra, standard, detailed, bullets, simple

    public var targetWords: Int {
        switch self {
        case .ultra: 20
        case .standard: 60
        case .detailed: 140
        case .bullets: 60
        case .simple: 60
        }
    }
}

public enum ClaimKind: String, Codable, Sendable {
    case confirmed, official, allegation, developing, opinion, prediction, estimate, analysis, disputed, unverified
}

public enum SummaryEngine: String, Codable, Sendable {
    case publisherText       // publisher's own excerpt, unmodified
    case extractive          // selected source sentences, on-device, no generation
    case onDeviceModel       // Apple Foundation Models on-device
    case privateCloudCompute // Apple PCC, opt-in only
}

public struct StorySummary: Codable, Hashable, Sendable {
    public var storyID: String
    public var mode: SummaryMode
    public var languageCode: String
    public var headline: String
    public var body: String
    public var engine: SummaryEngine
    public var sourceArticleIDs: [String]
    public var generatedAt: Date
    public var factCheck: FactCheckReport

    public init(storyID: String, mode: SummaryMode, languageCode: String, headline: String, body: String,
                engine: SummaryEngine, sourceArticleIDs: [String], generatedAt: Date, factCheck: FactCheckReport) {
        self.storyID = storyID; self.mode = mode; self.languageCode = languageCode; self.headline = headline
        self.body = body; self.engine = engine; self.sourceArticleIDs = sourceArticleIDs
        self.generatedAt = generatedAt; self.factCheck = factCheck
    }

    public var wordCount: Int { body.split(whereSeparator: { $0.isWhitespace }).count }
    /// Shown to the user on every AI-produced summary.
    public var isAIGenerated: Bool { engine == .onDeviceModel || engine == .privateCloudCompute }
}
