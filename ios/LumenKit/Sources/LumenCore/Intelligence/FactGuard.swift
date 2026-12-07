import Foundation

/// Deterministic check that a generated summary does not introduce facts absent from its sources.
///
/// It is a *necessary*, not sufficient, condition for accuracy: it catches the failure modes
/// that matter most in news (invented numbers, names, quotes, dates) without trusting any model's
/// own confidence. Summaries that fail are discarded and the app falls back to extractive text.
public struct FactCheckReport: Codable, Hashable, Sendable {
    public enum Issue: Codable, Hashable, Sendable {
        case unsupportedNumber(String)
        case unsupportedName(String)
        case unsupportedQuote(String)
        case overLength(words: Int, limit: Int)
        case empty
    }
    public var issues: [Issue]
    public var passed: Bool { issues.isEmpty }
    public init(issues: [Issue] = []) { self.issues = issues }
}

public enum FactGuard {
    public static func check(summary: String, headline: String = "", sources: [String], wordLimit: Int? = nil) -> FactCheckReport {
        // Citation markers ("[2]", "[1, 3]") point at sources; they are not claims. Remove them
        // first, or a valid "[2]" fails as an unsupported number when no source contains a 2.
        let generated = removingCitations(headline + "\n" + summary)
        let sourceText = sources.joined(separator: "\n")
        var issues: [FactCheckReport.Issue] = []
        if summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append(.empty) }

        // Numbers: every figure in the output must appear in the sources (normalised: 1,200 == 1200, 3.50 == 3.5).
        let sourceNumbers = Set(numbers(in: sourceText))
        for n in numbers(in: generated) where !sourceNumbers.contains(n) {
            issues.append(.unsupportedNumber(n))
        }

        // Proper names: capitalised tokens not at sentence start must exist in the sources.
        let sourceTokens = Set(TextKit.tokens(sourceText))
        for name in properNames(in: generated) {
            let parts = TextKit.tokens(name)
            if !parts.allSatisfy({ sourceTokens.contains($0) }) { issues.append(.unsupportedName(name)) }
        }

        // Quotes: anything in quotation marks must be a verbatim substring of a source.
        let foldedSource = fold(sourceText)
        for q in quotes(in: generated) where !foldedSource.contains(fold(q)) {
            issues.append(.unsupportedQuote(q))
        }

        if let limit = wordLimit {
            let words = summary.split(whereSeparator: { $0.isWhitespace }).count
            if words > Int(Double(limit) * 1.25) { issues.append(.overLength(words: words, limit: limit)) }
        }
        return FactCheckReport(issues: issues)
    }

    /// Ranges of citation markers like [1], [2, 3] or [1][4].
    public static func citationRanges(in text: String) -> [Range<String.Index>] {
        guard let re = try? NSRegularExpression(pattern: #"\[\s*\d{1,2}(\s*[,;–-]\s*\d{1,2})*\s*\]"#) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
    }

    public static func removingCitations(_ text: String) -> String {
        var out = text
        for r in citationRanges(in: text).reversed() { out.replaceSubrange(r, with: "") }
        return out
    }

    static func fold(_ s: String) -> String {
        TextKit.tokens(s).joined(separator: " ")
    }

    /// Extracts numeric literals, normalised. Words like "three" are left to the name/quote checks.
    static func numbers(in text: String) -> [String] {
        var out: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, ch) in chars.enumerated() {
            if ch.isNumber {
                current.append(ch)
            } else if (ch == "." || ch == ","), !current.isEmpty, i + 1 < chars.count, chars[i + 1].isNumber {
                if ch == "." { current.append(".") }      // thousands separators dropped
            } else if !current.isEmpty {
                out.append(normalise(current)); current = ""
            }
        }
        if !current.isEmpty { out.append(normalise(current)) }
        return out
    }

    private static func normalise(_ n: String) -> String {
        guard n.contains(".") else { return n }
        var s = n
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// Sequences of capitalised words that are not the first word of a sentence.
    static func properNames(in text: String) -> [String] {
        var names: [String] = []
        for sentence in TextKit.sentences(text.replacingOccurrences(of: "\n", with: ". ")) {
            let words = sentence.split(separator: " ").map { String($0) }
            var run: [String] = []
            for (i, raw) in words.enumerated() {
                let w = raw.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols))
                let isCap = w.first.map { $0.isUppercase } ?? false
                if isCap && i > 0 && !commonCapitalised.contains(w) {
                    run.append(w)
                } else {
                    if !run.isEmpty { names.append(run.joined(separator: " ")); run = [] }
                }
            }
            if !run.isEmpty { names.append(run.joined(separator: " ")) }
        }
        return names
    }

    static func quotes(in text: String) -> [String] {
        var out: [String] = []
        let pairs: [(Character, Character)] = [("\"", "\""), ("\u{201C}", "\u{201D}"), ("\u{2018}", "\u{2019}")]
        for (open, close) in pairs {
            var inside = false
            var current = ""
            for ch in text {
                if !inside && ch == open { inside = true; current = ""; continue }
                if inside && ch == close {
                    inside = false
                    // Single-quoted short tokens are usually apostrophes or scare quotes; ignore < 3 words.
                    if current.split(separator: " ").count >= 3 { out.append(current) }
                    continue
                }
                if inside { current.append(ch) }
            }
        }
        return out
    }

    static let commonCapitalised: Set<String> = ["I", "The", "A", "An", "In", "On", "At", "But", "And", "Or",
                                                 "AI", "It", "He", "She", "They", "We", "This", "That"]
}
