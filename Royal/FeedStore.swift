import SwiftUI

enum FeedKey: Hashable, Codable {
    case reddit(sort: String, timeframe: String)
    // Every RSS feed in Settings, newest first.
    case rss
    case youtube
    // Recommendations from YouTube's Home page.
    case youtubeHome

    var source: FeedSource {
        switch self {
        case .reddit: .reddit
        case .rss: .rss
        case .youtube, .youtubeHome: .youtube
        }
    }

    // Today's Top and Best, spread across followed subreddits.
    static let redditMix = FeedKey.reddit(sort: "mix", timeframe: "day")
    static let redditHome = FeedKey.reddit(sort: "home", timeframe: "day")

    var isRecommendation: Bool { self == .redditHome || self == .youtubeHome }

    var title: String {
        isRecommendation ? "\(source.title) recommendations" : source.title
    }
}

struct FeedState {
    var posts: [FeedPost] = []
    // Session-specific YouTube commands, kept with Recommended and out of saved posts.
    var notInterestedTokens: [String: String] = [:]
    var redditHome: RedditHomePage?
    var error: String?
    var loading = false
    var loaded = false
    var loadedAt: Date?
    // Says the feed waits for a pull to refresh, as after logging in or changing the RSS feeds.
    var notice: String?

    // Cached recommendations have the same menu as live ones. Resolve session-only
    // feedback data on demand without replacing the feed or moving its divider.
    func containsRecommendation(_ post: FeedPost) -> Bool {
        post.recommended == true && posts.contains {
            $0.id == post.id && $0.source == post.source && $0.recommended == true
        }
    }
}

@MainActor
final class FeedStore: ObservableObject {
    private let session = FeedSession()
    @Published private(set) var feeds: [FeedKey: FeedState] = [:] {
        didSet { feedsVersion &+= 1 }
    }
    @Published private(set) var loggedIn: [FeedSource: Bool] = [:]
    @Published private(set) var loginCookies: [FeedSource: [LoginCookie]] = [:]
    // The video in the docked player.
    @Published var playingVideo: FeedPost?
    // Newest first. Synced through CloudKit (SavedSync); kept on this device alone
    // (SavedPostsStorage) until sync has turned on for an Apple Account.
    @Published private(set) var saved = SavedPostsStorage.load() {
        didSet { indexSaved() }
    }
    // The saved posts by id, so each row can look itself up without searching the list.
    private var savedByID: [String: FeedPost] = [:]
    let savedSync: SavedSync
    @Published var includeRecommendations = UserDefaults.standard.bool(forKey: Preference.includeRecommendations) {
        didSet {
            UserDefaults.standard.set(includeRecommendations, forKey: Preference.includeRecommendations)
            savedSync.setRecommendations(includeRecommendations)
        }
    }

    var combinedKeys: [FeedKey] {
        let sources: [FeedKey] = [.redditMix, .rss, .youtube]
        return includeRecommendations ? sources + [.redditHome, .youtubeHome] : sources
    }

    init() {
        savedSync = SavedSync()
        indexSaved()
        savedSync.onChange = { [weak self] in self?.reloadSaved() }
        savedSync.onSeenChange = { [weak self] in self?.mergeSyncedSeen() }
        savedSync.onRSSChange = { [weak self] backup in
            guard let self else { return }
            if backup.additionsOnly == true {
                _ = self.importRSSFeeds(backup.feeds)
            } else {
                RSSFeed.saveToCloud(backup)
                self.reconcileRSSFeeds()
            }
        }
        savedSync.onRecommendations = { [weak self] enabled in
            self?.includeRecommendations = enabled
        }
        savedSync.localSeen = {
            let defaults = UserDefaults.standard
            return (defaults.stringArray(forKey: FeedStore.seenKey) ?? [], defaults.stringArray(forKey: FeedStore.sourcesKey) ?? [])
        }
        if savedSync.isActive {
            // Left by a build that synced through key-value storage too.
            savedSync.importLocal(SavedPostsStorage.load())
            SavedPostsStorage.save([])
            reloadSaved()
            // Posts shown while sync was paused, or before seen synced at all.
            sendSeen()
        }
        savedSync.scheduleSync(after: 0)
        restoreCache()
        // Installs from before RSS feeds were tracked have taken in every feed they list.
        if UserDefaults.standard.object(forKey: Self.rssFeedsKey) == nil && UserDefaults.standard.object(forKey: Self.seenKey) != nil {
            UserDefaults.standard.set(rssFeeds.map(\.url), forKey: Self.rssFeedsKey)
        }
        observeRSSBackup()
    }

