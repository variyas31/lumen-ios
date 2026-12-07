import Foundation
import LumenCore

/// Deterministic mode for UI and screenshot tests. Turned on only by launch arguments that XCUITest
/// passes, and compiled only into debug builds: the App Store build cannot enter it.
///
///   -UITestMode               fixture news, no network, nothing read from or written to disk
///   -UITestOnboarding         start at onboarding instead of the feed
///   -UITestAppearance dark    force light or dark
///   -UITestNoTips             skip the gesture tips sheet
///   -UITestEmpty              no stories (empty-state screenshots)
enum TestMode {
    #if DEBUG
    static let args = ProcessInfo.processInfo.arguments
    static let isOn = args.contains("-UITestMode")
    #else
    static let isOn = false
    static let args: [String] = []
    #endif
    static var showsOnboarding: Bool { isOn && args.contains("-UITestOnboarding") }
    static var isEmpty: Bool { isOn && args.contains("-UITestEmpty") }
    static var hidesTips: Bool { isOn && args.contains("-UITestNoTips") }
    static var appearance: ReaderSettings.Appearance? {
        guard isOn, let i = args.firstIndex(of: "-UITestAppearance"), i + 1 < args.count else { return nil }
        return ReaderSettings.Appearance(rawValue: args[i + 1])
    }

    /// A library as if the user had finished onboarding: three topics, home country GB.
    static func library() -> LocalStore.Library {
        var lib = LocalStore.Library()
        lib.onboarded = !showsOnboarding
        lib.prefs.followedTopics = [Topic.technology.rawValue, Topic.science.rawValue, Topic.business.rawValue]
        lib.prefs.homeCountries = ["GB"]
        lib.aiMode = .disabled                    // extractive summaries: identical on every simulator
        lib.settings.showGestureTips = !hidesTips
        lib.settings.displayName = "Sam"
        if let a = appearance { lib.settings.appearance = a }
        return lib
    }

    // MARK: Fixture feeds (example.com addresses, never fetched)

    static let publishersJSON = """
    [{"id":"fx-daily","name":"Example Daily","homepage":"https://example.com","countryCode":"GB","isOfficialSource":false},
     {"id":"fx-times","name":"Sample Times","homepage":"https://example.org","countryCode":"US","isOfficialSource":false},
     {"id":"fx-wire","name":"Demo Wire","homepage":"https://example.net","countryCode":"GB","ownership":"wireService","isOfficialSource":false}]
    """

    static func feed(_ id: String, _ publisher: String) -> String {
        """
        {"id":"\(id)","publisherID":"\(publisher)","url":"https://example.com/\(id).xml","kind":"rss","languageCode":"en",
         "countryCode":"GB","licence":"verified","origin":"catalogue","attribution":"Test fixture",
         "permissions":{"displayHeadline":true,"displayExcerpt":true,"aiProcessing":true,"displayImages":false,"offlineCaching":true,"maxSummaryWords":60}}
        """
    }

    /// (headline, excerpt, minutes ago) per outlet. The same event is told three ways so clustering has work to do.
    static let items: [String: [(String, String, Int)]] = [
        "fx-daily": [
            ("Apple unveils new iPhone with folding display", "Apple has introduced a foldable iPhone with a 7.6-inch inner screen and a hinge it says will last for years of daily use. The company said the phone opens to a tablet-sized display and folds to fit a pocket. Prices start higher than any previous iPhone.", 25),
            ("Scientists detect water vapour on distant exoplanet", "Astronomers using a space telescope say they have found clear signs of water vapour in the atmosphere of a planet orbiting a nearby star. The planet is larger than Earth and orbits within its star's habitable zone. Further observations are planned next year.", 70),
            ("Central bank holds interest rates steady", "The central bank left its main interest rate unchanged on Thursday, citing slowing inflation and a cooling labour market. Policymakers said they would watch wage growth closely before deciding on any cut. Markets had widely expected the decision.", 110),
            ("Heavy rain brings flooding to northern towns", "Several towns in the north were flooded overnight after two days of heavy rain. Emergency services rescued dozens of residents and rail lines were closed. Forecasters expect drier weather from Sunday.", 160),
        ],
        "fx-times": [
            ("Apple's first foldable iPhone arrives with 7.6-inch screen", "Apple's new foldable iPhone opens into a 7.6-inch display. The company claims the hinge has been tested for hundreds of thousands of folds. It will go on sale next month in most countries.", 40),
            ("Interest rates unchanged as inflation eases", "Interest rates were held at their current level as inflation continued to ease. The bank's governor said a cut was possible next year if price growth keeps slowing. Mortgage lenders said fixed rates are likely to stay flat.", 95),
            ("Electric car sales hit record high", "Sales of electric cars reached a record share of new registrations last month, industry figures show. Cheaper models and more charging points were credited for the rise. Petrol car sales fell for the fifth month in a row.", 210),
            ("New treatment slows memory loss in early trial", "A new drug slowed memory decline in people with early Alzheimer's disease in a small trial, researchers report. The effect was modest and larger studies are needed. Side effects were mostly mild.", 260),
        ],
        "fx-wire": [
            ("Foldable iPhone launched by Apple", "Apple launched its first foldable iPhone on Tuesday. The device has a 7.6-inch inner display and a smaller outer screen. Analysts said demand will depend on price and durability.", 30),
            ("Water vapour found in atmosphere of exoplanet", "Water vapour has been found in the atmosphere of an exoplanet about 110 light years away, a team of astronomers said. The finding was made with a space telescope. The planet is not thought to be habitable for humans.", 80),
            ("Cup final: late goal settles thriller", "A goal in the final minute decided a dramatic cup final in front of a sell-out crowd. The winners came from behind twice. Their manager called it the best night of his career.", 300),
        ],
    ]

    /// RSS for one fixture feed, dated relative to now so "Latest" and "last 24 hours" stay meaningful.
    static func rss(_ feedID: String, now: Date) -> Data {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let entries = (items[feedID] ?? []).enumerated().map { i, item in
            """
            <item><title>\(esc(item.0))</title><link>https://example.com/\(feedID)/\(i)</link>
            <guid>\(feedID)-\(i)</guid><description>\(esc(item.1))</description>
            <pubDate>\(f.string(from: now.addingTimeInterval(-Double(item.2) * 60)))</pubDate></item>
            """
        }.joined(separator: "\n")
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel><title>\(feedID)</title>
        <link>https://example.com</link><language>en</language>\(entries)</channel></rss>
        """.utf8)
    }

    static func catalogue() -> (feeds: [FeedSource], publishers: [Publisher]) {
        let dec = JSONDecoder()
        let pubs = (try? dec.decode([Publisher].self, from: Data(publishersJSON.utf8))) ?? []
        let feedsJSON = "[" + [feed("fx-daily", "fx-daily"), feed("fx-times", "fx-times"), feed("fx-wire", "fx-wire")].joined(separator: ",") + "]"
        let feeds = (try? dec.decode([FeedSource].self, from: Data(feedsJSON.utf8))) ?? []
        return (feeds, pubs)
    }

    /// Stands in for the network: every fixture feed returns its RSS, parsed by the real parser.
    static func fetch(_ feeds: [FeedSource], now: Date) -> [(FeedSource, FeedFetcher.Outcome)] {
        guard !isEmpty else { return [] }
        return feeds.map { feed in
            if let parsed = try? FeedParser.parse(rss(feed.id, now: now)) { return (feed, .updated(parsed)) }
            return (feed, .failed(.unparseable))
        }
    }
}
