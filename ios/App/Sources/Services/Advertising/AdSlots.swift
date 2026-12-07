import SwiftUI

// Advertising is an optional, isolated module (spec §36). v1 ships with NO provider: the owner chose
// no ads in v1 to keep the app free of third-party tracking SDKs. This seam exists so a provider can be
// added later without touching editorial or ranking code.
//
// Rules any provider must follow: clearly labelled "Ad"; never inside AI answers, timelines or Evidence
// Mode; at most 1 per 8 stories; never for Premium members; no targeting on sensitive topics
// (politics, religion, health, ethnicity); ATT + consent prompts and updated App Store privacy labels
// before enabling. Ranking never sees ad data.

protocol AdProviding: Sendable {
    var isEnabled: Bool { get }
    @MainActor func nativeAdView(slot: AdSlot) -> AnyView?
}

struct AdSlot: Hashable, Sendable {
    let feedPosition: Int
    let contextTopic: String?        // contextual only, never sensitive topics
}

struct NoAds: AdProviding {
    let isEnabled = false
    @MainActor func nativeAdView(slot: AdSlot) -> AnyView? { nil }
}

enum AdPlacementPolicy {
    static let minimumGap = 8
    static let sensitiveTopics: Set<String> = ["politics", "health"]

    static func slots(feedCount: Int, topics: [String?], isPremium: Bool, provider: any AdProviding) -> [AdSlot] {
        guard provider.isEnabled, !isPremium, feedCount > minimumGap else { return [] }
        return stride(from: minimumGap, to: feedCount, by: minimumGap).map { i in
            let t = topics.indices.contains(i) ? topics[i] : nil
            return AdSlot(feedPosition: i, contextTopic: t.flatMap { sensitiveTopics.contains($0) ? nil : $0 })
        }
    }
}