    // Shows the synced library while sync is active, otherwise this device's own list.
    private func reloadSaved() {
        let list = savedSync.isActive ? savedSync.library.savedPosts : SavedPostsStorage.load()
        func fingerprint(_ items: [SavedPost]) -> [String] {
            items.map { "\($0.post.id) \($0.savedAt.timeIntervalSince1970)" }
        }
        guard fingerprint(list) != fingerprint(saved) else { return }
        saved = list
    }

    var savedPosts: [FeedPost] {
        saved.map(\.post)
    }

    func isSaved(_ post: FeedPost) -> Bool {
        savedByID[post.id] != nil
    }

    private func indexSaved() {
        savedByID = Dictionary(saved.map { ($0.post.id, $0.post) }) { first, _ in first }
    }

    func toggleSaved(_ post: FeedPost) {
        let saving = !isSaved(post)
        if savedSync.isActive {
            savedSync.setSaved(post, saving)
            return
        }
        if let index = saved.firstIndex(where: { $0.post.id == post.id }) {
            saved.remove(at: index)
        } else {
            saved.insert(SavedPost(post: post, savedAt: Date()), at: 0)
        }
        SavedPostsStorage.save(saved)
    }

    // Channels subscribed to or unsubscribed from in the app while it runs, over what the
    // channel directory shows.
    @Published private var subscriptionChanges: [String: Bool] = [:]
    // Channels with a subscribe request on the way.
    @Published private(set) var subscribing: Set<String> = []
    // Why the last subscribe or unsubscribe failed, until it's dismissed.
    @Published var subscribeError: String?

    @Published private(set) var markingNotInterested: Set<String> = []
    @Published var notInterestedError: String?
    // Also filter a refresh that started before YouTube confirmed the feedback.
    private var dismissedRecommendations: Set<String> = []
    private var recommendationAccountVersion = 0
    private var redditAccountVersion = 0

    func canMarkNotInterested(_ post: FeedPost) -> Bool {
        post.source == .youtube && state(.youtubeHome).containsRecommendation(post)
    }

    func markNotInterested(_ post: FeedPost) async {
        guard canMarkNotInterested(post),
              markingNotInterested.insert(post.id).inserted else { return }
        let accountVersion = recommendationAccountVersion
        defer { markingNotInterested.remove(post.id) }
        do {
            var token = state(.youtubeHome).notInterestedTokens[post.id]
            if token == nil {
                token = try await session.posts(.youtubeHome).notInterestedTokens[post.id]
                guard accountVersion == recommendationAccountVersion else { return }
            }
            guard let token else {
                throw FeedError.failed("YouTube doesn’t currently offer Not Interested for this video. Try refreshing Home.")
            }
            try await session.markNotInterested(feedbackToken: token)
            guard accountVersion == recommendationAccountVersion else { return }
            dismissedRecommendations.insert(post.id)
            var feed = state(.youtubeHome)
            feed.posts.removeAll { $0.id == post.id }
            feed.notInterestedTokens.removeValue(forKey: post.id)
            feeds[.youtubeHome] = feed
            saveCache()
        } catch {
            guard accountVersion == recommendationAccountVersion else { return }
            notInterestedError = error.localizedDescription
        }
    }

    @Published private(set) var sendingRedditFeedback = false
    @Published var redditFeedbackError: String?
    struct RedditDismissals {
        private var posts: Set<String> = []
        private var communities: Set<String> = []

        mutating func hide(_ post: FeedPost) { posts.insert(post.id) }
        mutating func confirm(_ post: FeedPost) { communities.insert(post.label.lowercased()) }

        func excludes(_ post: FeedPost) -> Bool {
            posts.contains(post.id) || communities.contains(post.label.lowercased())
        }
    }
    private var redditDismissals = RedditDismissals()

    func canShowFewerRedditPosts(like post: FeedPost) -> Bool {
        post.source == .reddit && state(.redditHome).containsRecommendation(post)
    }

    func showFewerRedditPosts(like post: FeedPost) async {
        guard !sendingRedditFeedback, canShowFewerRedditPosts(like: post) else { return }
        sendingRedditFeedback = true
        let accountVersion = redditAccountVersion
        defer { sendingRedditFeedback = false }

        // A cached post can rotate out of For You before we get its menu. Dismiss
        // the selected row locally even if Reddit can't apply account feedback.
        redditFeedbackError = nil
        var feed = state(.redditHome)
        var home = feed.redditHome
        redditDismissals.hide(post)
        feed.posts.removeAll(where: redditDismissals.excludes)
        feeds[.redditHome] = feed
        saveCache()
        do {
            if home == nil {
                let page = try await session.posts(.redditHome)
                guard accountVersion == redditAccountVersion else { return }
                if page.posts.contains(where: { $0.id == post.id }) {
                    home = page.redditHome
                }
            }
            guard let home else {
                throw FeedError.failed("The post left Reddit’s For You feed before Royal could send feedback.")
            }
            try await home.showFewerPosts(like: post)
            guard accountVersion == redditAccountVersion else { return }
            redditDismissals.confirm(post)
            var current = state(.redditHome)
            current.posts.removeAll(where: redditDismissals.excludes)
            feeds[.redditHome] = current
            saveCache()
        } catch {
            guard accountVersion == redditAccountVersion else { return }
            redditFeedbackError = error.localizedDescription
        }
    }

