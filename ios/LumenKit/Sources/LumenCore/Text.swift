import Foundation

/// Text utilities shared by dedupe, clustering, extractive summaries and the fact guard.
/// Deliberately dependency-free so results are identical on every device and in tests.
public enum TextKit {

    /// FNV-1a 64-bit. Stable across launches and platforms (unlike `Hasher`).
    public static func fnv1a64(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    /// Lowercased, diacritic-folded word tokens. Keeps digits (figures matter in news).
    public static func tokens(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var result: [String] = []
        var current = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                result.append(current); current = ""
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Tokens with English stopwords removed. Other languages pass through; the on-device
    /// embedder handles them better than any stopword list we could ship.
    public static func contentTokens(_ text: String) -> [String] {
        tokens(text).filter { $0.count > 1 && !stopwords.contains($0) }
    }

    public static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        if a.isEmpty && b.isEmpty { return 0 }
        let inter = a.intersection(b).count
        return Double(inter) / Double(a.union(b).count)
    }

    /// Sentence split that respects common abbreviations and decimals ("3.5%", "U.S.").
    public static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            current.append(c)
            if c == "." || c == "!" || c == "?" {
                let next = i + 1 < chars.count ? chars[i + 1] : " "
                let prev = i > 0 ? chars[i - 1] : " "
                let isDecimal = prev.isNumber && next.isNumber
                let lastWord = current.split(separator: " ").last.map(String.init) ?? ""
                let isAbbrev = abbreviations.contains(lastWord.lowercased())
                    || (lastWord.count <= 4 && lastWord.filter({ $0 == "." }).count >= 2) // U.S., e.g.
                if !isDecimal && !isAbbrev && (next == " " || next == "\n" || i + 1 == chars.count) {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { out.append(trimmed) }
                    current = ""
                }
            }
            i += 1
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { out.append(tail) }
        return out
    }

    /// Strip HTML tags and decode the entities that actually appear in feeds.
    public static func plainText(fromHTML html: String) -> String {
        var text = ""
        var inTag = false
        for ch in html {
            if ch == "<" { inTag = true; continue }
            if ch == ">" { inTag = false; text.append(" "); continue }
            if !inTag { text.append(ch) }
        }
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&lt;", "<"), ("&gt;", ">"), ("&#8217;", "\u{2019}"), ("&#8216;", "\u{2018}"),
            ("&#8220;", "\u{201C}"), ("&#8221;", "\u{201D}"), ("&#8211;", "\u{2013}"), ("&#8212;", "\u{2014}"),
            ("&hellip;", "\u{2026}"), ("&#8230;", "\u{2026}"),
        ]
        for (k, v) in entities { text = text.replacingOccurrences(of: k, with: v) }
        return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static let abbreviations: Set<String> = ["mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "jr.", "sr.",
                                             "inc.", "ltd.", "co.", "corp.", "vs.", "etc.", "no.", "gov.",
                                             "jan.", "feb.", "mar.", "apr.", "aug.", "sept.", "sep.",
                                             "oct.", "nov.", "dec."]

    static let stopwords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "of", "to", "in", "on", "at", "for", "from", "by", "with",
        "as", "is", "are", "was", "were", "be", "been", "being", "it", "its", "this", "that", "these",
        "those", "has", "have", "had", "will", "would", "can", "could", "should", "may", "might", "says",
        "said", "after", "over", "into", "about", "than", "then", "not", "no", "new", "up", "out", "he",
        "she", "they", "we", "you", "his", "her", "their", "our", "who", "what", "which", "when", "where",
        "how", "why", "more", "most", "also", "just", "amid", "s",
    ]
}

/// 64-bit SimHash over word shingles. Near-identical texts (syndicated wire copy, minor edits)
/// land within a few bits of each other.
public enum SimHash {
    public static func fingerprint(_ text: String, shingleSize: Int = 2) -> UInt64 {
        let toks = TextKit.contentTokens(text)
        guard !toks.isEmpty else { return 0 }
        var features: [String] = toks                         // unigrams keep short headlines stable
        if toks.count >= shingleSize {
            for i in 0...(toks.count - shingleSize) {
                features.append(toks[i..<(i + shingleSize)].joined(separator: " "))
            }
        }
        var weights = [Int](repeating: 0, count: 64)
        for f in features {
            let h = TextKit.fnv1a64(f)
            for bit in 0..<64 {
                weights[bit] += (h >> UInt64(bit)) & 1 == 1 ? 1 : -1
            }
        }
        var result: UInt64 = 0
        for bit in 0..<64 where weights[bit] > 0 { result |= (1 << UInt64(bit)) }
        return result
    }

    public static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

    /// 1.0 = identical, 0.0 = opposite.
    public static func similarity(_ a: UInt64, _ b: UInt64) -> Double {
        1.0 - Double(distance(a, b)) / 64.0
    }
}
