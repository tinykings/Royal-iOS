import Foundation

// The iOS side of the RoyalSync saved-post and seen records (docs/sync-schema.md),
// matching saved/shared/sync.mjs and saved/shared/library.mjs. Plain values only; SavedSync
// does the CloudKit requests.
//
// Local intentions are dirty marks, stored with the library so they survive being
// offline and relaunches, and coalesce per post. Each mark records the library's
// `rev` when it was made; a push clears it only if nothing changed the post again
// while the push was in flight.
//
// - The last accepted intention wins: a pending save or unsave is written again over
//   a newer remote revision.
// - Unsaves are tombstones (isSaved 0), never deletions.
// - An import (posts saved here before sync was on) never overwrites a remote record
//   or tombstone.
// - Seen keeps the latest 3000 IDs, replaying pending appearances after a pull.

struct SyncedSave: Codable {
    var post: FeedPost
    // ISO 8601 UTC with milliseconds: the last save or unsave.
    var savedAt: String
    var isSaved: Bool
    // Only set after reading a legacy tombstone from CloudKit.
    var needsCompaction: Bool?
}

struct SavedSyncLibrary: Codable {
    enum Mode: String, Codable { case set, `import` }
    struct Mark: Codable {
        var rev: Int
        var mode: Mode
    }

    // postID -> its latest state, tombstones included.
    var entries: [String: SyncedSave] = [:]
    var dirty: [String: Mark] = [:]
    var rev = 0
    // An archived CKServerChangeToken for the RoyalSync zone.
    var changeToken: Data?
    var zoneReady = false
    // postID -> the record's archived CloudKit system fields (its change tag).
    var systemFields: [String: Data] = [:]
    var lastSync: Date?

    // The last server snapshot. Local edits already persist in RSSFeed's backup.
    var rssSnapshot: RSSFeed.Backup?
    var rssSystemFields: Data?
    var rssSupported = true

    // The RoyalSeen record: post ids the All feed has shown on any device, oldest
    // first, at most SeenSyncCodec.limit, and the sources that have had posts in All.
    var seen: [String] = []
    var seenSources: [String] = []
    // The rev of a pending seen write, if any.
    var seenDirty: Int?
    // Only these local appearances can displace IDs from a full remote history.
    var pendingSeenIDs: [String]?
    var seenSystemFields: Data?

    // An independent record so older clients can safely keep writing RoyalSeen.
    struct HomePreferences: Codable, Equatable {
        var includeRecommendations: Bool
    }
    var homePreferences: HomePreferences?
    var homeDirty: Int?
    var homeImport = false
    var homeSystemFields: Data?

    mutating func setRecommendations(_ enabled: Bool, importing: Bool = false) {
        guard homePreferences?.includeRecommendations != enabled else { return }
        homePreferences = HomePreferences(includeRecommendations: enabled)
        rev += 1
        homeDirty = rev
        homeImport = importing
    }

    mutating func applyHome(_ value: HomePreferences, fields: Data?) {
        homeSystemFields = fields
        if homeImport {
            homeDirty = nil
            homeImport = false
        }
        if homeDirty == nil { homePreferences = value }
    }

    var pendingCount: Int { dirty.count + (seenDirty == nil ? 0 : 1) + (homeDirty == nil ? 0 : 1) }

    init() {}

