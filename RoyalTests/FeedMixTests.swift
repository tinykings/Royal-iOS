import XCTest
@testable import Royal

final class FeedMixTests: XCTestCase {
    func testRecommendationsMixIntoHomeAndYieldToRegularPosts() {
        let feeds: [(FeedKey, [FeedPost])] = [
            (.redditMix, [post("r1"), post("r2")]),
            (.youtube, [post("yt1", source: .youtube), post("yt2", source: .youtube)]),
            (.redditHome, [post("r2", path: "different-url", recommended: true), post("r3", recommended: true)]),
            (.youtubeHome, [
                post("yt3", source: .youtube, path: "yt2", recommended: true),
                post("yt4", source: .youtube, recommended: true),
            ]),
        ]

        let mixed = FeedStore.mix(feeds)
        XCTAssertEqual(mixed.map(\.id), ["r1", "yt1", "r3", "yt4", "r2", "yt2"])
        XCTAssertEqual(mixed.filter { $0.recommended == true }.map(\.id), ["r3", "yt4"])
    }

    private func post(_ id: String, source: FeedSource = .reddit, path: String? = nil,
                      recommended: Bool? = nil) -> FeedPost {
        let url = "https://example.com/\(path ?? id)"
        return FeedPost(source: source, id: id, title: id, url: url, commentsUrl: url,
                        label: "Test", score: nil, comments: nil, created: nil, image: nil,
                        imageAspect: nil, videoId: nil, published: nil, publishedAt: nil,
                        nsfw: nil, recommended: recommended)
    }
}
