import Foundation

/// Evidence Mode: maps every sentence of a summary (or Ask AI answer) to the source sentences that
/// support it, counts *independent* confirmations, and flags negation flips, date/number drift and
/// disputes. Deterministic: no model is asked whether the model was right.
public struct EvidenceSource: Sendable, Hashable {
    public var articleID: String
    public var publisherID: String
    public var publishedAt: Date
    public var text: String              // headline + permitted excerpt
    public var simhash: UInt64
    public var isOfficialSource: Bool    // government, regulator, central bank, court
    public var excerptDisplayAllowed: Bool
    public init(articleID: String, publisherID: String, publishedAt: Date, text: String, simhash: UInt64? = nil,
                isOfficialSource: Bool = false, excerptDisplayAllowed: Bool = false) {
        self.articleID = articleID; self.publisherID = publisherID; self.publishedAt = publishedAt; self.text = text
        self.simhash = simhash ?? SimHash.fingerprint(text); self.isOfficialSource = isOfficialSource
        self.excerptDisplayAllowed = excerptDisplayAllowed
    }
}

public struct EvidenceSupport: Sendable, Hashable {
    public var articleID: String
    public var publisherID: String
    public var publishedAt: Date
    public var coverage: Double            // share of the claim's content words found in this source sentence
    public var excerpt: String?            // only if the source permits showing excerpts
}

public enum EvidenceIssue: Sendable, Hashable {
    case unsupported
    case negationMismatch(source: String)  // claim says "not" where the source doesn't, or vice versa
    case numberNotInSupport(String)
    case dateNotInSupport(String)
    case disputedBy(publisherID: String)
}

public struct EvidenceRecord: Sendable, Hashable {
    public enum Status: String, Sendable { case supported, partiallySupported, unsupported, disputed }
    public var claim: String
    public var kind: ClaimKind
    public var status: Status
    public var supports: [EvidenceSupport]
    public var independentSourceCount: Int  // publishers after collapsing syndicated wire copy
    public var firstReportedAt: Date?
    public var issues: [EvidenceIssue]
}

public struct EvidenceReport: Sendable, Hashable {
    public var records: [EvidenceRecord]
    public var strict: Bool
    /// Strict mode (elections, conflict, emergencies, health, finance, criminal allegations) requires
    /// every claim fully supported; normal mode tolerates partial support but never unsupported/disputed claims.
    public var passes: Bool {
        records.allSatisfy { r in
            strict ? r.status == .supported : (r.status == .supported || r.status == .partiallySupported)
        }
    }
}