    // Libraries stored before seen synced lack its keys.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decode([String: SyncedSave].self, forKey: .entries)
        dirty = try c.decode([String: Mark].self, forKey: .dirty)
        rev = try c.decode(Int.self, forKey: .rev)
        changeToken = try c.decodeIfPresent(Data.self, forKey: .changeToken)
        rssSnapshot = try c.decodeIfPresent(RSSFeed.Backup.self, forKey: .rssSnapshot)
        rssSystemFields = try c.decodeIfPresent(Data.self, forKey: .rssSystemFields)
        rssSupported = try c.decodeIfPresent(Bool.self, forKey: .rssSupported) ?? true
        // Replay once to verify legacy tombstones against the server before
        // cleanup. A cached change tag alone may belong to an unreadable record.
        let legacy = entries.compactMap { id, entry in
            !entry.isSaved && entry.post.url != SavedSyncCodec.placeholderURL ? id : nil
        }
        for id in legacy { entries[id]?.post = SavedSyncCodec.tombstone(id) }
        if !legacy.isEmpty { changeToken = nil }
        // Older releases could advance past the subscription record.
        if !c.contains(.rssSupported) { changeToken = nil }
        zoneReady = try c.decode(Bool.self, forKey: .zoneReady)
        systemFields = try c.decode([String: Data].self, forKey: .systemFields)
        lastSync = try c.decodeIfPresent(Date.self, forKey: .lastSync)
        homePreferences = try c.decodeIfPresent(HomePreferences.self, forKey: .homePreferences)
        homeImport = try c.decodeIfPresent(Bool.self, forKey: .homeImport) ?? false
        homeDirty = try c.decodeIfPresent(Int.self, forKey: .homeDirty)
        homeSystemFields = try c.decodeIfPresent(Data.self, forKey: .homeSystemFields)
        seen = try c.decodeIfPresent([String].self, forKey: .seen) ?? []
        seenSources = try c.decodeIfPresent([String].self, forKey: .seenSources) ?? []
        seenDirty = try c.decodeIfPresent(Int.self, forKey: .seenDirty)
        pendingSeenIDs = try c.decodeIfPresent([String].self, forKey: .pendingSeenIDs)
        seenSystemFields = try c.decodeIfPresent(Data.self, forKey: .seenSystemFields)
    }

    // Newest first, tombstones left out.
    var savedPosts: [SavedPost] {
        entries.values.filter(\.isSaved)
            .sorted { $0.savedAt > $1.savedAt }
            .map { SavedPost(post: $0.post, savedAt: SavedSyncCodec.date($0.savedAt) ?? .distantPast) }
    }

    // The posts with pending intentions, for a push.
    var pending: [(postID: String, rev: Int)] {
        dirty.compactMap { id, mark in entries[id] == nil ? nil : (id, mark.rev) }
            .sorted { $0.postID < $1.postID }
    }

    // Maintenance is never a user intention. Only update known revisions.
    var compactions: [String] {
        Array(entries.lazy.filter { id, entry in
            entry.needsCompaction == true && !entry.isSaved && self.dirty[id] == nil && self.systemFields[id] != nil
        }.prefix(25).map { $0.key })
    }

    mutating func setSaved(_ post: FeedPost, _ isSaved: Bool, now: Date = Date()) {
        guard let post = SavedSyncCodec.sanitized(post) else { return }
        let existing = entries[post.id]
        if existing?.isSaved == isSaved { return }
        rev += 1
        entries[post.id] = SyncedSave(post: isSaved ? post : SavedSyncCodec.tombstone(post.id),
                                      savedAt: SavedSyncCodec.iso(now), isSaved: isSaved)
        dirty[post.id] = Mark(rev: rev, mode: .set)
    }

    // Offers saves made outside sync. Only posts the library has no record of at all
    // are added, and a remote copy found later wins. Returns whether anything was added.
    @discardableResult
    mutating func importLocal(_ saved: [SavedPost]) -> Bool {
        var added = false
        for item in saved {
            guard entries[item.post.id] == nil, let post = SavedSyncCodec.sanitized(item.post) else { continue }
            if !added { rev += 1 }
            added = true
            entries[post.id] = SyncedSave(post: post, savedAt: SavedSyncCodec.iso(item.savedAt), isSaved: true)
            dirty[post.id] = Mark(rev: rev, mode: .import)
        }
        return added
    }

    // A remote record. `save` is nil when it couldn't be read (or is a newer schema);
    // its revision is still kept so a pending write can succeed.
    mutating func applyRemote(postID: String, save: SyncedSave?, systemFields fields: Data?) {
        if let fields { systemFields[postID] = fields }
        guard var save else {
            entries[postID]?.needsCompaction = nil
            return
        }
        if fields == nil { save.needsCompaction = nil }
        let pending = dirty[postID]
        if pending?.mode == .import { dirty[postID] = nil }
        if pending == nil || pending?.mode == .import { entries[postID] = save }
    }

    // Royal never deletes records; another client did. Forget the revision, and drop a
    // copy with no pending intention.
    mutating func applyRemoteDeletion(postID: String) {
        systemFields[postID] = nil
        if dirty[postID] == nil { entries[postID] = nil }
    }

    mutating func finishCompaction(postID: String, systemFields fields: Data?) {
        if let fields { systemFields[postID] = fields }
        entries[postID]?.needsCompaction = nil
    }

    mutating func pushSucceeded(postID: String, rev pushedRev: Int, systemFields fields: Data?) {
        if let fields { systemFields[postID] = fields }
        if dirty[postID]?.rev == pushedRev { dirty[postID] = nil }
    }

    // Another client wrote first. An import yields to it; a save or unsave is written
    // again over the newer revision.
    mutating func pushConflicted(postID: String) {
        if dirty[postID]?.mode == .import { dirty[postID] = nil }
    }

    // The zone was deleted: every record is created anew, keeping pending intentions.
    // Seen is written again, since its union is all there is to it.
    mutating func zoneLost() {
        zoneReady = false
        changeToken = nil
        systemFields = [:]
        rssSystemFields = nil
        rssSnapshot = nil
        rssSupported = true
        homeSystemFields = nil
        if homePreferences != nil { rev += 1; homeDirty = rev }
        seenSystemFields = nil
        if !seen.isEmpty && seenDirty == nil {
            rev += 1
            seenDirty = rev
        }
    }

    // MARK: Seen

    // What this device's All feed has shown (allFeedSeenIDs, allFeedSources), merged in.
    // Returns whether that added anything to send.
    @discardableResult
    mutating func noteSeen(ids: [String], sources: [String], shown: Bool = false) -> Bool {
        // Startup imports the entire cache. Only a refresh renews existing IDs.
        let known = Set(seen)
        let recent = shown ? ids : ids.filter { !known.contains($0) }
        let merged = SeenSyncCodec.recentlyShown(seen, recent)
        let mergedSources = SeenSyncCodec.union(seenSources, sources)
        guard merged != seen || mergedSources != seenSources else { return false }
        let pending = pendingSeenIDs ?? (seenDirty == nil ? [] : seen)
        pendingSeenIDs = SeenSyncCodec.recentlyShown(pending, recent)
        seen = merged
        seenSources = mergedSources
        rev += 1
        seenDirty = rev
        return true
    }

    // The remote RoyalSeen record; nil values when it couldn't be read (or is a newer
    // schema), keeping only its revision.
    mutating func applyRemoteSeen(ids: [String]?, sources: [String]?, systemFields fields: Data?) {
        if let fields { seenSystemFields = fields }
        guard let ids, let sources else { return }
        let remoteIDs = Set(ids), remoteSources = Set(sources)
        // Older pending writes only stored a revision.
        let pending = pendingSeenIDs ?? (seenDirty == nil ? [] : seen.filter { !remoteIDs.contains($0) })
        let cached = SeenSyncCodec.merge(remote: ids, local: seen)
        seen = SeenSyncCodec.recentlyShown(cached, pending)
        seenSources = SeenSyncCodec.union(sources, seenSources)
        // Local ids or sources the remote lacks still need sending.
        if seenDirty == nil && (seen.contains { !remoteIDs.contains($0) } || seenSources.contains { !remoteSources.contains($0) }) {
            rev += 1
            seenDirty = rev
        }
        if seenDirty != nil {
            let missing = seen.filter { !remoteIDs.contains($0) }
            pendingSeenIDs = SeenSyncCodec.recentlyShown(missing, pending)
        }
    }

    mutating func applyRemoteSeenDeletion() {
        seenSystemFields = nil
    }

    mutating func seenPushSucceeded(rev pushedRev: Int, systemFields fields: Data?) {
        if let fields { seenSystemFields = fields }
        if seenDirty == pushedRev {
            seenDirty = nil
            pendingSeenIDs = nil
        }
    }
}