    @Published private var youTubeChannels: Set<String>?

    func isSubscribed(_ post: FeedPost) -> Bool? {
        guard let channel = post.channelId else { return nil }
        if let changed = subscriptionChanges[channel] { return changed }
        return youTubeChannels?.contains(channel)
    }

    func toggleSubscribed(_ post: FeedPost, currentlySubscribed: Bool) async {
        guard let channel = post.channelId, !subscribing.contains(channel),
              isSubscribed(post) == currentlySubscribed else { return }
        let accountVersion = recommendationAccountVersion
        let subscribe = !currentlySubscribed
        subscribing.insert(channel)
        defer { subscribing.remove(channel) }
        do {
            try await session.setSubscribed(channelId: channel, subscribe)
            guard accountVersion == recommendationAccountVersion else { return }
            subscriptionChanges[channel] = subscribe
        } catch {
            subscribeError = error.localizedDescription
        }
    }

    func state(_ key: FeedKey) -> FeedState {
        feeds[key] ?? FeedState()
    }

    // Fetches in progress. They run apart from the caller's task, so a refresh finishes
    // even if SwiftUI cancels the pull-to-refresh task, and a refresh that finds a feed
    // already loading waits for that fetch instead of returning before it lands.
    private var fetches: [FeedKey: Task<Void, Never>] = [:]

    private var hasSnapshot = false
    private var previousOrder: [String] = [] {
        didSet { seenVersion &+= 1 }
    }

    func load(_ keys: [FeedKey], force: Bool = false) async {
        // Only bootstrap an uncached Home. Missing sources in an older cache
        // and newly enabled recommendations wait for the next pull.
        guard force || !hasSnapshot else { return }
        let before = shownSplit(keys)
        let order = (before.new + before.seen).map(\.id)
        // Marks the feeds loading before the first suspension, so a caller that just
        // changed what's shown never draws a frame with the old state.
        var started: [FeedKey] = []
        var waiting: [Task<Void, Never>] = []
        for key in keys {
            if let running = fetches[key] {
                waiting.append(running)
                continue
            }
            var state = state(key)
            if state.loaded && !force { continue }
            state.loading = true
            feeds[key] = state
            let task = Task {
                await self.fetch(key)
                self.fetches[key] = nil
            }
            fetches[key] = task
            started.append(key)
            waiting.append(task)
        }
        if !started.isEmpty { savedSync.scheduleSync(after: 0) }
        for task in waiting { await task.value }
        guard !started.isEmpty else { return }
        await savedSync.waitUntilIdle(timeout: 4)
        previousOrder = order
        hasSnapshot = true
        recordRefresh()
        saveCache()
    }

    private func fetch(_ key: FeedKey) async {
        let state = state(key)
        let accountVersion = recommendationAccountVersion
        let redditVersion = redditAccountVersion
        if key == .youtubeHome { youTubeChannels = nil }
        do {
            let page = key == .rss ? try await fetchRSS() : try await session.posts(key)
            guard key.source != .reddit || redditVersion == redditAccountVersion else { return }
            var posts = page.posts
            var notInterestedTokens = page.notInterestedTokens
            // YouTube's Home mostly reshuffles below its first videos, which is all that fits on
            // screen, so videos the last fetch didn't have go first.
            if key == .youtubeHome {
                guard accountVersion == recommendationAccountVersion else { return }
                posts.removeAll { dismissedRecommendations.contains($0.id) }
                notInterestedTokens = notInterestedTokens.filter { !dismissedRecommendations.contains($0.key) }
                let known = Set(state.posts.map(\.id))
                posts = posts.filter { !known.contains($0.id) } + posts.filter { known.contains($0.id) }
            }
            if key == .redditHome {
                posts.removeAll(where: redditDismissals.excludes)
            }
            if key.isRecommendation {
                for index in posts.indices { posts[index].recommended = true }
            }
            feeds[key] = FeedState(posts: posts, notInterestedTokens: notInterestedTokens,
                                   redditHome: page.redditHome, loaded: true, loadedAt: Date())
        } catch {
            // Keep earlier posts visible when a refresh fails.
            guard key != .youtubeHome || accountVersion == recommendationAccountVersion else { return }
            guard key.source != .reddit || redditVersion == redditAccountVersion else { return }
            let current = self.state(key)
            feeds[key] = FeedState(posts: current.posts, notInterestedTokens: current.notInterestedTokens,
                                   redditHome: current.redditHome, error: error.localizedDescription, loaded: true, loadedAt: current.loadedAt)
        }
        if key == .youtubeHome {
            let previous = subscriptionChanges
            let channels = try? await session.youTubeChannels()
            guard accountVersion == recommendationAccountVersion else { return }
            youTubeChannels = channels
            if channels != nil {
                subscriptionChanges = subscriptionChanges.filter { previous[$0.key] != $0.value }
            }
        }
        loggedIn[key.source] = await session.isLoggedIn(key.source)
    }