public enum EvidenceEngine {
    static let negations: Set<String> = ["not", "no", "never", "denied", "denies", "deny", "without", "false", "neither",
                                         "nor", "didn", "doesn", "isn", "wasn", "won", "cannot", "rejected", "rejects"]
    static let dateWords: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
                                         "january", "february", "march", "april", "may", "june", "july", "august",
                                         "september", "october", "november", "december", "yesterday", "today", "tomorrow"]
    static let wireCredits = ["(reuters)", "reuters -", "(ap)", "associated press", "(afp)", "agence france-presse",
                              "(aap)", "australian associated press", "(pti)", "press trust of india", "(ani)", "(dpa)"]

    /// Topics that trigger strict validation.
    public static func requiresStrictValidation(topics: [Topic], text: String) -> Bool {
        if topics.contains(where: { $0 == .politics || $0 == .health || $0 == .economy || $0 == .business }) { return true }
        let lower = text.lowercased()
        let cues = ["election", "war", "attack", "killed", "dead", "earthquake", "emergency", "evacuat", "outbreak",
                    "charged", "arrested", "accused", "court", "shares", "market"]
        return cues.contains { lower.contains($0) }
    }

    public static func analyse(_ text: String, sources: [EvidenceSource], strict: Bool) -> EvidenceReport {
        let threshold = strict ? 0.75 : 0.6
        let sourceSentences: [(EvidenceSource, String, Set<String>)] = sources.flatMap { src in
            TextKit.sentences(src.text).map { (src, $0, Set(TextKit.contentTokens($0))) }
        }
        var records: [EvidenceRecord] = []
        for claim in TextKit.sentences(text.replacingOccurrences(of: "\u{2022}", with: "")) {
            let claimTokens = Set(TextKit.contentTokens(claim))
            guard claimTokens.count >= 2 else { continue }
            var supports: [EvidenceSupport] = []
            var supportingText = ""
            var issues: [EvidenceIssue] = []
            var best = 0.0
            for (src, sentence, toks) in sourceSentences {
                let coverage = Double(claimTokens.intersection(toks).count) / Double(claimTokens.count)
                guard coverage >= 0.4 else { continue }
                let claimNeg = hasNegation(claim), srcNeg = hasNegation(sentence)
                if claimNeg != srcNeg && coverage >= threshold {
                    // Same words, opposite polarity: either our claim flipped the meaning or sources disagree.
                    if supports.isEmpty { issues.append(.negationMismatch(source: sentence)) }
                    else { issues.append(.disputedBy(publisherID: src.publisherID)) }
                    continue
                }
                supports.append(EvidenceSupport(articleID: src.articleID, publisherID: src.publisherID,
                                                publishedAt: src.publishedAt, coverage: coverage,
                                                excerpt: src.excerptDisplayAllowed ? sentence : nil))
                supportingText += " " + sentence
                best = max(best, coverage)
            }
            // Figures and dates in the claim must appear in the sentences that support it, not just anywhere.
            let supportNumbers = Set(FactGuard.numbers(in: supportingText))
            for n in FactGuard.numbers(in: claim) where !supportNumbers.contains(n) { issues.append(.numberNotInSupport(n)) }
            let supportTokens = Set(TextKit.tokens(supportingText))
            for d in Set(TextKit.tokens(claim)).intersection(dateWords) where !supportTokens.contains(d) {
                issues.append(.dateNotInSupport(d))
            }

            let status: EvidenceRecord.Status
            if issues.contains(where: { if case .disputedBy = $0 { true } else { false } }) { status = .disputed }
            else if supports.isEmpty || issues.contains(where: { if case .negationMismatch = $0 { true } else { false } }) {
                status = .unsupported
                if supports.isEmpty { issues.append(.unsupported) }
            }
            else if best >= threshold && issues.isEmpty { status = .supported }
            else if issues.isEmpty { status = .partiallySupported }
            else { status = .unsupported }

            let supportingSources = sources.filter { s in supports.contains { $0.articleID == s.articleID } }
            var kind = ClaimCueTagger.kind(of: claim)
            if kind == .confirmed || kind == .developing, supportingSources.contains(where: \.isOfficialSource) { kind = .official }
            if status == .disputed { kind = .disputed }
            records.append(EvidenceRecord(claim: claim, kind: kind, status: status,
                                          supports: supports.sorted { $0.publishedAt < $1.publishedAt },
                                          independentSourceCount: independentCount(supportingSources),
                                          firstReportedAt: supports.map(\.publishedAt).min(), issues: issues))
        }
        return EvidenceReport(records: records, strict: strict)
    }

    static func hasNegation(_ s: String) -> Bool {
        !Set(TextKit.tokens(s)).isDisjoint(with: negations)
    }

    /// Ten outlets running the same Reuters copy are one source, not ten. Collapse near-identical text
    /// and texts carrying the same wire credit.
    public static func independentCount(_ sources: [EvidenceSource]) -> Int {
        var groups: [[EvidenceSource]] = []
        for s in sources {
            let wire = wireCredit(s.text)
            if let i = groups.firstIndex(where: { g in
                g.contains { $0.publisherID == s.publisherID }
                    || g.contains { SimHash.similarity($0.simhash, s.simhash) >= 0.85 }
                    || (wire != nil && g.contains { wireCredit($0.text) == wire })
            }) {
                groups[i].append(s)
            } else {
                groups.append([s])
            }
        }
        return groups.count
    }

    static func wireCredit(_ text: String) -> String? {
        let lower = text.lowercased()
        return wireCredits.first { lower.contains($0) }.map { credit in
            switch credit {
            case "(reuters)", "reuters -": "reuters"
            case "(ap)", "associated press": "ap"
            case "(afp)", "agence france-presse": "afp"
            case "(aap)", "australian associated press": "aap"
            case "(pti)", "press trust of india": "pti"
            default: credit
            }
        }
    }
}
