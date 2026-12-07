import Foundation

/// Entity extraction is platform-specific (NLTagger names/places/organisations on iOS).
/// The core ships a conservative capitalised-phrase extractor so the graph works in tests and as a fallback.
public protocol EntityExtracting: Sendable {
    func entities(in text: String) -> [String]
}

public struct CapitalisedPhraseExtractor: EntityExtracting {
    public init() {}
    public func entities(in text: String) -> [String] {
        // Reuse FactGuard's proper-name scan (skips sentence-initial words) and keep multi-word or known-length names.
        FactGuard.properNames(in: text).filter { $0.count >= 3 }
    }
}

/// Connect the Dots: a graph of entities and stories built only from the local corpus.
///
/// Edges are *documented co-occurrence*: two entities appear in the same story's reporting, and we
/// record which stories. That is shown as "Mentioned together in 4 stories", never as cause and effect.
/// Any model-written interpretation of a link is a separate, labelled layer (`InferredLink`).
public struct ContextGraph: Sendable {
    public struct Node: Sendable, Hashable { public var name: String; public var storyIDs: Set<String> }
    public struct Edge: Sendable, Hashable {
        public var a: String, b: String
        public var storyIDs: Set<String>
        public var label: String { "Mentioned together in \(storyIDs.count) \(storyIDs.count == 1 ? "story" : "stories")" }
    }
    /// A possible relationship suggested by the on-device model. Always displayed as "Possible link (AI)".
    public struct InferredLink: Sendable, Hashable { public var a: String, b: String, rationale: String }

    public private(set) var nodes: [String: Node] = [:]
    public private(set) var edges: [String: Edge] = [:]

    public init() {}

    static func key(_ a: String, _ b: String) -> String { a < b ? "\(a)|\(b)" : "\(b)|\(a)" }
    static func normalise(_ name: String) -> String { TextKit.tokens(name).joined(separator: " ") }

    public mutating func add(story: Story, texts: [String], extractor: any EntityExtracting) {
        var names: [String: String] = [:]   // normalised -> display
        for t in texts { for e in extractor.entities(in: t) { names[Self.normalise(e)] = names[Self.normalise(e)] ?? e } }
        let keys = names.keys.sorted()
        for k in keys {
            nodes[k, default: Node(name: names[k]!, storyIDs: [])].storyIDs.insert(story.id)
        }
        for i in keys.indices { for j in keys.indices where j > i {
            let ek = Self.key(keys[i], keys[j])
            edges[ek, default: Edge(a: keys[i], b: keys[j], storyIDs: [])].storyIDs.insert(story.id)
        } }
    }

    /// Entities most strongly connected to `entity`, requiring at least `minStories` shared stories
    /// so a single article doesn't create a "connection".
    public func related(to entity: String, minStories: Int = 2, limit: Int = 8) -> [(name: String, edge: Edge)] {
        let k = Self.normalise(entity)
        return edges.values
            .filter { ($0.a == k || $0.b == k) && $0.storyIDs.count >= minStories }
            .sorted { $0.storyIDs.count == $1.storyIDs.count ? Self.key($0.a, $0.b) < Self.key($1.a, $1.b) : $0.storyIDs.count > $1.storyIDs.count }
            .prefix(limit)
            .map { e in (nodes[e.a == k ? e.b : e.a]?.name ?? (e.a == k ? e.b : e.a), e) }
    }

    /// Stories that share at least two entities with the given story (related developments).
    public func relatedStories(to storyID: String, limit: Int = 6) -> [(storyID: String, shared: Int)] {
        let mine = nodes.filter { $0.value.storyIDs.contains(storyID) }.map(\.key)
        var counts: [String: Int] = [:]
        for k in mine { for s in nodes[k]!.storyIDs where s != storyID { counts[s, default: 0] += 1 } }
        return counts.filter { $0.value >= 2 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit).map { ($0.key, $0.value) }
    }
}