    // MARK: Kept between launches

    // Opening the app shows the cached source feeds where possible. Pull to refresh
    // to update those posts and advance the previous-refresh divider.
    struct Cache: Codable {
        let previousOrder: [String]
        struct Feed: Codable {
            let key: FeedKey
            let posts: [FeedPost]
            let loadedAt: Date?
        }
        let feeds: [Feed]
        let previousRefresh: Date?
        let previouslySeen: Set<String>
        let previousSources: Set<FeedSource>
        let previousVideos: Set<String>

        init(feeds: [FeedKey: FeedState], previousOrder: [String], previousRefresh: Date?, previouslySeen: Set<String>,
             previousSources: Set<FeedSource>, previousVideos: Set<String>) {
            self.previousOrder = previousOrder
            self.feeds = feeds.compactMap { key, state in
                guard state.loadedAt != nil || !state.posts.isEmpty else { return nil }
                return Feed(key: key, posts: state.posts, loadedAt: state.loadedAt)
            }
            self.previousRefresh = previousRefresh
            self.previouslySeen = previouslySeen
            self.previousSources = previousSources
            self.previousVideos = previousVideos
        }

        // A feed this build no longer has, like Hacker News before RSS, is dropped
        // rather than losing the rest of the cache.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            previousOrder = try container.decodeIfPresent([String].self, forKey: .previousOrder) ?? []
            feeds = try container.decode([Lossy<Feed>].self, forKey: .feeds).compactMap(\.value)
            previousRefresh = try container.decodeIfPresent(Date.self, forKey: .previousRefresh)
            previouslySeen = try container.decode(Set<String>.self, forKey: .previouslySeen)
            previousSources = try container.decode(Set<FeedSource>.self, forKey: .previousSources)
            // Caches saved before it existed don't have it.
            previousVideos = try container.decodeIfPresent(Set<String>.self, forKey: .previousVideos) ?? []
        }

