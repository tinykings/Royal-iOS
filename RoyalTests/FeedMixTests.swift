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

    @MainActor
    func testHomeSnapshotTracksSavesAndRestoresRowsWithoutReloading() {
        let snapshot = HomeSnapshot(new: [post("a"), post("b")], seen: [post("c")], previousRefresh: Date())
        var saved: Set<String> = ["a"]
        func ids() -> [FeedRow.ID] {
            snapshot.rows { saved.contains($0.id) }.map(\.id)
        }

        XCTAssertEqual(ids(), [.post("b"), .divider, .post("c")])
        saved.insert("c")
        XCTAssertEqual(ids(), [.post("b")])
        saved.insert("b")
        XCTAssertTrue(ids().isEmpty)
        saved.remove("c")
        XCTAssertEqual(ids(), [.post("c")])
        saved.removeAll()
        XCTAssertEqual(ids(), [.post("a"), .post("b"), .divider, .post("c")])
    }

    func testRefreshKeepsReturningRowsInDisplayOrderWithUpdatedContent() {
        let refreshed = [post("older"), post("b"), post("a", path: "updated"), post("backfill")]
        let seen = FeedStore.orderedSeen(refreshed, previousOrder: ["a", "gone", "b"])
        XCTAssertEqual(seen.map(\.id), ["a", "b", "older", "backfill"])
        XCTAssertEqual(seen.first?.url, "https://example.com/updated")
        XCTAssertEqual(FeedStore.orderedSeen(refreshed, previousOrder: []).map(\.id), refreshed.map(\.id))
    }

    func testCacheKeepsRecommendationsEmptyResultsAndOrderAcrossLaunches() throws {
        let video = post("video", source: .youtube, recommended: true)
        let date = Date(timeIntervalSince1970: 100)
        let cache = FeedStore.Cache(feeds: [
            .youtubeHome: FeedState(posts: [video], notInterestedTokens: ["video": "private-token"], loaded: true, loadedAt: date),
            .rss: FeedState(loaded: true, loadedAt: date),
            .redditHome: FeedState()
        ], previousOrder: ["video"], previousRefresh: date, previouslySeen: ["video"],
           previousSources: [.youtube], previousVideos: [])
        let data = try JSONEncoder().encode(cache)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-token"))
        let restored = try JSONDecoder().decode(FeedStore.Cache.self, from: data)
        XCTAssertEqual(Set(restored.feeds.map(\.key)), [.youtubeHome, .rss])
        XCTAssertEqual(restored.feeds.first { $0.key == .youtubeHome }?.posts.first?.recommended, true)
        XCTAssertEqual(restored.previousOrder, ["video"])
        XCTAssertEqual(restored.previousRefresh, date)
        XCTAssertEqual(restored.previouslySeen, ["video"])
    }

    func testCachedRecommendationsOfferFeedbackWithoutSessionData() throws {
        let reddit = post("reddit", recommended: true)
        let video = post("video", source: .youtube, recommended: true)
        let cache = FeedStore.Cache(feeds: [
            .redditHome: FeedState(posts: [reddit]),
            .youtubeHome: FeedState(posts: [video])
        ], previousOrder: [], previousRefresh: nil, previouslySeen: [], previousSources: [], previousVideos: [])
        let restored = try JSONDecoder().decode(FeedStore.Cache.self, from: JSONEncoder().encode(cache))
        XCTAssertEqual(restored.feeds.count, 2)
        for feed in restored.feeds {
            let state = FeedState(posts: feed.posts, loaded: true)
            let item = try XCTUnwrap(feed.posts.first)
            XCTAssertTrue(state.containsRecommendation(item))
            XCTAssertFalse(state.containsRecommendation(post(item.id, source: item.source)))
            XCTAssertFalse(state.containsRecommendation(post("other", source: item.source, recommended: true)))
        }
    }

    func testRedditDismissalHidesOnlySelectedPostUntilConfirmed() {
        let selected = post("selected", recommended: true)
        let related = post("related", recommended: true)
        let other = post("other", recommended: true, label: "r/other")
        let refreshed = [selected, related, other]
        var dismissals = FeedStore.RedditDismissals()
        dismissals.hide(selected)
        XCTAssertEqual(refreshed.filter { !dismissals.excludes($0) }.map(\.id), ["related", "other"])
        dismissals.confirm(selected)
        XCTAssertEqual(refreshed.filter { !dismissals.excludes($0) }.map(\.id), ["other"])
    }

    func testOlderCacheWithoutOrderStillLoads() throws {
        let json = #"{"feeds":[],"previouslySeen":["a"],"previousSources":[]}"#
        let cache = try JSONDecoder().decode(FeedStore.Cache.self, from: Data(json.utf8))
        XCTAssertEqual(cache.previousOrder, [])
        XCTAssertEqual(cache.previouslySeen, ["a"])
    }

    private func post(_ id: String, source: FeedSource = .reddit, path: String? = nil,
                      recommended: Bool? = nil, label: String = "Test") -> FeedPost {
        let url = "https://example.com/\(path ?? id)"
        return FeedPost(source: source, id: id, title: id, url: url, commentsUrl: url,
                        label: label, score: nil, comments: nil, created: nil, image: nil,
                        imageAspect: nil, videoId: nil, published: nil, publishedAt: nil,
                        nsfw: nil, recommended: recommended)
    }
}
