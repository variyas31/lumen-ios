import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// One entry as it appears in a feed, before permissions and enrichment are applied.
public struct FeedEntry: Sendable, Hashable {
    public var title: String
    public var link: URL
    public var guid: String?
    public var summaryHTML: String?
    public var author: String?
    public var published: Date?
    public var updated: Date?
    public var imageURL: URL?
    public var categories: [String]
}

public struct ParsedFeed: Sendable {
    public var title: String?
    public var language: String?
    public var entries: [FeedEntry]
}

public enum FeedParseError: Error, Equatable, Sendable {
    case malformed(String)
    case notAFeed
}

/// Streaming RSS 2.0 / Atom 1.0 parser built on `XMLParser` (no third-party dependency,
/// external entity resolution disabled to prevent XXE).
public enum FeedParser {
    public static func parse(_ data: Data) throws -> ParsedFeed {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else {
            throw FeedParseError.malformed(parser.parserError?.localizedDescription ?? "unknown")
        }
        guard delegate.sawFeedRoot else { throw FeedParseError.notAFeed }
        return ParsedFeed(title: delegate.feedTitle, language: delegate.feedLanguage, entries: delegate.entries)
    }

    // XMLParser drives its delegate synchronously on the calling thread, so this class never
    // crosses a concurrency boundary.
    private final class Delegate: NSObject, XMLParserDelegate {
        var entries: [FeedEntry] = []
        var feedTitle: String?
        var feedLanguage: String?
        var sawFeedRoot = false