        private struct Lossy<Value: Decodable>: Decodable {
            let value: Value?
            init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
        }
    }

    private static let cacheURL = URL.applicationSupportDirectory.appending(path: "feeds.json")

    private func saveCache() {
        let cache = Cache(
            feeds: feeds, previousOrder: previousOrder,
            previousRefresh: previousRefresh, previouslySeen: previouslySeen,
            previousSources: previousSources, previousVideos: previousVideos)
        guard let data = try? JSONEncoder().encode(cache) else { return }
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try? data.write(to: Self.cacheURL, options: .atomic)
    }

    private func restoreCache() {
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        hasSnapshot = !cache.feeds.isEmpty
        previousOrder = cache.previousOrder
        for feed in cache.feeds {
            feeds[feed.key] = FeedState(posts: feed.posts, loaded: true, loadedAt: feed.loadedAt)
        }
        // Before Home had the mix, its Reddit posts were Reddit's Top. A cache
        // from then keeps showing them, rather than loading the mix before a refresh is asked for.
        if feeds[.redditMix] == nil, let top = feeds[.reddit(sort: "top", timeframe: "day")] {
            feeds[.redditMix] = top
        }
        previousRefresh = cache.previousRefresh
        previouslySeen = cache.previouslySeen
        previousSources = cache.previousSources
        previousVideos = cache.previousVideos
    }

    // MARK: RSS

    // The feeds Home shows, in the order added.
    @Published private(set) var rssFeeds = RSSFeed.load()
    // Why each feed failed in the last fetch, by address, for the feed list in Settings.
    @Published private(set) var rssFeedErrors: [String: String] = [:]

    // Looks up the feeds at a pasted address: the feed itself, or a website's feeds.
    func findRSSFeeds(_ text: String) async throws -> [RSSFetcher.Found] {
        guard let url = RSSFeed.address(text) else { throw FeedError.failed("That isn't a web address.") }
        do {
            return try await RSSFetcher.discover(url)
        } catch let error as FeedError {
            throw error
        } catch {
            throw FeedError.failed("Couldn't look up \(url.host ?? "that address"): \(error.localizedDescription)")
        }
    }

    // Adds a feed found by looking up an address, ready for the next refresh.
    func addRSSFeed(_ found: RSSFetcher.Found) {
        guard !rssFeeds.contains(where: { $0.url == found.url }) else { return }
        rssFeeds.append(RSSFeed(url: found.url, title: found.title))
        saveRSSFeeds()
    }

    func removeRSSFeeds(at offsets: IndexSet) {
        let removed = Set(offsets.map { rssFeeds[$0].url })
        rssFeeds.remove(atOffsets: offsets)
        for url in removed { rssFeedErrors[url] = nil }
        // Added again later, it starts over with only its latest items new.
        let defaults = UserDefaults.standard
        let taken = (defaults.stringArray(forKey: Self.rssFeedsKey) ?? []).filter { !removed.contains($0) }
        defaults.set(taken, forKey: Self.rssFeedsKey)
        saveRSSFeeds()
    }

    func moveRSSFeeds(from offsets: IndexSet, to destination: Int) {
        rssFeeds.move(fromOffsets: offsets, toOffset: destination)
        RSSFeed.save(rssFeeds)
        savedSync.scheduleSync(after: 0)
    }

    // Adds an OPML file's feeds that aren't in the list yet; returns how many.
    @discardableResult
    func importRSSFeeds(_ feeds: [RSSFeed]) -> Int {
        var known = Set(rssFeeds.map(\.url))
        let added = feeds.filter { known.insert($0.url).inserted }
        guard !added.isEmpty else { return 0 }
        rssFeeds += added
        saveRSSFeeds()
        return added.count
    }

    private func saveRSSFeeds() {
        RSSFeed.save(rssFeeds)
        savedSync.scheduleSync(after: 0)
        noteRSSChanged()
    }

    // Feeds only load on a pull to refresh, so a changed feed list waits for one.
    private func noteRSSChanged() {
        var state = state(.rss)
        state.notice = "Pull down to update your feeds."
        feeds[.rss] = state
    }

    // Follows the feed list's iCloud backup (RSSFeed.save): picks it up when it
    // arrives on a new install or changes on another device, and backs this list
    // up when it's the newer one.
    private func observeRSSBackup() {
        RSSFeed.migrateLocal()
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                               object: NSUbiquitousKeyValueStore.default, queue: .main) { [weak self] note in
            let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
            guard keys.contains(RSSFeed.cloudKey) else { return }
            MainActor.assumeIsolated { self?.reconcileRSSFeeds() }
        }
        NSUbiquitousKeyValueStore.default.synchronize()
        reconcileRSSFeeds()
    }

    // The newer of this device's list and the iCloud copy wins.
    private func reconcileRSSFeeds() {
        let localModified = RSSFeed.localModified
        guard let backup = RSSFeed.loadFromCloud() else {
            if localModified > 0 { RSSFeed.saveToCloud(RSSFeed.Backup(feeds: rssFeeds, modified: localModified)) }
            return
        }
        if backup.modified > localModified {
            RSSFeed.adopt(backup)
            savedSync.scheduleSync(after: 0)
            guard backup.feeds != rssFeeds else { return }
            let kept = Set(backup.feeds.map(\.url))
            rssFeedErrors = rssFeedErrors.filter { kept.contains($0.key) }
            rssFeeds = backup.feeds
            noteRSSChanged()
        } else if localModified > backup.modified {
            RSSFeed.saveToCloud(RSSFeed.Backup(feeds: rssFeeds, modified: localModified))
        }
    }

    // Every feed at once, newest items first. A feed that fails leaves the rest showing,
    // and its error shows in the feed list; it's an error for RSS only when all fail.
    private func fetchRSS() async throws -> FeedSession.Page {
        let list = rssFeeds
        // One task per feed, all running at once, awaited in turn. Not a task group: on iOS 27
        // a group's finishing child crashed Royal at launch (in swift::TaskGroup::offer).
        let tasks = list.map { feed in
            (feed.url, Task.detached { () -> Result<RSSFetcher.Result, Error> in
                guard let url = URL(string: feed.url) else { return .failure(FeedError.failed("Not a web address")) }
                do { return .success(try await RSSFetcher.fetch(url)) } catch { return .failure(error) }
            })
        }
        var results: [String: Result<RSSFetcher.Result, Error>] = [:]
        for (url, task) in tasks { results[url] = await task.value }
        var errors: [String: String] = [:]
        var posts: [FeedPost] = []
        var titled = false
        // A feed new to Home brings in only its latest few items as new; the rest
        // join the earlier posts.
        let defaults = UserDefaults.standard
        var taken = defaults.stringArray(forKey: Self.rssFeedsKey) ?? []
        var olderItems: [FeedPost] = []
        for (index, feed) in rssFeeds.enumerated() {
            switch results[feed.url] {
            case .success(let result)?:
                posts += result.posts
                if !taken.contains(feed.url) && !result.posts.isEmpty {
                    taken.append(feed.url)
                    let newest = result.posts.sorted { ($0.created ?? 0) > ($1.created ?? 0) }
                    olderItems += newest.dropFirst(Self.rssFirstLookCount)
                }
                if let title = result.title, !title.isEmpty, title != feed.title {
                    rssFeeds[index].title = title
                    titled = true
                }
            case .failure(let error)?:
                errors[feed.url] = error.localizedDescription
            case nil:
                break
            }
        }
        if titled { RSSFeed.save(rssFeeds, changed: false) }
        rssFeedErrors = errors
        if !list.isEmpty, errors.count == results.count, let first = errors.values.first {
            throw FeedError.failed(list.count == 1 ? first : "None of your feeds loaded (\(first)).")
        }
        defaults.set(taken, forKey: Self.rssFeedsKey)
        if !olderItems.isEmpty {
            previouslySeen.formUnion(olderItems.map(\.id))
            rememberSeen(olderItems)
        }
        var seenIDs = Set<String>()
        let newest = posts.filter { seenIDs.insert($0.id).inserted }
            .sorted { ($0.created ?? 0) > ($1.created ?? 0) }
        return FeedSession.Page(posts: Array(newest.prefix(100)))
    }

    // MARK: Accounts

    // Clears the source's login and drops its loaded posts.
    func logOut(_ source: FeedSource) async {
        if source == .reddit {
            redditAccountVersion &+= 1
            redditDismissals = RedditDismissals()
            redditFeedbackError = nil
            feeds[.redditHome] = FeedState()
        }
        if source == .youtube {
            recommendationAccountVersion &+= 1
            subscriptionChanges.removeAll()
            youTubeChannels = nil
            dismissedRecommendations.removeAll()
            notInterestedError = nil
            feeds[.youtubeHome] = FeedState()
        }
        await session.logOut(source)
        for key in feeds.keys where key.source == source {
            feeds[key] = FeedState()
        }
        loggedIn[source] = false
        loginCookies[source] = []
        saveCache()
    }

    // MARK: New since last refresh (Home)

    private static let seenKey = "allFeedSeenIDs"
    private static let refreshedKey = "allFeedRefreshedAt"
    private static let sourcesKey = "allFeedSources"
    private static let seenLimit = 3000
    // RSS feeds whose items Home has taken in.
    private static let rssFeedsKey = "allFeedRSSFeeds"
    private static let videosKey = "allFeedYouTubeIDs"
    private static let videosLimit = 1000
    // How many of a source's posts are new when it first joins Home.
    private static let firstLookCount = 20
    // How many of an RSS feed's items are new when it's first added.
    private static let rssFirstLookCount = 5

    // When Home was refreshed before this one; the divider shows this time.
    @Published private(set) var previousRefresh: Date? {
        didSet { seenVersion &+= 1 }
    }
    // Post ids Home had shown as of that earlier refresh.
    private var previouslySeen: Set<String> = [] {
        didSet { seenVersion &+= 1 }
    }
    // Sources that had posts in some earlier refresh. A source just logged into has
    // none, and its posts aren't called new, or they'd all sit above the divider.
    private var previousSources: Set<FeedSource> = [] {
        didSet { seenVersion &+= 1 }
    }
    // Every video YouTube's feed had as of that earlier refresh, shown in Home or not.
    // Home only shows the top of the YouTube feed, so these aren't all seen.
    private var previousVideos: Set<String> = [] {
        didSet { seenVersion &+= 1 }
    }

    // Remembers what this refresh shows, so the next refresh can tell what's new.
    // Posts from feeds that failed this time stay remembered from earlier refreshes.
    private func recordRefresh() {
        let defaults = UserDefaults.standard
        let stored = defaults.stringArray(forKey: Self.seenKey) ?? []
        previouslySeen = Set(stored)
        previousRefresh = defaults.object(forKey: Self.refreshedKey) as? Date
        let storedSources = Set(defaults.stringArray(forKey: Self.sourcesKey) ?? [])
        previousSources = Set(storedSources.compactMap(FeedSource.init(stored:)))
        let currentPosts = posts(combinedKeys)
        defaults.set(Array(storedSources.union(currentPosts.map(\.source.rawValue))), forKey: Self.sourcesKey)
        let current = currentPosts.map(\.id)
        let currentSet = Set(current)
        let updated = stored.filter { !currentSet.contains($0) } + current
        defaults.set(Array(updated.suffix(Self.seenLimit)), forKey: Self.seenKey)
        let storedVideos = defaults.stringArray(forKey: Self.videosKey) ?? []
        previousVideos = Set(storedVideos)
        let videos = state(.youtube).posts.map(\.id)
        let videoSet = Set(videos)
        let updatedVideos = storedVideos.filter { !videoSet.contains($0) } + videos
        defaults.set(Array(updatedVideos.suffix(Self.videosLimit)), forKey: Self.videosKey)
        defaults.set(Date(), forKey: Self.refreshedKey)
        sendSeen(shown: current)
    }

    // Offers this device's seen ids to sync with other devices, when it's on.
    private func sendSeen(shown: [String]? = nil) {
        guard savedSync.isActive, let local = savedSync.localSeen?() else { return }
        savedSync.noteSeen(ids: shown ?? local.ids, sources: local.sources, shown: shown != nil)
    }

    // Takes in what other devices' Home feeds have shown. It counts from the next refresh,
    // like everything seen here; the posts on screen stay where they are.
    private func mergeSyncedSeen() {
        guard savedSync.isActive else { return }
        let library = savedSync.library
        guard !library.seen.isEmpty || !library.seenSources.isEmpty else { return }
        let defaults = UserDefaults.standard
        let stored = defaults.stringArray(forKey: Self.seenKey) ?? []
        let merged = SeenSyncCodec.merge(remote: library.seen, local: stored)
        if merged != stored { defaults.set(merged, forKey: Self.seenKey) }
        let storedSources = defaults.stringArray(forKey: Self.sourcesKey) ?? []
        let mergedSources = SeenSyncCodec.union(storedSources, library.seenSources)
        if mergedSources != storedSources { defaults.set(mergedSources, forKey: Self.sourcesKey) }
    }

    // Adds posts Home has taken in since its latest refresh, so the next refresh
    // doesn't call them new.
    private func rememberSeen(_ posts: [FeedPost]) {
        guard !posts.isEmpty else { return }
        let defaults = UserDefaults.standard
        let ids = posts.map(\.id)
        let idSet = Set(ids)
        let stored = (defaults.stringArray(forKey: Self.seenKey) ?? []).filter { !idSet.contains($0) }
        defaults.set(Array((stored + ids).suffix(Self.seenLimit)), forKey: Self.seenKey)
        sendSeen(shown: ids)
    }

    // Splits Home into posts new since the previous refresh and those already seen.
    // Reddit ranks posts, and RSS items can arrive dated earlier, so an older post can be new to the feed.
    // YouTube orders videos by when they went up, but can add one to the feed well after
    // that, below videos already seen, so a new video is one above the newest video seen
    // or one the feed didn't have at the previous refresh, above the deepest video it did
    // have. Videos the feed had but All never showed, further down than it reached, aren't
    // new. Age alone can't say whether
    // a video arrived since the previous refresh; that's the fallback only when none of
    // the videos were seen before.
    // A source new to the feed, like one just logged into or turned on, starts with its
    // first posts new so the feed doesn't look empty; the rest join the earlier posts.
    // Before anything's been seen every source is new to the feed. From the next refresh
    // it goes by what's new since like the rest. Nothing's hidden: the seen posts follow
    // the new ones below a line at the previous refresh.
    private func splitByRefresh(_ posts: [FeedPost]) -> (new: [FeedPost], seen: [FeedPost]) {
        let firstUse = previousRefresh == nil || previouslySeen.isEmpty
        var firstLook = Set<String>()
        var counts: [FeedSource: Int] = [:]
        for post in posts where firstUse || !previousSources.contains(post.source) {
            guard counts[post.source, default: 0] < Self.firstLookCount else { continue }
            counts[post.source, default: 0] += 1
            if !previouslySeen.contains(post.id) {
                firstLook.insert(post.id)
            }
        }
        guard let previousRefresh, !firstUse else {
            return (posts.filter { firstLook.contains($0.id) }, posts.filter { !firstLook.contains($0.id) })
        }
        let cutoff = previousRefresh.timeIntervalSince1970
        let videos = state(.youtube).posts
        let newestSeenVideo = videos.firstIndex { previouslySeen.contains($0.id) }
        let videosAboveSeen = Set(videos.prefix(newestSeenVideo ?? 0).map(\.id))
        // Videos further down than the previous refresh reached are older than anything it had,
        // not added since; this keeps a deeper fetch from calling them all new.
        let deepestPreviousVideo = videos.lastIndex { previousVideos.contains($0.id) }
        let videosWithinPrevious = Set(videos.prefix((deepestPreviousVideo ?? -1) + 1).map(\.id))
        func isNew(_ post: FeedPost) -> Bool {
            if !previousSources.contains(post.source) { return firstLook.contains(post.id) }
            if previouslySeen.contains(post.id) { return false }
            if post.recommended == true { return true }
            if post.source == .youtube {
                if newestSeenVideo != nil {
                    return videosAboveSeen.contains(post.id)
                        || (videosWithinPrevious.contains(post.id) && !previousVideos.contains(post.id))
                }
                if let publishedAt = post.publishedAt { return publishedAt > cutoff }
            }
            return true
        }
        return (posts.filter(isNew), posts.filter { !isNew($0) })
    }

    // Updates whether each source is logged in. Logging in doesn't load anything; a feed
    // that failed for want of the login says to pull down instead of showing that error.
    func refreshLoginStatus() async {
        let before = loggedIn
        for source in FeedSource.allCases {
            loggedIn[source] = await session.isLoggedIn(source)
            loginCookies[source] = await session.loginCookies(source)
        }
        for (key, state) in feeds where before[key.source] == false && loggedIn[key.source] == true
            && state.error != nil && !state.loading {
            var state = state
            state.error = nil
            state.notice = "Logged in. Pull down to load."
            feeds[key] = state
        }
    }

    func diagnostics() async -> String {
        await session.diagnostics()
    }

    // MARK: What the lists show

    // The feed view asks for its posts whenever anything in the store changes, such as
    // the video playing, so the mixed list and its split are kept until the
    // feeds or the seen state they come from change.
    private var feedsVersion = 0
    private var seenVersion = 0
    private struct Shown {
        var feedsVersion: Int
        var posts: [FeedPost]
        var seenVersion: Int?
        var split: (new: [FeedPost], seen: [FeedPost])?
    }
    private var shown: [[FeedKey]: Shown] = [:]

    // Mixes posts and excludes NSFW posts, including those in older caches.
    func shownPosts(_ keys: [FeedKey]) -> [FeedPost] {
        if let memo = shown[keys], memo.feedsVersion == feedsVersion { return memo.posts }
        let list = posts(keys).filter { $0.nsfw != true }
        shown[keys] = Shown(feedsVersion: feedsVersion, posts: list)
        return list
    }

    // shownPosts split into posts new since the previous refresh and those already seen.
    func shownSplit(_ keys: [FeedKey]) -> (new: [FeedPost], seen: [FeedPost]) {
        let posts = shownPosts(keys)
        if let memo = shown[keys], memo.seenVersion == seenVersion, let split = memo.split { return split }
        let groups = splitByRefresh(posts)
        let split = (new: groups.new, seen: Self.orderedSeen(groups.seen, previousOrder: previousOrder))
        shown[keys]?.seenVersion = seenVersion
        shown[keys]?.split = split
        return split
    }

    // Keep the refreshed metadata for surviving rows. Older items newly
    // returned by a source follow them in the current mix order.
    nonisolated static func orderedSeen(_ posts: [FeedPost], previousOrder: [String]) -> [FeedPost] {
        guard !previousOrder.isEmpty else { return posts }
        var remaining = Dictionary(uniqueKeysWithValues: posts.map { ($0.id, $0) })
        let returning = previousOrder.compactMap { remaining.removeValue(forKey: $0) }
        return returning + posts.filter { remaining[$0.id] != nil }
    }

    // Alternate feeds in key order, giving regular items precedence over matching recommendations.
    private func posts(_ keys: [FeedKey]) -> [FeedPost] {
        Self.mix(keys.map { ($0, state($0).posts) })
    }

    nonisolated static func mix(_ feeds: [(key: FeedKey, posts: [FeedPost])]) -> [FeedPost] {
        let regular = feeds.filter { !$0.key.isRecommendation }.flatMap(\.posts)
        let regularIDs = Set(regular.map(\.id))
        let regularURLs = Set(regular.map(\.url))
        let lists = feeds.map { key, posts in
            guard key.isRecommendation else { return posts }
            return posts.filter { !regularIDs.contains($0.id) && !regularURLs.contains($0.url) }
        }
        var out: [FeedPost] = []
        var seenIDs = Set<String>()
        var seenURLs = Set<String>()
        var next = Array(repeating: 0, count: lists.count)
        var progressed = true
        while progressed {
            progressed = false
            for i in lists.indices {
                var added = false
                while next[i] < lists[i].count {
                    let post = lists[i][next[i]]
                    next[i] += 1
                    if !seenIDs.contains(post.id), seenURLs.insert(post.url).inserted {
                        seenIDs.insert(post.id)
                        out.append(post)
                        added = true
                        break
                    }
                }
                if added { progressed = true }
            }
        }
        return out
    }
}
