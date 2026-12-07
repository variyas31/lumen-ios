import WidgetKit
import SwiftUI
import LumenCore

// Home Screen (small/medium/large), Lock Screen (rectangular/inline) and StandBy (small, full-colour
// or vibrant). Reads the payload the app writes to the App Group after each refresh; never fetches
// itself, so widgets cost no network or AI work.

struct HeadlineItem: Codable, Hashable { let id: String; let headline: String; let publisher: String; let topic: String?; let updated: Date }

struct HeadlinesEntry: TimelineEntry { let date: Date; let items: [HeadlineItem] }

struct HeadlinesProvider: TimelineProvider {
    static var appGroup: String { Bundle.main.object(forInfoDictionaryKey: "LumenAppGroup") as? String ?? "" }

    /// Free Apple ID builds have no App Group. Instead of a dead widget, fetch the bundled *verified*
    /// feeds directly (a few KB with no AI), group duplicates and rank by breadth of coverage.
    /// Not personalised: personalisation lives in the app's private storage.
    static func fetchDirect() async -> [HeadlineItem] {
        guard let url = Bundle.main.url(forResource: "feed_catalogue", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalogue = try? JSONDecoder().decode(WidgetCatalogue.self, from: data) else { return [] }
        let names = Dictionary(catalogue.publishers.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let feeds = catalogue.feeds.filter { $0.isFetchable(releaseBuild: true) }.prefix(4)
        let builder = ArticleBuilder()
        var articles: [Article] = []
        // Fetch in parallel with short per-request timeouts; one slow publisher can't stall the widget.
        let parsedFeeds: [(FeedSource, ParsedFeed)] = await withTaskGroup(of: (FeedSource, ParsedFeed)?.self) { group in
            for feed in feeds {
                group.addTask {
                    var req = URLRequest(url: feed.url, timeoutInterval: 6)
                    req.setValue("Lumen/0.1 (iOS widget)", forHTTPHeaderField: "User-Agent")
                    guard let result = try? await URLSession.shared.data(for: req), result.0.count < 3 << 20,
                          let parsed = try? FeedParser.parse(result.0) else { return nil }
                    return (feed, parsed)
                }
            }
            var out: [(FeedSource, ParsedFeed)] = []
            for await r in group { if let r { out.append(r) } }
            return out
        }
        for (feed, parsed) in parsedFeeds {
            articles += builder.build(entries: parsed.entries, feed: feed, feedLanguage: parsed.language, now: Date())
        }
        var clusterer = StoryClusterer()
        clusterer.add(articles)
        let byID = Dictionary(articles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return clusterer.stories
            .sorted { (FeedRanker.importance($0), $0.lastUpdatedAt) > (FeedRanker.importance($1), $1.lastUpdatedAt) }
            .prefix(8)
            .map { s in
                let pub = s.articleIDs.first.flatMap { byID[$0]?.publisherID } ?? ""
                return HeadlineItem(id: s.id, headline: s.representativeTitle, publisher: names[pub] ?? pub,
                                    topic: s.topics.first?.rawValue, updated: s.lastUpdatedAt)
            }
    }

    func load() -> [HeadlineItem] {
        guard let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroup),
              let data = try? Data(contentsOf: dir.appendingPathComponent("widget_headlines.json")),
              let items = try? JSONDecoder().decode([HeadlineItem].self, from: data) else { return [] }
        return items
    }
    func placeholder(in context: Context) -> HeadlinesEntry {
        HeadlinesEntry(date: .now, items: [HeadlineItem(id: "p", headline: "Your top stories appear here", publisher: "Lumen", topic: nil, updated: .now)])
    }
    func getSnapshot(in context: Context, completion: @escaping (HeadlinesEntry) -> Void) {
        completion(HeadlinesEntry(date: .now, items: load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<HeadlinesEntry>) -> Void) {
        #if FREE_PROVISIONING
        nonisolated(unsafe) let done = completion   // WidgetKit's completion handler predates Sendable annotations
        Task {
            // Fail-safes: the whole fetch is capped at 12 s (WidgetKit gives extensions little
            // time), and a failed fetch shows the last good headlines instead of an empty widget,
            // then retries in 15 minutes rather than an hour.
            let fetched = (try? await withTimeout(seconds: 12) { await Self.fetchDirect() }) ?? []
            if !fetched.isEmpty { Self.saveLastGood(fetched) }
            done(Self.timeline(fetched.isEmpty ? Self.lastGood() : fetched, retrySoon: fetched.isEmpty))
        }
        #else
        let items = load()
        completion(Self.timeline(items.isEmpty ? Self.lastGood() : items, retrySoon: items.isEmpty))
        if !items.isEmpty { Self.saveLastGood(items) }
        #endif
    }

    static func saveLastGood(_ items: [HeadlineItem]) {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: "lastGoodHeadlines") }
    }

    static func lastGood() -> [HeadlineItem] {
        guard let data = UserDefaults.standard.data(forKey: "lastGoodHeadlines"),
              let items = try? JSONDecoder().decode([HeadlineItem].self, from: data) else { return [] }
        // Older than a day is worse than nothing for news.
        return items.filter { Date().timeIntervalSince($0.updated) < 86_400 }
    }

    static func timeline(_ items: [HeadlineItem], retrySoon: Bool = false) -> Timeline<HeadlinesEntry> {
        // Rotate through the top stories every 20 minutes; the app reloads timelines after each refresh.
        let entries = (0..<max(1, min(4, items.count))).map { i in
            HeadlinesEntry(date: Date().addingTimeInterval(Double(i) * 1200), items: Array(items.dropFirst(i)) + Array(items.prefix(i)))
        }
        return Timeline(entries: entries, policy: .after(Date().addingTimeInterval(retrySoon ? 900 : 3600)))
    }
}

struct HeadlinesWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: HeadlinesEntry