        private var inEntry = false
        private var text = ""
        private var fields: [String: String] = [:]
        private var link: String?
        private var image: String?
        private var imageWidth = -1
        private var categories: [String] = []
        private var depthInAuthor = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let el = name.lowercased()
            text = ""
            switch el {
            case "rss", "feed", "rdf:rdf": sawFeedRoot = true
            case "item", "entry":
                inEntry = true; fields = [:]; link = nil; image = nil; imageWidth = -1; categories = []
            case "link" where inEntry:
                // Atom: <link rel="alternate" href="..."/>; prefer alternate, ignore enclosures/self.
                if let href = attributes["href"] {
                    let rel = attributes["rel"] ?? "alternate"
                    if rel == "alternate" && link == nil { link = href }
                    if rel == "enclosure", Self.isImage(type: attributes["type"], url: href) { offerImage(href, width: nil) }
                }
            case "enclosure" where inEntry:
                if let url = attributes["url"], Self.isImage(type: attributes["type"], url: url) { offerImage(url, width: nil) }
            case "media:content", "media:thumbnail":
                // Feeds often list several sizes (and a tiny thumbnail): keep the widest image.
                if inEntry, let url = attributes["url"] {
                    let medium = attributes["medium"]
                    if medium == "image" || (medium == nil && Self.isImage(type: attributes["type"], url: url)) {
                        offerImage(url, width: attributes["width"].flatMap { Int($0) })
                    }
                }
            case "itunes:image" where inEntry:
                if let href = attributes["href"] { offerImage(href, width: nil) }
            case "category" where inEntry:
                if let term = attributes["term"] { categories.append(term) }
            case "author":
                depthInAuthor = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            text += String(decoding: CDATABlock, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            let el = name.lowercased()
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            defer { text = "" }

            if !inEntry {
                if el == "title", feedTitle == nil { feedTitle = value }
                if el == "language" || el == "dc:language" { feedLanguage = value }
                return
            }
            switch el {
            case "item", "entry":
                inEntry = false
                finishEntry()
            case "link":
                if link == nil, !value.isEmpty { link = value }        // RSS: <link>url</link>
            case "category":
                if !value.isEmpty { categories.append(value) }
            case "name" where depthInAuthor:
                fields["author"] = value
            case "author":
                depthInAuthor = false
                if fields["author"] == nil, !value.isEmpty { fields["author"] = value }
            default:
                if !value.isEmpty, fields[el] == nil { fields[el] = value }
            }
        }

        private func offerImage(_ url: String, width: Int?) {
            let w = width ?? 0
            if image == nil || w > imageWidth { image = url; imageWidth = w }
        }

        static func isImage(type: String?, url: String) -> Bool {
            if let t = type?.lowercased(), !t.isEmpty { return t.hasPrefix("image/") }
            let path = (URL(string: url)?.path ?? url).lowercased()
            return [".jpg", ".jpeg", ".png", ".webp", ".gif", ".heic", ".avif"].contains { path.hasSuffix($0) }
                || !path.contains(".")          // CDN URLs without extensions (e.g. image services)
        }

        /// Many feeds only carry the photo inside the description HTML (<img src="...">).
        static func firstImage(inHTML html: String?) -> String? {
            guard let html, html.range(of: "<img", options: .caseInsensitive) != nil,
                  let regex = try? NSRegularExpression(pattern: #"<img[^>]+?src\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive])
            else { return nil }
            let range = NSRange(html.startIndex..., in: html)
            for match in regex.matches(in: html, range: range) {
                guard let r = Range(match.range(at: 1), in: html) else { continue }
                let src = String(html[r]).replacingOccurrences(of: "&amp;", with: "&")
                let lower = src.lowercased()
                // Skip tracking pixels, emoji and share buttons.
                if lower.hasPrefix("data:") || lower.contains("pixel") || lower.contains("feeds.feedburner") || lower.contains("emoji") || lower.contains("share") { continue }
                if let whole = Range(match.range, in: html), html[whole].contains(#"width="1""#) { continue }
                return src
            }
            return nil
        }

        /// Resolves relative and protocol-relative image URLs, and asks known image CDNs for a
        /// size that looks sharp on a full-width card instead of a 240 px thumbnail.
        static func resolveImage(_ raw: String?, base: URL) -> URL? {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
                  let url = URL(string: raw, relativeTo: base)?.absoluteURL,
                  url.scheme == "https" || url.scheme == "http" else { return nil }
            var s = url.absoluteString
            if url.host == "ichef.bbci.co.uk" {
                s = s.replacingOccurrences(of: #"/(standard|news)/\d{2,3}/"#, with: "/$1/976/", options: .regularExpression)
            }
            return URL(string: s)
        }

        /// Fail-safe caps: a hostile or broken feed can't exhaust memory or flood the UI.
        static let maxEntries = 300
        static let maxTitleLength = 300

        private func finishEntry() {
            guard entries.count < Self.maxEntries else { return }
            guard let fullTitle = fields["title"].map(TextKit.plainText(fromHTML:)), !fullTitle.isEmpty,
                  let linkString = link ?? fields["guid"].flatMap({ $0.hasPrefix("http") ? $0 : nil }),
                  let url = URL(string: linkString.trimmingCharacters(in: .whitespaces)),
                  url.scheme == "https" || url.scheme == "http"
            else { return }   // entries without a title or a web link are not news items we can attribute

            let published = (fields["pubdate"] ?? fields["published"] ?? fields["dc:date"]).flatMap(FeedDate.parse)
            let updated = (fields["updated"] ?? fields["atom:updated"]).flatMap(FeedDate.parse)
            let title = fullTitle.count > Self.maxTitleLength ? String(fullTitle.prefix(Self.maxTitleLength)) + "\u{2026}" : fullTitle
            entries.append(FeedEntry(
                title: title,
                link: url,
                guid: fields["guid"] ?? fields["id"],
                summaryHTML: fields["description"] ?? fields["summary"] ?? fields["content"],
                author: fields["author"] ?? fields["dc:creator"],
                published: published ?? updated,
                updated: updated,
                imageURL: Self.resolveImage(image ?? Self.firstImage(inHTML: fields["content:encoded"] ?? fields["description"] ?? fields["content"] ?? fields["summary"]), base: url),
                categories: categories
            ))
        }
    }
}

/// Feed date parsing: RFC 822/1123 (RSS) and ISO 8601 (Atom), with the variants seen in the wild.
public enum FeedDate {
    public static func parse(_ raw: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = iso8601(s) { return d }
        for format in rfc822Formats {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    static func iso8601(_ s: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFraction.date(from: s) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: s)
    }

    static let rfc822Formats = [
        "EEE, dd MMM yyyy HH:mm:ss zzz",
        "EEE, dd MMM yyyy HH:mm:ss Z",
        "EEE, d MMM yyyy HH:mm:ss zzz",
        "EEE, d MMM yyyy HH:mm:ss Z",
        "dd MMM yyyy HH:mm:ss Z",
        "EEE, dd MMM yyyy HH:mm zzz",
        "EEE, dd MMM yyyy HH:mm:ss",
    ]
}
