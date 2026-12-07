import Foundation
import Testing
@testable import LumenCore

@Suite struct FeedLensTests {
    func story(_ id: String, publishers: Int, countries: [String], topics: [Topic], hoursAgo: Double = 1) -> RankedStory {
        let s = Story(id: id, articleIDs: (0..<publishers).map { "\(id)-\($0)" },
                      publisherIDs: Set((0..<publishers).map { "p\($0)" }),
                      firstReportedAt: refNow.addingTimeInterval(-hoursAgo * 3600),
                      lastUpdatedAt: refNow.addingTimeInterval(-hoursAgo * 3600),
                      topics: topics, countryCodes: countries, representativeTitle: id, centroidSimhash: 0)
        return RankedStory(story: s, score: 0, explanation: RankingExplanation(reasons: []))
    }

    var sample: [RankedStory] {
        [story("in-politics", publishers: 1, countries: ["IN"], topics: [.politics]),
         story("mumbai-rain", publishers: 2, countries: ["IN"], topics: [.local]),
         story("us-tech", publishers: 5, countries: ["US"], topics: [.technology]),
         story("eu-climate", publishers: 4, countries: ["DE"], topics: [.climate])]
    }

    var prefs: FeedPreferences {
        var p = FeedPreferences()
        p.homeCountries = ["IN"]
        p.followedTopics = ["technology"]
        return p
    }

    @Test func nationalAndWorldSplitByHomeCountry() {
        let n = FeedLens.apply(.national, to: sample, prefs: prefs, profile: InterestProfile(), city: nil) { $0.representativeTitle }
        let w = FeedLens.apply(.world, to: sample, prefs: prefs, profile: InterestProfile(), city: nil) { $0.representativeTitle }
        #expect(Set(n.map(\.story.id)) == ["in-politics", "mumbai-rain"])
        #expect(Set(w.map(\.story.id)) == ["us-tech", "eu-climate"])
    }

    @Test func localUsesCityWhenSet() {
        let l = FeedLens.apply(.local, to: sample, prefs: prefs, profile: InterestProfile(), city: "Mumbai") { $0.representativeTitle.replacingOccurrences(of: "-", with: " ") }
        #expect(l.map(\.story.id) == ["mumbai-rain"])
    }

    @Test func myWorldAndBubble() {
        let mine = FeedLens.apply(.myWorld, to: sample, prefs: prefs, profile: InterestProfile(), city: nil) { $0.representativeTitle }
        #expect(mine.map(\.story.id) == ["us-tech"])
        let bubble = FeedLens.apply(.outsideMyBubble, to: sample, prefs: prefs, profile: InterestProfile(), city: nil) { $0.representativeTitle }
        // Important, not followed: climate (4 outlets) and the 2-outlet local story; never followed tech.
        #expect(bubble.first?.story.id == "eu-climate")
        #expect(!bubble.contains { $0.story.id == "us-tech" })
    }

    @Test func stripOnlyShowsChosenTopics() {
        let strip = FeedLens.strip(followedTopics: ["science"], hasCountry: true)
        #expect(strip.contains(.topic(.science)))
        #expect(!strip.contains(.topic(.sport)))
        #expect(strip.first == .forYou)
    }
}