    var body: some View {
        switch family {
        case .accessoryInline:
            Text(entry.items.first?.headline ?? "No new stories")
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Text("Top story").font(.caption2.weight(.semibold)).widgetAccentable()
                Text(entry.items.first?.headline ?? "No new stories").font(.system(.headline).weight(.bold).width(.condensed)).lineLimit(3)
            }
        case .systemSmall:
            VStack(alignment: .leading, spacing: 6) {
                Text("Lumen").font(.caption.weight(.bold).width(.condensed)).foregroundStyle(.secondary)
                Text(entry.items.first?.headline ?? "Open Lumen to load today's news")
                    .font(.system(.headline).weight(.bold).width(.condensed)).lineLimit(5)
                Spacer(minLength: 0)
                if let p = entry.items.first?.publisher { Text(p).font(.caption2).foregroundStyle(.secondary) }
            }
            .widgetURL(entry.items.first.map { URL(string: "lumen://story/\($0.id)")! })
        default:
            VStack(alignment: .leading, spacing: 10) {
                Text("Lumen").font(.caption.weight(.bold).width(.condensed)).foregroundStyle(.secondary)
                ForEach(entry.items.prefix(family == .systemLarge ? 6 : 3), id: \.self) { item in
                    Link(destination: URL(string: "lumen://story/\(item.id)")!) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.headline).font(.system(.subheadline).weight(.bold).width(.condensed)).lineLimit(2)
                            Text("\(item.publisher), \(item.updated, style: .relative)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct HeadlinesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.lumen.headlines", provider: HeadlinesProvider()) { entry in
            HeadlinesWidgetView(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Top stories")
        .description("Your most important stories, refreshed on your iPhone.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline])
    }
}

@main
struct LumenWidgetBundle: WidgetBundle {
    var body: some Widget { HeadlinesWidget() }
}

private struct WidgetCatalogue: Decodable {
    struct Pub: Decodable { let id: String; let name: String }
    let publishers: [Pub]
    let feeds: [FeedSource]
}
