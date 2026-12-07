import WidgetKit
import SwiftUI

// Home Screen (small/medium/large), Lock Screen (rectangular/inline) and StandBy (small, full-colour
// or vibrant). Reads the payload the app writes to the App Group after each refresh; never fetches
// itself, so widgets cost no network or AI work.

struct HeadlineItem: Codable, Hashable { let id: String; let headline: String; let publisher: String; let topic: String?; let updated: Date }

struct HeadlinesEntry: TimelineEntry { let date: Date; let items: [HeadlineItem] }

struct HeadlinesProvider: TimelineProvider {
    static let appGroup = "group.app.lumen"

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
        // Rotate through the top stories every 20 minutes; the app reloads timelines after each refresh.
        let items = load()
        let entries = (0..<max(1, min(4, items.count))).map { i in
            HeadlinesEntry(date: Date().addingTimeInterval(Double(i) * 1200), items: Array(items.dropFirst(i)) + Array(items.prefix(i)))
        }
        completion(Timeline(entries: entries, policy: .after(Date().addingTimeInterval(3600))))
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
                Text(entry.items.first?.headline ?? "No new stories").font(.system(.headline, design: .serif)).lineLimit(3)
            }
        case .systemSmall:
            VStack(alignment: .leading, spacing: 6) {
                Text("LUMEN").font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.secondary)
                Text(entry.items.first?.headline ?? "Open Lumen to load today's news")
                    .font(.system(.headline, design: .serif)).lineLimit(5)
                Spacer(minLength: 0)
                if let p = entry.items.first?.publisher { Text(p).font(.caption2).foregroundStyle(.secondary) }
            }
            .widgetURL(entry.items.first.map { URL(string: "lumen://story/\($0.id)")! })
        default:
            VStack(alignment: .leading, spacing: 10) {
                Text("LUMEN").font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.secondary)
                ForEach(entry.items.prefix(family == .systemLarge ? 6 : 3), id: \.self) { item in
                    Link(destination: URL(string: "lumen://story/\(item.id)")!) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.headline).font(.system(.subheadline, design: .serif).weight(.semibold)).lineLimit(2)
                            Text("\(item.publisher) · \(item.updated, style: .relative)").font(.caption2).foregroundStyle(.secondary)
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