enum SeenSyncCodec {
    static let recordType = "RoyalSeen"
    static let recordName = "seen"
    // As FeedStore's seenLimit and the web's SEEN_LIMIT.
    static let limit = 3000
    // "hn" is Hacker News, which RSS replaced; older clients still send it.
    static let knownSources = ["reddit", "rss", "hn", "youtube"]

    static func recentlyShown(_ history: [String], _ shown: [String]) -> [String] {
        var ids = Set<String>()
        let recent = shown.filter { ids.insert($0).inserted }
        return Array((history.filter { !ids.contains($0) } + recent).suffix(limit))
    }

    // Cached IDs can fill spare room, but must never evict newer cloud history.
    static func merge(remote: [String], local: [String]) -> [String] {
        var ids = Set<String>()
        let cloud = remote.filter { ids.insert($0).inserted }.suffix(limit)
        let extra = local.filter { ids.insert($0).inserted }.suffix(limit - cloud.count)
        return Array(cloud) + Array(extra)
    }

    // Known sources only, first seen first.
    static func union(_ a: [String], _ b: [String]) -> [String] {
        var out: [String] = []
        for source in a + b where knownSources.contains(source) && !out.contains(source) {
            out.append(source)
        }
        return out
    }

    static func encode(_ strings: [String]) -> String {
        let data = (try? JSONEncoder().encode(strings)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    // A RoyalSeen record's fields; nil when it's not one Royal understands, including a
    // newer schemaVersion. Limits match the web's decodeRecord.
    static func decode(ids: String?, sources: String?, schemaVersion: Int?) -> (ids: [String], sources: [String])? {
        guard let schemaVersion, schemaVersion <= SavedSyncCodec.schemaVersion,
              let idData = ids?.data(using: .utf8), let sourceData = sources?.data(using: .utf8),
              let ids = try? JSONDecoder().decode([String].self, from: idData), ids.count <= limit * 2,
              let sources = try? JSONDecoder().decode([String].self, from: sourceData), sources.count <= 10
        else { return nil }
        return (ids, union(sources, []))
    }
}

enum SavedSyncCodec {
    static let recordType = "RoyalSavedPost"
    static let schemaVersion = 1
    private static let prefix = "saved."

    static func recordName(_ postID: String) -> String { prefix + postID }

    static func postID(fromRecordName name: String) -> String? {
        name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : nil
    }

    private static let isoOut: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let isoPlain = ISO8601DateFormatter()

    // `2026-11-10T22:04:05.123Z`, as the web writes it.
    static func iso(_ date: Date) -> String { isoOut.string(from: date) }

    static func date(_ string: String) -> Date? {
        guard string.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,3})?Z$"#,
                           options: .regularExpression) != nil else { return nil }
        return isoOut.date(from: string) ?? isoPlain.date(from: string)
    }

    private static func httpURL(_ value: String?) -> String? {
        guard let value, let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else { return nil }
        return value
    }

    // The post with links limited to http(s), like the web's normalizePost; nil for
    // anything that can't be shown.
    static func sanitized(_ post: FeedPost) -> FeedPost? {
        guard let url = httpURL(post.url),
              post.id.range(of: "^[A-Za-z0-9_-]{1,100}$", options: .regularExpression) != nil else { return nil }
        return FeedPost(source: post.source, id: post.id, title: post.title, url: url,
                        commentsUrl: httpURL(post.commentsUrl) ?? url, label: post.label,
                        score: post.score, comments: post.comments, created: post.created,
                        image: httpURL(post.image), imageAspect: post.imageAspect, videoId: post.videoId,
                        published: post.published, publishedAt: post.publishedAt, nsfw: post.nsfw,
                        channelId: post.channelId,
                        mediaImage: httpURL(post.mediaImage), mediaVideo: httpURL(post.mediaVideo),
                        recommended: post.recommended)
    }

    // Older v1 clients require a decodable post, even for unsaves.
    static let placeholderURL = "https://royal.invalid/"

    static func tombstone(_ id: String) -> FeedPost {
        FeedPost(source: .rss, id: id, title: "", url: placeholderURL, commentsUrl: "", label: "",
                 score: nil, comments: nil, created: nil, image: nil, imageAspect: nil,
                 videoId: nil, published: nil, publishedAt: nil, nsfw: nil)
    }

    static func encodePost(_ post: FeedPost) -> String {
        let data = (try? JSONEncoder().encode(post)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    // A RoyalSavedPost record's fields; nil when it's not one Royal understands,
    // including a newer schemaVersion, which is left alone rather than misread.
    static func decode(recordName: String, postID: String?, post: String?, savedAt: String?,
                       isSaved: Int?, schemaVersion: Int?) -> SyncedSave? {
        guard let schemaVersion, schemaVersion <= Self.schemaVersion,
              let postID, recordName == Self.recordName(postID),
              let data = post?.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(FeedPost.self, from: data),
              let clean = sanitized(decoded), clean.id == postID,
              let savedAt, let date = date(savedAt) else { return nil }
        if isSaved == 1 { return SyncedSave(post: clean, savedAt: iso(date), isSaved: true) }
        guard isSaved == 0 else { return nil }
        let stub = tombstone(postID)
        let fields = try? JSONDecoder().decode([String: String].self, from: data)
        let compact = fields == ["id": postID, "source": "rss", "title": "", "url": placeholderURL,
                                 "commentsUrl": "", "label": ""]
        return SyncedSave(post: stub, savedAt: iso(date), isSaved: false, needsCompaction: compact ? nil : true)
    }
}
