import XCTest
@testable import Royal

// The sync rules in docs/sync-schema.md, on the plain values SavedSync pushes and pulls.
final class SavedSyncLibraryTests: XCTestCase {
    private func post(_ id: String, source: FeedSource = .reddit, url: String? = nil,
                      videoId: String? = nil) -> FeedPost {
        FeedPost(source: source, id: id, title: "Title \(id)", url: url ?? "https://example.com/\(id)",
                 commentsUrl: "https://example.com/\(id)#c", label: "r/test", score: nil, comments: nil,
                 created: nil, image: nil, imageAspect: nil, videoId: videoId, published: nil,
                 publishedAt: nil, nsfw: nil)
    }

    func testSavingAndUnsavingLeavesOnlyACompatiblePlaceholder() {
        var library = SavedSyncLibrary()
        library.setSaved(post("a"), true, now: Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(library.savedPosts.map(\.post.id), ["a"])
        XCTAssertEqual(library.pending.map(\.postID), ["a"])
        library.setSaved(post("a"), false, now: Date(timeIntervalSince1970: 2000))
        XCTAssertTrue(library.savedPosts.isEmpty)
        XCTAssertEqual(library.entries["a"]?.isSaved, false)
        XCTAssertEqual(library.entries["a"]?.post.title, "")
        XCTAssertEqual(library.entries["a"]?.post.url, "https://royal.invalid/")
        XCTAssertEqual(library.entries["a"]?.savedAt, "1970-01-01T00:33:20.000Z")
    }

    func testLegacyTombstonesAreCompactedAndRecheckedBeforeWriting() throws {
        var library = SavedSyncLibrary()
        let timestamp = "2026-11-10T22:04:05.123Z"
        library.entries["a"] = SyncedSave(post: post("a"), savedAt: timestamp, isSaved: false)
        library.changeToken = Data([1])
        library = try JSONDecoder().decode(SavedSyncLibrary.self, from: JSONEncoder().encode(library))
        XCTAssertNil(library.changeToken)
        XCTAssertTrue(library.compactions.isEmpty)
        XCTAssertEqual(library.entries["a"]?.post.title, "")

        let legacy = try XCTUnwrap(SavedSyncCodec.decode(recordName: "saved.a", postID: "a",
            post: SavedSyncCodec.encodePost(post("a")), savedAt: timestamp, isSaved: 0, schemaVersion: 1))
        library.applyRemote(postID: "a", save: legacy, systemFields: Data([2]))
        XCTAssertEqual(library.compactions, ["a"])
        XCTAssertEqual(library.pendingCount, 0)
        let compact = try XCTUnwrap(SavedSyncCodec.decode(recordName: "saved.a", postID: "a",
            post: SavedSyncCodec.encodePost(legacy.post), savedAt: timestamp, isSaved: 0, schemaVersion: 1))
        XCTAssertNil(compact.needsCompaction)
        XCTAssertEqual(compact.savedAt, timestamp)
        XCTAssertEqual(compact.post.title, "")

        library.setSaved(post("a"), true)
        library.finishCompaction(postID: "a", systemFields: Data([3]))
        XCTAssertEqual(library.pendingCount, 1)
        XCTAssertEqual(library.savedPosts.first?.post.title, "Title a")
        XCTAssertTrue(library.compactions.isEmpty)
    }

    func testCleanupYieldsToANewerServerRecord() {
        var library = SavedSyncLibrary()
        let timestamp = "2026-11-10T22:04:05.123Z"
        for i in 0..<26 {
            let id = "p" + String(i)
            let entry = SyncedSave(post: SavedSyncCodec.tombstone(id), savedAt: timestamp,
                                   isSaved: false, needsCompaction: true)
            library.applyRemote(postID: id, save: entry, systemFields: Data([1]))
        }
        XCTAssertEqual(library.compactions.count, 25)
        library.applyRemote(postID: "p0", save: nil, systemFields: Data([2]))
        let saved = SyncedSave(post: post("p1"), savedAt: timestamp, isSaved: true)
        library.applyRemote(postID: "p1", save: saved, systemFields: Data([3]))
        XCTAssertEqual(library.compactions.count, 24)
        XCTAssertEqual(library.savedPosts.first?.post.id, "p1")
    }

    func testSavedPostsAreNewestFirst() {
        var library = SavedSyncLibrary()
        library.setSaved(post("old"), true, now: Date(timeIntervalSince1970: 1000))
        library.setSaved(post("new"), true, now: Date(timeIntervalSince1970: 2000))
        XCTAssertEqual(library.savedPosts.map(\.post.id), ["new", "old"])
    }

    func testAPendingSaveIsWrittenAgainOverANewerRemoteRevision() {
        var library = SavedSyncLibrary()
        library.setSaved(post("a"), true)
        let remote = SyncedSave(post: post("a"), savedAt: "2030-01-01T00:00:00.000Z", isSaved: false)
        library.applyRemote(postID: "a", save: remote, systemFields: Data([1]))
        XCTAssertEqual(library.entries["a"]?.isSaved, true)
        XCTAssertNotNil(library.dirty["a"])
        XCTAssertEqual(library.systemFields["a"], Data([1]), "the remote revision is kept so the write can succeed")
        library.pushConflicted(postID: "a")
        XCTAssertNotNil(library.dirty["a"], "a save isn't dropped by a conflict")
    }

    func testAnImportYieldsToAnyRemoteRecord() {
        var library = SavedSyncLibrary()
        XCTAssertTrue(library.importLocal([SavedPost(post: post("b"), savedAt: Date())]))
        let tombstone = SyncedSave(post: post("b"), savedAt: "2030-01-01T00:00:00.000Z", isSaved: false)
        library.applyRemote(postID: "b", save: tombstone, systemFields: nil)
        XCTAssertEqual(library.entries["b"]?.isSaved, false)
        XCTAssertNil(library.dirty["b"])
        XCTAssertFalse(library.importLocal([SavedPost(post: post("b"), savedAt: Date())]),
                       "a post the library knows isn't imported again")

        var conflicted = SavedSyncLibrary()
        conflicted.importLocal([SavedPost(post: post("c"), savedAt: Date())])
        conflicted.pushConflicted(postID: "c")
        XCTAssertNil(conflicted.dirty["c"])
    }

    func testAPushOnlyClearsTheRevisionItSent() {
        var library = SavedSyncLibrary()
        library.setSaved(post("a"), true)
        let sent = library.pending[0].rev
        library.setSaved(post("a"), false)
        library.pushSucceeded(postID: "a", rev: sent, systemFields: nil)
        XCTAssertNotNil(library.dirty["a"], "changed again while the push was in flight")
        library.pushSucceeded(postID: "a", rev: library.pending[0].rev, systemFields: nil)
        XCTAssertNil(library.dirty["a"])
    }

    func testARemoteDeletionDropsOnlyCleanCopies() {
        var library = SavedSyncLibrary()
        library.applyRemote(postID: "clean", save: SyncedSave(post: post("clean"), savedAt: "2026-11-10T00:00:00.000Z", isSaved: true),
                            systemFields: Data([1]))
        library.setSaved(post("pending"), true)
        library.applyRemoteDeletion(postID: "clean")
        library.applyRemoteDeletion(postID: "pending")
        XCTAssertNil(library.entries["clean"])
        XCTAssertNil(library.systemFields["clean"])
        XCTAssertNotNil(library.entries["pending"])
    }

    func testLegacyWatchLaterSaveRemainsAnOrdinaryVideo() {
        let json = #"{"source":"youtube","id":"yt_abcdefghijk","title":"Video","url":"https://www.youtube.com/watch?v=abcdefghijk","commentsUrl":"https://www.youtube.com/watch?v=abcdefghijk","label":"Channel","videoId":"abcdefghijk","watchLater":true}"#
        let save = SavedSyncCodec.decode(recordName: "saved.yt_abcdefghijk", postID: "yt_abcdefghijk", post: json,
                                         savedAt: "2026-11-10T22:04:05.123Z", isSaved: 1, schemaVersion: 1)
        XCTAssertEqual(save?.post.videoId, "abcdefghijk")
        XCTAssertEqual(save?.isSaved, true)
    }

    func testZoneLossKeepsIntentionsAndResendsSeen() {
        var library = SavedSyncLibrary()
        library.setSaved(post("a"), true)
        library.noteSeen(ids: ["x"], sources: ["reddit"])
        library.seenPushSucceeded(rev: library.seenDirty!, systemFields: Data([1]))
        library.zoneReady = true
        library.zoneLost()
        XCTAssertFalse(library.zoneReady)
        XCTAssertNil(library.seenSystemFields)
        XCTAssertNotNil(library.seenDirty)
        XCTAssertNotNil(library.dirty["a"])
    }

    // MARK: Seen

    func testSeenMergesByUnionAndSendsWhatTheRemoteLacks() {
        var library = SavedSyncLibrary()
        XCTAssertTrue(library.noteSeen(ids: ["a", "b"], sources: ["reddit"]))
        XCTAssertFalse(library.noteSeen(ids: ["a"], sources: ["reddit"]), "nothing new to send")
        library.seenPushSucceeded(rev: library.seenDirty!, systemFields: nil)
        XCTAssertNil(library.seenDirty)
        library.applyRemoteSeen(ids: ["c", "a"], sources: ["hn", "bogus"], systemFields: nil)
        XCTAssertEqual(library.seen, ["c", "a", "b"])
        XCTAssertEqual(library.seenSources, ["hn", "reddit"])
        XCTAssertNotNil(library.seenDirty, "b is only here, so it's sent")
    }

    func testSeenKeepsTheNewestIDsUnderTheLimit() {
        let remote = (0..<SeenSyncCodec.limit).map { "r\($0)" }
        let merged = SeenSyncCodec.recentlyShown(remote, ["r5", "new"])
        XCTAssertEqual(merged.count, SeenSyncCodec.limit)
        XCTAssertEqual(merged.first, "r1")
        XCTAssertEqual(merged.last, "new")
    }

    func testFullSeenHistoryRenewsRepeatedPostsAndReplaysOnlyPendingChanges() throws {
        let original = (0..<SeenSyncCodec.limit).map { "r\($0)" }
        var library = SavedSyncLibrary()
        library.applyRemoteSeen(ids: original, sources: ["reddit"], systemFields: nil)
        library.noteSeen(ids: ["r0", "phone"], sources: ["reddit"], shown: true)
        XCTAssertEqual(Array(library.seen.suffix(2)), ["r0", "phone"])
        let data = try JSONEncoder().encode(library)
        library = try JSONDecoder().decode(SavedSyncLibrary.self, from: data)
        let desktop = Array(original.dropFirst(50)) + (0..<50).map { "web\($0)" }
        library.applyRemoteSeen(ids: desktop, sources: ["reddit"], systemFields: nil)
        XCTAssertEqual(library.seen, Array(desktop.dropFirst(2)) + ["r0", "phone"])
        library.seenPushSucceeded(rev: try XCTUnwrap(library.seenDirty), systemFields: nil)
        XCTAssertNil(library.pendingSeenIDs)
        library.applyRemoteSeen(ids: desktop, sources: ["reddit"], systemFields: nil)
        XCTAssertEqual(library.seen, desktop)
        XCTAssertNil(library.seenDirty)
    }

    // MARK: Records

    func testRecordsAreDecodedOnlyWhenRoyalUnderstandsThem() {
        let json = SavedSyncCodec.encodePost(post("a"))
        let savedAt = "2026-11-10T22:04:05.123Z"
        XCTAssertNotNil(SavedSyncCodec.decode(recordName: "saved.a", postID: "a", post: json, savedAt: savedAt,
                                              isSaved: 1, schemaVersion: 1))
        XCTAssertNil(SavedSyncCodec.decode(recordName: "saved.a", postID: "a", post: json, savedAt: savedAt,
                                           isSaved: 1, schemaVersion: 2), "a newer schema is left alone")
        XCTAssertNil(SavedSyncCodec.decode(recordName: "saved.b", postID: "a", post: json, savedAt: savedAt,
                                           isSaved: 1, schemaVersion: 1))
        XCTAssertNil(SavedSyncCodec.decode(recordName: "saved.a", postID: "a", post: json, savedAt: "yesterday",
                                           isSaved: 1, schemaVersion: 1))
        let script = SavedSyncCodec.encodePost(post("a", url: "javascript:alert(1)"))
        XCTAssertNil(SavedSyncCodec.decode(recordName: "saved.a", postID: "a", post: script, savedAt: savedAt,
                                           isSaved: 1, schemaVersion: 1))
    }

    func testAVideosChannelSurvivesSync() {
        var video = post("yt_abcdefghijk", source: .youtube, videoId: "abcdefghijk")
        video.channelId = "UC1234567890123456789012"
        XCTAssertEqual(SavedSyncCodec.sanitized(video)?.channelId, "UC1234567890123456789012")
    }

    func testOlderSavesWithADescriptionStillDecode() {
        // RSS saves once carried the item's description as `summary`; it's ignored now.
        let json = #"{"source":"hn","id":"hn_42","title":"Story","url":"https://example.com/s","commentsUrl":"https://news.ycombinator.com/item?id=42","label":"Hacker News","summary":"<p>Old</p>"}"#
        let save = SavedSyncCodec.decode(recordName: "saved.hn_42", postID: "hn_42", post: json,
                                         savedAt: "2026-11-10T22:04:05.123Z", isSaved: 1, schemaVersion: 1)
        XCTAssertEqual(save?.post.source, .rss)
        XCTAssertEqual(save?.post.title, "Story")
    }
}

extension SavedSyncLibraryTests {
    func testHomePreferenceSurvivesRelaunchAndConflicts() throws {
        var library = SavedSyncLibrary()
        library.setRecommendations(false, importing: true)
        library.applyHome(.init(includeRecommendations: true), fields: Data([1]))
        XCTAssertEqual(library.homePreferences?.includeRecommendations, true)
        XCTAssertEqual(library.pendingCount, 0)
        library.setRecommendations(false)
        let data = try JSONEncoder().encode(library)
        library = try JSONDecoder().decode(SavedSyncLibrary.self, from: data)
        library.applyHome(.init(includeRecommendations: true), fields: Data([2]))
        XCTAssertEqual(library.homePreferences?.includeRecommendations, false)
        XCTAssertEqual(library.homeSystemFields, Data([2]))
        XCTAssertEqual(library.pendingCount, 1)
        library.zoneLost()
        XCTAssertNil(library.homeSystemFields)
        XCTAssertNotNil(library.homeDirty)
    }
}
