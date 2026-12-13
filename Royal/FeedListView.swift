import SafariServices
import SwiftUI
import WebKit

struct FeedListView: View {
    @EnvironmentObject private var store: FeedStore
    @Environment(\.openURL) private var openURL
    @State private var browserURL: BrowserURL?
    @State private var redditMedia: MediaSelection?
    @State private var savedOnly = false
    @State private var showingSettings = false
    // A refresh asked for by pulling the feed down; its status
    // shows in the header until a moment after it's done.
    @State private var refresh: RefreshRun?
    @State private var homeIsAtTop = true
    @State private var rowsBeforeRefresh: [HomeFeedRow]?
    @AppStorage(Preference.redditLayout) private var redditLayout = FeedLayout.cards
    @AppStorage(Preference.youtubeLayout) private var youtubeLayout = FeedLayout.cards
    @AppStorage(Preference.rssLayout) private var rssLayout = FeedLayout.cards
    @AppStorage(Preference.redditOpen) private var redditOpen = OpenTarget.link
    @AppStorage(Preference.youtubePlayback) private var youtubePlayback = VideoPlayback.inApp
    @AppStorage(Preference.listWhilePlaying) private var listWhilePlaying = true
    let keys: [FeedKey]

    var body: some View {
        // NSFW posts are left out, saved ones and ones cached from before included.
        let posts = savedOnly ? store.savedPosts.filter { $0.nsfw != true } : store.shownPosts(keys)
        // Feeds needing an account start with a card for logging in, in place of their errors.
        let loggedOut = savedOnly ? [] : [FeedSource.reddit, .youtube].filter { source in
            keys.contains { $0.source == source } && store.loggedIn[source] == false
        }
        // Home opens with the time of its latest refresh, and puts posts
        // new since the previous refresh first.
        let showingHome = !savedOnly && !keys.isEmpty
        // Every source turned off in Settings leaves Home with nothing to show.
        let noSources = !savedOnly && keys.isEmpty
        // Until sources are chosen, Home offers to turn on the ones that start off.
        let offered = !savedOnly && !store.sourcesChosen
            ? FeedSource.allCases.filter { !store.isEnabled($0) } : []
        // New posts first, then a line at the previous refresh and everything from before it.
        let split = showingHome ? store.shownSplit(keys) : nil
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    // Where switching between Home and Saved scrolls to.
                    Color.clear
                        .frame(height: 0)
                        .onGeometryChange(for: Bool.self) { geometry in
                            geometry.frame(in: .scrollView).maxY >= -1
                        } action: { isAtTop in
                            homeIsAtTop = isAtTop
                        }
                        .id(Self.topID)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    if noSources {
                        NoSourcesCard { showingSettings = true }
                    } else if !loggedOut.isEmpty || !offered.isEmpty {
                        LoginCard(sources: loggedOut, offered: offered, keys: keys)
                    }
                    ForEach(savedOnly ? [] : keys, id: \.self) { key in
                        // A feed reloading after an error, such as just after logging in, shows
                        // that it's refreshing rather than the error it's about to replace.
                        if store.state(key).error != nil, store.state(key).loading, !loggedOut.contains(key.source) {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Refreshing \(key.title)…")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        } else if let notice = store.state(key).notice, store.state(key).error == nil,
                                  !store.state(key).loading, !loggedOut.contains(key.source) {
                            Text("\(key.title): \(notice)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        } else if let error = store.state(key).error, !loggedOut.contains(key.source) {
                            Section {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("\(key.title): \(error)")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                    Button("Settings") { showingSettings = true }
                                        .font(.footnote)
                                }
                                .listRowBackground(Color.clear)
                            }
                        }
                    }
                    if savedOnly && posts.isEmpty {
                        Text("No saved posts yet. Swipe left on a post, or press and hold it, to save it.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                            .padding(.vertical, 40)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } else if posts.isEmpty && keys.contains(where: { store.state($0).loading && store.state($0).error == nil }) {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } else if posts.isEmpty && loggedOut.isEmpty && !noSources
                                && keys.allSatisfy({ store.state($0).loaded && !store.state($0).loading
                                    && store.state($0).error == nil && store.state($0).notice == nil }) {
                        Text("No posts to show.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                            .padding(.vertical, 40)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    if let split {
                        ForEach(rowsBeforeRefresh ?? homeRows(split)) { row in
                            switch row {
                            case .post(let post):
                                postRow(post)
                            case .divider(let date):
                                RefreshDivider(prefix: "Previous refresh", date: date)
                                    .id(HomeFeedRow.ID.divider)
                            }
                        }
                    } else {
                        ForEach(posts) { postRow($0) }
                    }
                }
                .listStyle(.plain)
                // Lets the top anchor take no space; posts are taller than the default minimum.
                .environment(\.defaultMinListRowHeight, 0)
                // Posts sit on tiles over the grouped background.
                .scrollContentBackground(.hidden)
                .background(Color(.systemGroupedBackground))
                // Pulling down past the top refreshes, with the king coming down into the gap in
                // place of the system spinner, like the horse from the bottom. Only a drag counts,
                // so the bounce after a fling leaves it alone.
                .modifier(FeedRefreshPull(enabled: showingHome && refresh?.finished != false) {
                    Task { await refreshHome() }
                })
                .onChange(of: savedOnly) {
                    proxy.scrollTo(Self.topID, anchor: .top)
                }
                .onChange(of: keys) { rowsBeforeRefresh = nil }
                .alert("Couldn't change subscription", isPresented: Binding(
                    get: { store.subscribeError != nil },
                    set: { if !$0 { store.subscribeError = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(store.subscribeError ?? "")
                }
                .alert("Couldn't send YouTube feedback", isPresented: Binding(
                    get: { store.notInterestedError != nil },
                    set: { if !$0 { store.notInterestedError = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(store.notInterestedError ?? "")
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    PlainToolbarItem(placement: .principal) {
                        Picker("Feed", selection: $savedOnly) {
                            Text("Home").tag(false)
                            Text("Saved").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 160)
                    }
                    PlainToolbarItem(placement: .topBarLeading) {
                        if savedOnly {
                            SavedOnWebLink()
                        } else if let status = refreshStatus(split: split, loggedOut: loggedOut) {
                            status
                                .animation(.easeInOut(duration: 0.25), value: refresh)
                        } else if let refresh = store.lastRefresh, !posts.isEmpty {
                            Text(RefreshDivider.time(refresh))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Last refresh \(RefreshDivider.time(refresh))")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Settings", systemImage: "gearshape") { showingSettings = true }
                    }
                }
                .systemRefreshable(savedOnly || !Self.canPull) {
                    if savedOnly {
                        await refreshSaved()
                    } else if showingHome {
                        await refreshHome()
                    }
                }
                .sheet(isPresented: $showingSettings, onDismiss: {
                    Task { await store.refreshLoginStatus() }
                }) {
                    SettingsView()
                }
                .onChange(of: refresh?.finished) { _, finished in
                    if finished == true, showingHome, refresh?.scrollToDivider == true {
                        proxy.scrollTo(HomeFeedRow.ID.divider, anchor: .top)
                    }
                }
                .task(id: keys) { await store.load(keys) }
                .fullScreenCover(item: $browserURL) { item in
                    AppBrowser(url: item.url)
                        // Clear so the feed shows behind while swiping the browser away.
                        .presentationBackground(.clear)
                }
                .fullScreenCover(item: $redditMedia) { selection in
                    RedditMediaView(media: selection.media, title: selection.title)
                }
            }
        }
    }

    private struct MediaSelection: Identifiable {
        let media: RedditMedia
        let title: String
        var id: URL { media.url }
    }

    private static var topID: String { "top" }
    // Pulling past the top needs iOS 18's scroll geometry; earlier versions keep the
    // system's pull to refresh.
    private static var canPull: Bool {
        if #available(iOS 18, *) { true } else { false }
    }

    private func homeRows(_ split: (new: [FeedPost], seen: [FeedPost])) -> [HomeFeedRow] {
        var rows = split.new.map(HomeFeedRow.post)
        if let date = store.previousRefresh, !split.new.isEmpty, !split.seen.isEmpty {
            rows.append(.divider(date))
        }
        rows.append(contentsOf: split.seen.map(HomeFeedRow.post))
        return rows
    }

    @MainActor
    private func refreshSaved() async {
        store.savedSync.scheduleSync(after: 0)
        await store.savedSync.waitUntilIdle(timeout: 4)
    }

    private func refreshHome() async {
        guard refresh?.finished != false else { return }
        let run = RefreshRun(id: (refresh?.id ?? 0) + 1)
        refresh = run
        // Keep the rows in place until the new-post split is recalculated.
        rowsBeforeRefresh = homeRows(store.shownSplit(keys))
        await store.load(keys, force: true)
        guard refresh?.id == run.id else { return }
        var completed = run
        completed.finished = true
        completed.scrollToDivider = homeIsAtTop && rowsBeforeRefresh?.isEmpty == false
            && homeRows(store.shownSplit(keys)).contains { $0.id == .divider }
        rowsBeforeRefresh = nil
        refresh = completed
        // Leaves the results up long enough to pass through them all, unless another
        // refresh has begun since.
        let linger = max(3, Double(keys.count) * RefreshStatus.interval)
        Task {
            try? await Task.sleep(for: .seconds(linger))
            if refresh?.id == run.id { refresh = nil }
        }
    }

    // The header's status while a refresh runs and a moment after.
    private func refreshStatus(split: (new: [FeedPost], seen: [FeedPost])?, loggedOut: [FeedSource]) -> RefreshStatus? {
        guard let refresh, !savedOnly else { return nil }
        let items = statusItems(finished: refresh.finished, split: split, loggedOut: loggedOut)
        guard !items.isEmpty else { return nil }
        return RefreshStatus(items: items, finished: refresh.finished)
    }

    // Each feed's progress; once done, Home counts what's new from each.
    private func statusItems(finished: Bool, split: (new: [FeedPost], seen: [FeedPost])?,
                             loggedOut: [FeedSource]) -> [RefreshStatus.Item] {
        keys.filter { !loggedOut.contains($0.source) }.map { key in
            let state = store.state(key)
            let phase: RefreshStatus.Phase
            if state.loading {
                phase = .loading
            } else if state.error != nil {
                phase = .failed
            } else {
                phase = .done(new: finished ? split?.new.filter {
                    $0.source == key.source && ($0.recommended == true) == key.isRecommendation
                }.count : nil)
            }
            return RefreshStatus.Item(key: key, phase: phase)
        }
    }

    private func postRow(_ post: FeedPost) -> some View {
        let isSaved = store.isSaved(post)
        return PostRow(post: post, showsDate: !savedOnly, layout: layout(for: post), saved: isSaved,
                       playing: store.playingVideo?.id == post.id,
                       onMediaTap: { redditMedia = MediaSelection(media: $0, title: post.title) })
            .contentShape(RoundedRectangle(cornerRadius: PostRow.cornerRadius))
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: PostRow.cornerRadius))
            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .onTapGesture { open(post) }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                saveButton(for: post, isSaved: isSaved)
                    .tint(.pink)
                subscribeButton(for: post)
            }
            // Keep the alternate open action first so a full swipe still opens it.
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                alternateActions(for: post)
                if !savedOnly, post.recommended == true, store.canMarkNotInterested(post) {
                    Button {
                        Task { await store.markNotInterested(post) }
                    } label: {
                        Label("Not Interested", systemImage: "hand.thumbsdown")
                    }
                    .tint(.gray)
                    .disabled(store.markingNotInterested.contains(post.id))
                }
            }
            .contextMenu {
                saveButton(for: post, isSaved: isSaved)
                subscribeButton(for: post)
                alternateActions(for: post)
            }
    }

    private func layout(for post: FeedPost) -> FeedLayout {
        // Compact rows leave more of the feed visible under the mini player.
        // Saved mixes every source, so it stays compact.
        if savedOnly { return .list }
        if listWhilePlaying && store.playingVideo != nil { return .list }
        switch post.source {
        case .reddit: return redditLayout
        case .youtube: return youtubeLayout
        case .rss: return rssLayout
        }
    }

    private func saveButton(for post: FeedPost, isSaved: Bool) -> some View {
        Button {
            // Every visible row reads whether a post is saved, so this publishes to the
            // whole list. Applying it while the swipe is still closing, inside withAnimation,
            // reconfigures that lazy list and it corrects its scroll position onto the wrong
            // row, usually the bottom. Apply the change once this action has returned, and
            // keep the list itself out of the animation.
            let saving = !isSaved
            Task { @MainActor in
                guard store.isSaved(post) != saving else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    store.toggleSaved(post)
                }
            }
        } label: {
            Label(isSaved ? "Unsave" : "Save", systemImage: isSaved ? "heart.slash" : "heart")
        }
    }

    // On YouTube's recommendations, following the video's channel, or no longer following it.
    @ViewBuilder
    private func subscribeButton(for post: FeedPost) -> some View {
        if !savedOnly, post.recommended == true, post.source == .youtube, let channel = post.channelId {
            let subscribed = store.isSubscribed(post)
            Button {
                Task { await store.toggleSubscribed(post) }
            } label: {
                Label(subscribed ? "Unsubscribe" : "Subscribe",
                      systemImage: subscribed ? "person.crop.circle.badge.minus" : "person.crop.circle.badge.plus")
            }
            .tint(subscribed ? .gray : .blue)
            .disabled(store.subscribing.contains(channel))
        }
    }

    // The open options a tap doesn't use: the other of link/comments, or for a video,
    // its YouTube page in a Safari view without leaving the app. RSS items open their
    // link; those with a comments page of their own (Hacker News) offer it here.
    @ViewBuilder
    private func alternateActions(for post: FeedPost) -> some View {
        if post.source == .rss {
            if post.commentsUrl != post.url {
                Button { openInBrowser(post.commentsUrl) } label: { Label("Open comments", systemImage: "bubble.left.and.bubble.right") }
                    .tint(.blue)
            }
        } else if post.source == .youtube {
            Button {
                if let url = URL(string: post.url) { SafariView.present(url) }
            } label: {
                Label("Open in Safari", systemImage: "safari")
            }
            .tint(.blue)
        } else if openTarget(for: post) == .comments {
            Button { openInBrowser(post.url) } label: { Label("Open link", systemImage: "link") }
                .tint(.blue)
        } else {
            Button { openInBrowser(post.commentsUrl) } label: { Label("Open comments", systemImage: "bubble.left.and.bubble.right") }
                .tint(.blue)
        }
    }

    private func openTarget(for post: FeedPost) -> OpenTarget {
        redditOpen
    }

    // Videos play where Settings says; Reddit opens its link or comments, per Settings,
    // and RSS its link.
    private func open(_ post: FeedPost) {
        if post.source == .youtube {
            play(post, with: youtubePlayback)
        } else if post.source == .rss {
            openInBrowser(post.url)
        } else {
            openInBrowser(openTarget(for: post) == .comments ? post.commentsUrl : post.url)
        }
    }

    private func play(_ post: FeedPost, with playback: VideoPlayback) {
        guard let videoId = post.videoId, let watchURL = URL(string: post.url) else {
            if let url = URL(string: post.url) { openURL(url) }
            return
        }
        switch playback {
        case .inApp:
            store.playingVideo = post
        case .browser:
            // x-safari-https opens Safari directly instead of handing the link to the YouTube app.
            let safariURL = URL(string: "x-safari-" + watchURL.absoluteString) ?? watchURL
            openURL(safariURL) { accepted in
                if !accepted { openURL(watchURL) }
            }
        case .youtubeApp:
            let appURL = URL(string: "youtube://www.youtube.com/watch?v=\(videoId)")!
            // Without the YouTube app installed, fall back to the web link.
            openURL(appURL) { accepted in
                if !accepted { openURL(watchURL) }
            }
        }
    }

    private func openInBrowser(_ string: String) {
        guard let url = URL(string: string) else { return }
        if !["http", "https"].contains(url.scheme ?? "") {
            openURL(url)
        } else {
            // Reddit pages open with the app's login, so voting and replying work; the
            // Safari view has Safari's own logins. Other sites get Safari's reader and blockers.
            // Reddit's media links (v.redd.it, i.redd.it) redirect to the post on reddit.com.
            let host = url.host ?? ""
            let reddit = ["reddit.com", "redd.it"].contains { host == $0 || host.hasSuffix("." + $0) }
            if reddit {
                browserURL = BrowserURL(url: url)
            } else {
                SafariView.present(url)
            }
        }
    }
}

extension View {
    // Sets `distance` to how far the list is dragged past its top or end, and calls
    // `action` when let go past `threshold`. The list's own bounce gives the pull its
    // resistance. With `settleFirst` the action waits for the bounce back to settle, which
    // would otherwise carry the list on past where the action scrolls it to. With
    // `whileDragging` the distance only counts during a drag, and is 0 once let go.
    // `onRelease` runs the moment it's let go past `threshold`, before any settling. Needs
    // iOS 18 scroll geometry.
    @ViewBuilder
    func pullPast(_ edge: VerticalEdge, enabled: Bool, distance: Binding<CGFloat>, threshold: CGFloat,
                  settleFirst: Bool = false, whileDragging: Bool = false,
                  onRelease: @escaping () -> Void = {},
                  action: @escaping () -> Void) -> some View {
        if #available(iOS 18, *) {
            modifier(PullPastEdge(edge: edge, enabled: enabled, distance: distance, threshold: threshold,
                                  settleFirst: settleFirst, whileDragging: whileDragging,
                                  onRelease: onRelease, action: action))
        } else {
            self
        }
    }

    // The system's pull to refresh, where the app's own pull isn't available.
    @ViewBuilder
    func systemRefreshable(_ enabled: Bool, action: @escaping @Sendable () async -> Void) -> some View {
        if enabled {
            refreshable(action: action)
        } else {
            self
        }
    }
}

// Keep per-frame drag updates out of FeedListView, which merges and splits Home.
private struct FeedRefreshPull: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    private let threshold: CGFloat = 90
    @State private var distance: CGFloat = 0

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .pullPast(.top, enabled: enabled, distance: $distance,
                          threshold: threshold, whileDragging: true, action: action)
                .overlay(alignment: .top) {
                    // Keep the king laid out between pulls so its height is known on the first frame.
                    PullIndicator.refresh(distance: distance, threshold: threshold)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .clipped()
                        .allowsHitTesting(false)
                        .accessibilityHidden(distance == 0)
                }
        } else {
            content
        }
    }
}

@available(iOS 18, *)
private struct PullPastEdge: ViewModifier {
    let edge: VerticalEdge
    let enabled: Bool
    @Binding var distance: CGFloat
    let threshold: CGFloat
    let settleFirst: Bool
    let whileDragging: Bool
    let onRelease: () -> Void
    let action: () -> Void
    // Let go past the threshold, waiting for the list to settle.
    @State private var released = false
    @State private var dragging = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                let offset = geometry.contentOffset.y + geometry.contentInsets.top
                switch edge {
                case .top:
                    return max(0, -offset)
                case .bottom:
                    // A list shorter than the screen ends at its top.
                    let end = max(0, geometry.contentSize.height + geometry.contentInsets.top
                        + geometry.contentInsets.bottom - geometry.containerSize.height)
                    return max(0, offset - end)
                }
            } action: { _, new in
                distance = enabled && (dragging || !whileDragging) ? new : 0
            }
            .onScrollPhaseChange { old, new in
                dragging = new == .interacting
                // Counts on letting go, so pulling back before then calls it off.
                if old == .interacting && new != .interacting && enabled && distance >= threshold {
                    onRelease()
                    if settleFirst {
                        released = true
                    } else {
                        action()
                    }
                }
                if new == .idle && released {
                    released = false
                    action()
                } else if new == .interacting {
                    released = false
                }
                if whileDragging && new != .interacting { distance = 0 }
            }
    }
}

// A toolbar item without the glass bubble iOS 26 draws behind toolbar items, which
// would otherwise wrap the title and double up behind the segmented sort control.
struct PlainToolbarItem<Content: View>: ToolbarContent {
    let placement: ToolbarItemPlacement
    @ViewBuilder let content: Content

    var body: some ToolbarContent {
        if #available(iOS 26, *) {
            ToolbarItem(placement: placement) { content }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: placement) { content }
        }
    }
}

// A page for AppBrowser, which shares the app's logins.
struct BrowserURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

// A browser on the app's web profile, so pages see the logins made in the app.
// Swiping in from the left edge goes back a page, or on the first page closes the
// browser, sliding it off to show the feed behind.
struct AppBrowser: View {
    let url: URL
    @StateObject private var page = BrowserPage()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    // How far the edge swipe has pulled the browser to the right.
    @State private var swipeOffset: CGFloat = 0

    var body: some View {
        let current = page.url ?? url
        GeometryReader { geometry in
            let width = geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing
            browser(current, width: width)
                .background(Color(.systemBackground), ignoresSafeAreaEdges: .all)
                .shadow(color: .black.opacity(swipeOffset > 0 ? 0.25 : 0), radius: 10)
                .offset(x: swipeOffset)
        }
    }

    // Follows the swipe, then either slides the browser away or springs it back.
    private func edgeSwipe(width: CGFloat) -> EdgeSwipe {
        EdgeSwipe(
            changed: { swipeOffset = max($0, 0) },
            ended: { translation, velocity in
                if translation > width / 3 || velocity > 600 {
                    withAnimation(.easeOut(duration: 0.2)) {
                        swipeOffset = width
                    } completion: {
                        // Already off screen; the cover's own slide down would bring it back into view.
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { dismiss() }
                    }
                } else {
                    withAnimation(.spring(duration: 0.25)) { swipeOffset = 0 }
                }
            })
    }

    private func browser(_ current: URL, width: CGFloat) -> some View {
        NavigationStack {
            BrowserWebView(url: url, page: page, edgeSwipe: edgeSwipe(width: width))
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(current.host.map { $0.replacingOccurrences(of: "www.", with: "") } ?? "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button("Back", systemImage: "chevron.backward") { page.webView?.goBack() }
                            .disabled(!page.canGoBack)
                        Button("Forward", systemImage: "chevron.forward") { page.webView?.goForward() }
                            .disabled(!page.canGoForward)
                        Spacer()
                        ShareLink(item: current)
                        Button("Open in Safari", systemImage: "safari") {
                            // x-safari-https opens Safari rather than handing the link to an app.
                            let safari = URL(string: "x-safari-" + current.absoluteString) ?? current
                            openURL(safari) { accepted in
                                if !accepted { openURL(current) }
                            }
                        }
                    }
                }
        }
    }
}

// Tracks the browser's page so the toolbar can follow it.
@MainActor
final class BrowserPage: ObservableObject {
    @Published var url: URL?
    @Published var canGoBack = false
    @Published var canGoForward = false
    private(set) weak var webView: WKWebView?
    private var observations: [NSKeyValueObservation] = []

    func attach(_ webView: WKWebView) {
        self.webView = webView
        observations = [
            webView.observe(\.url) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.url = view.url }
            },
            webView.observe(\.canGoBack) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoBack = view.canGoBack }
            },
            webView.observe(\.canGoForward) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoForward = view.canGoForward }
            },
        ]
    }
}

// Reports a swipe in from the left edge, which the browser uses to close.
struct EdgeSwipe {
    // The swipe's distance so far.
    let changed: (CGFloat) -> Void
    // Its final distance and speed.
    let ended: (CGFloat, CGFloat) -> Void
}

private struct BrowserWebView: UIViewRepresentable {
    let url: URL
    let page: BrowserPage
    let edgeSwipe: EdgeSwipe

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: WebProfile.configuration())
        // Swiping from the left edge goes back while there's a page to go back to.
        webView.allowsBackForwardNavigationGestures = true
        // On the first page it closes the browser instead.
        let pan = UIScreenEdgePanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.edges = .left
        pan.delegate = context.coordinator
        webView.addGestureRecognizer(pan)
        page.attach(webView)
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.edgeSwipe = edgeSwipe
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(edgeSwipe: edgeSwipe)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var edgeSwipe: EdgeSwipe

        init(edgeSwipe: EdgeSwipe) {
            self.edgeSwipe = edgeSwipe
        }

        @objc func pan(_ recognizer: UIScreenEdgePanGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let translation = recognizer.translation(in: view.window).x
            switch recognizer.state {
            case .changed:
                edgeSwipe.changed(translation)
            case .ended:
                edgeSwipe.ended(translation, recognizer.velocity(in: view.window).x)
            case .cancelled, .failed:
                edgeSwipe.ended(0, 0)
            default:
                break
            }
        }

        // The web view's own back swipe handles the edge while it can go back.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            !((recognizer.view as? WKWebView)?.canGoBack ?? false)
        }
    }
}

// Pages outside Reddit open in a Safari view, presented by UIKit rather than as a
// SwiftUI cover so it keeps its own swipe in from the left edge to close.
@MainActor
enum SafariView {
    static func present(_ url: URL) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        top.present(SFSafariViewController(url: url), animated: true)
    }
}

// Sits beside "Saved" in the header: the Royal Saved website shows the same saved
// posts, synced through iCloud, in a browser. Opens in Safari, where its Apple
// sign-in stays.
struct SavedOnWebLink: View {
    static let url = URL(string: "https://royal.tinyk.ing/saved/")!

    var body: some View {
        Link(destination: Self.url) {
            Image(systemName: "globe")
                .font(.body.weight(.medium))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .foregroundStyle(.tint)
        }
        .accessibilityLabel("Saved on the web")
        .accessibilityHint("Opens your saved posts at royal.tinyk.ing in Safari")
    }
}

// Login buttons for logged-out feeds. Logging in doesn't load anything; the feed loads
// at the next pull to refresh.
struct LoginCard: View {
    @EnvironmentObject private var store: FeedStore
    @State private var loggingIn: FeedSource?
    let sources: [FeedSource]
    // Sources that are off, offered to turn on; only on Home before sources are chosen.
    var offered: [FeedSource] = []
    // The feeds the card is for.
    let keys: [FeedKey]
    private var title: String {
        if !offered.isEmpty { return "Set up your feeds" }
        return keys.count > 1 ? "Log in to see your feeds" : "Log in to \(sources[0].title)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title3.bold())
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ForEach(sources) { source in
                Button {
                    loggingIn = source
                } label: {
                    HStack {
                        Image(systemName: "person.crop.circle")
                        Text("Log in to \(source.title)")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
            // Turning one on adds it to the feed, and counts as choosing sources, so
            // these offers go away; Settings has the rest.
            ForEach(offered) { source in
                Button {
                    withAnimation { store.setEnabled(source, true) }
                } label: {
                    HStack {
                        Image(systemName: "plus.circle")
                        Text("Turn on \(source.title)")
                        Spacer()
                    }
                    .padding(12)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: PostRow.cornerRadius))
        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        // Check the login cookies once the page is closed.
        .sheet(item: $loggingIn, onDismiss: checkLogin) { source in
            NavigationStack {
                LoginPage(title: source.title, url: source.loginURL!)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { loggingIn = nil }
                        }
                    }
            }
        }
    }

    // Kept short; the title says what to log in to, and closing the page is what
    // checks the login.
    private var message: String {
        sources.isEmpty ? "Turn on the sources you'd like in your feed." : "Once logged in, tap Done."
    }

    private func checkLogin() {
        Task { await store.refreshLoginStatus() }
    }
}

struct RefreshRun: Equatable {
    let id: Int
    var finished = false
    var scrollToDivider = false
}

private enum HomeFeedRow: Identifiable {
    enum ID: Hashable {
        case post(String)
        case divider
    }

    case post(FeedPost)
    case divider(Date)

    var id: ID {
        switch self {
        case .post(let post): .post(post.id)
        case .divider: .divider
        }
    }
}

// In the header during a refresh: each source's progress, then how it went, one at a time.
struct RefreshStatus: View {
    enum Phase: Equatable {
        case loading
        // How many posts are new, where the feed tells new from seen.
        case done(new: Int?)
        case failed
    }

    struct Item {
        let key: FeedKey
        let phase: Phase
    }

    // Seconds each source stays up before the next scrolls in.
    static let interval = 1.5

    // Never empty; the feed leaves the status out when no source is refreshing.
    let items: [Item]
    let finished: Bool
    @State private var index = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let item = items[index % items.count]
        ZStack {
            line(item)
                .id(item.key)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)))
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(items.map { "\($0.key.title) \(detail($0.phase))" }.joined(separator: ", "))
        // Starts over with the first source when the results come in.
        .task(id: finished) {
            index = 0
            guard items.count > 1 else { return }
            while true {
                try? await Task.sleep(for: .seconds(Self.interval))
                if Task.isCancelled { return }
                withAnimation(.easeInOut(duration: 0.3)) { index += 1 }
            }
        }
    }

    private func line(_ item: Item) -> some View {
        HStack(spacing: 4) {
            Image(systemName: item.key.isRecommendation ? "sparkles" : item.key.source.symbolName)
                .foregroundStyle(.secondary)
            icon(item.phase)
                .frame(width: 14)
            if case .done(let new?) = item.phase {
                Text(new.formatted())
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .lineLimit(1)
    }

    @ViewBuilder
    private func icon(_ phase: Phase) -> some View {
        switch phase {
        case .loading:
            ProgressView()
                .controlSize(.mini)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    private func detail(_ phase: Phase) -> String {
        switch phase {
        case .loading: "Refreshing…"
        case .done(nil): "Updated"
        case .done(0): "Nothing new"
        case .done(let new?): "\(new) new"
        case .failed: "Couldn't refresh"
        }
    }
}

// Comes in from the edge the feed is pulled away from: from the bottom, the horse fills with
// gold from the bottom up; from the top, the king fills from the top down. Once full, letting
// go does what the caption says.
struct PullIndicator: View {
    let prompt: String
    let release: String
    let distance: CGFloat
    let threshold: CGFloat
    var edge = VerticalEdge.bottom

    static func refresh(distance: CGFloat, threshold: CGFloat) -> PullIndicator {
        PullIndicator(prompt: "Pull down to refresh", release: "Release to refresh",
                      distance: distance, threshold: threshold, edge: .top)
    }

    private var isTop: Bool { edge == .top }
    private var imageName: String { isTop ? "PullKing" : "PullHorse" }
    // The art's width over its height.
    private var aspect: CGFloat { isTop ? 240 / 340 : 360 / 315 }
    private var width: CGFloat { isTop ? 48 : 80 }
    private var height: CGFloat { width / aspect }

    private var progress: CGFloat { min(distance / threshold, 1) }
    private var armed: Bool { distance >= threshold }
    private var scale: CGFloat { armed ? 1.15 : 0.7 + 0.3 * progress }
    // The laid-out height, before the art's scale.
    @State private var laidOutHeight: CGFloat = 0
    // From the top, how far it sits above where it would rest, so that its bottom, scaled art
    // included, stays a little above the top card as the gap opens and never runs over it.
    private var topOffset: CGFloat {
        let bottom = laidOutHeight + height * (scale - 1) + 6
        return min(0, distance - bottom)
    }

    var body: some View {
        VStack(spacing: 6) {
            if isTop { caption }
            ZStack {
                art
                    .opacity(0.8)
                // The art is light gray, so multiplying keeps its shading and lines in gold.
                art
                    .colorMultiply(.royalAccent)
                    .mask(alignment: isTop ? .top : .bottom) {
                        Rectangle().frame(height: height * progress)
                    }
            }
            .frame(width: width, height: height)
            .scaleEffect(scale, anchor: isTop ? .top : .center)
            if !isTop { caption }
        }
        .padding(isTop ? .top : .bottom, 8)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { laidOutHeight = $0 }
        .opacity(Double(progress))
        // Comes in with the gap the pull opens, rather than ahead of it.
        .offset(y: isTop ? topOffset : max(0, threshold - distance) * 0.6)
        .animation(.spring(duration: 0.25), value: armed)
        .sensoryFeedback(.impact(weight: .medium), trigger: armed) { _, armed in armed }
    }

    private var caption: some View {
        Text(armed ? release : prompt)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
    }

    private var art: some View {
        Image(imageName)
            .resizable()
            .scaledToFit()
    }
}

// Marks where Home's posts from the previous refresh begin.
struct RefreshDivider: View {
    let prefix: String
    let date: Date

    var body: some View {
        VStack(spacing: 8) {
            Image("PullHorse")
                .resizable()
                .scaledToFit()
                .colorMultiply(.royalAccent)
                .frame(width: 64, height: 64 * 315 / 360)
                .accessibilityHidden(true)
            Text("↑ New ↑")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityLabel("New posts above")
            HStack(spacing: 10) {
                line
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                line
            }
        }
        .padding(.vertical, 12)
        .listRowInsets(EdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 20))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private var line: some View {
        Rectangle()
            .fill(.tint.opacity(0.6))
            .frame(height: 1)
    }

    private var label: String {
        "\(prefix) · \(Self.time(date))"
    }

    // Just the time for today, with the date before that.
    static func time(_ date: Date) -> String {
        date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
    }
}

struct PostRow: View {
    let post: FeedPost
    var showsDate = true
    var layout = FeedLayout.list
    var saved = false
    // The video in the docked player; outlined so it's easy to find in the list.
    var playing = false
    var onMediaTap: ((RedditMedia) -> Void)?
    @AppStorage(Preference.feedTextSize) private var textSize = FeedTextSize.standard

    static let cornerRadius: CGFloat = 14
    private static let inset: CGFloat = 12
    // Taller images are letterboxed to a square so one image can't fill the screen.
    private static let tallestImageAspect = 1.0

    var body: some View {
        Group {
            if layout == .cards {
                card
            } else {
                row
                    .padding(Self.inset)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottomTrailing) {
            if !badgesOnThumbnail {
                badges
                    .font(.caption)
                    .padding(Self.inset)
            }
        }
        .feedTextSize(textSize)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
        .overlay {
            if playing {
                RoundedRectangle(cornerRadius: Self.cornerRadius)
                    .strokeBorder(.tint, lineWidth: 2)
            } else {
                // Keeps the tile's edge in sight when an image runs dark to its edges, as a
                // screenshot of a dark app does; in dark mode it would blend into the page.
                RoundedRectangle(cornerRadius: Self.cornerRadius)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            }
        }
        .accessibilityValue(playing ? "Playing" : "")
    }

    // Text with a small thumbnail on the right.
    private var row: some View {
        HStack(alignment: .top, spacing: 12) {
            details
            Spacer(minLength: 0)
            if thumbnail != nil || redditMedia?.isVideo == true {
                mediaTarget {
                    Group {
                        if let thumbnail {
                            CachedImage(url: thumbnail, fallbackURL: post.redditImageURL) { image in
                                if let image {
                                    image.resizable().scaledToFill()
                                } else {
                                    Color.secondary.opacity(0.1)
                                }
                            }
                        } else {
                            Color.secondary.opacity(0.1)
                        }
                    }
                    .frame(width: 96, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(alignment: .bottomTrailing) {
                        if saved || post.recommended == true {
                            badges
                                .font(.caption2)
                                .padding(4)
                                .background(.regularMaterial, in: Capsule())
                                .padding(4)
                        }
                    }
                }
            }
        }
    }

    // Leave room for the badges so saving a post doesn't change its height.
    private var badgesOnThumbnail: Bool {
        layout != .cards && (thumbnail != nil || redditMedia?.isVideo == true)
    }

    private var badges: some View {
        HStack(spacing: 4) {
            if post.recommended == true {
                Image(systemName: "sparkles")
                    .foregroundStyle(Color.royalAccent)
                    .accessibilityLabel("Recommended")
            }
            if saved {
                Image(systemName: "heart.fill")
                    .foregroundStyle(.pink)
                    .accessibilityLabel("Saved")
            }
        }
        .allowsHitTesting(false)
    }

    // A large image across the top of the tile with the text below.
    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let thumbnail, post.videoId != nil {
                // Video thumbnails are letterboxed 4:3; crop them to the 16:9 frame.
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        CachedImage(url: thumbnail) { image in
                            if let image {
                                image.resizable().scaledToFill()
                            } else {
                                Color.secondary.opacity(0.1)
                            }
                        }
                    }
                    .clipped()
            } else if thumbnail != nil || redditMedia?.isVideo == true {
                mediaTarget {
                    // Reddit and RSS images keep their own shape, capped so tall ones don't fill the
                    // screen; narrow ones sit on a blurred copy of themselves across the tile,
                    // so the sides match the image in light and dark mode rather than leaving
                    // bars that read as a gap in the tile. The frame comes from Reddit's
                    // reported size, not the loaded image, so the tile doesn't change height
                    // when the image arrives; a list that resizes rows as you scroll back up
                    // jumps around.
                    Color.secondary.opacity(0.08)
                        .aspectRatio(max(post.imageAspect ?? (redditMedia?.isVideo == true ? 16 / 9 : 4 / 3),
                                         Self.tallestImageAspect), contentMode: .fit)
                        .overlay {
                            if let thumbnail {
                                CachedImage(url: thumbnail, fallbackURL: post.redditImageURL) { image in
                                    if let image {
                                        image.resizable().scaledToFit()
                                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                                            .background {
                                                image.resizable().scaledToFill()
                                                    .blur(radius: 24, opaque: true)
                                                    .overlay(Color.black.opacity(0.15))
                                            }
                                    } else {
                                        // Keep the image-loading task mounted while the cache is empty.
                                        Color.clear
                                    }
                                }
                            }
                        }
                        .clipped()
                }
            }
            details
                .padding(Self.inset)
        }
    }

    private var redditMedia: RedditMedia? { post.redditMedia }

    @ViewBuilder
    private func mediaTarget<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if let redditMedia, let onMediaTap {
            content()
                .overlay {
                    if redditMedia.isVideo {
                        Image(systemName: "play.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.white, .black.opacity(0.6))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { onMediaTap(redditMedia) }
                .accessibilityLabel(redditMedia.isVideo ? "Play video" : "View image")
                .accessibilityAddTraits(.isButton)
        } else {
            content()
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(post.title)
                .font(layout == .cards ? .headline : .body)
            // Baseline-aligned so the icon stays on the first line when the details wrap.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if playing {
                    Image(systemName: "speaker.wave.2.fill")
                        .foregroundStyle(.tint)
                } else {
                    Image(systemName: post.source.symbolName)
                        .accessibilityLabel(post.source.title)
                        .foregroundStyle(color)
                }
                Text(meta)
                    .foregroundStyle(.secondary)
                if !badgesOnThumbnail {
                    Spacer(minLength: 0)
                    HStack(spacing: 4) {
                        if post.recommended == true { Image(systemName: "sparkles") }
                        Image(systemName: "heart.fill")
                    }
                    .hidden()
                }
            }
            .font(.caption)
        }
    }

    private var color: Color {
        switch post.source {
        case .reddit: .orange
        case .rss: .teal
        case .youtube: .red
        }
    }

    private var thumbnail: URL? {
        // hqdefault exists for every video; larger sizes can be missing.
        if let videoId = post.videoId { return URL(string: "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg") }
        return post.image.flatMap(URL.init(string:)) ?? post.redditImageURL
    }

    private var meta: String {
        var parts = [post.label]
        if let score = post.score { parts.append(Self.count(score, "pt")) }
        if let comments = post.comments { parts.append(Self.count(comments, "comment")) }
        if showsDate {
            if let created = post.created { parts.append(Self.age(Date().timeIntervalSince1970 - created)) }
            if let published = post.published, !published.isEmpty { parts.append(Self.shortAge(published, publishedAt: post.publishedAt)) }
        }
        return parts.joined(separator: " · ")
    }

    // "1 comment", "12 comments", "1.2K comments".
    private static func count(_ value: Int, _ noun: String) -> String {
        let number = value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
        return "\(number) \(noun)\(value == 1 ? "" : "s")"
    }

    private static let ageUnits: [(seconds: Double, suffix: String)] = [
        (31_536_000, "y"), (2_592_000, "mo"), (604_800, "w"), (86_400, "d"), (3_600, "h"), (60, "m"),
    ]

    // Ages in the largest whole unit: "now", "5m", "3h", "2d", "4w", "3mo", "1y".
    private static func age(_ seconds: Double) -> String {
        for unit in ageUnits where seconds >= unit.seconds {
            return "\(Int(seconds / unit.seconds))\(unit.suffix)"
        }
        return "now"
    }

    private static let ageSeconds: [String: Double] = [
        "second": 1, "sec": 1, "s": 1, "minute": 60, "min": 60, "m": 60, "hour": 3_600, "hr": 3_600, "h": 3_600,
        "day": 86_400, "d": 86_400, "week": 604_800, "wk": 604_800, "w": 604_800,
        "month": 2_592_000, "mo": 2_592_000, "year": 31_536_000, "yr": 31_536_000, "y": 31_536_000,
    ]

    // YouTube writes "6 minutes ago", "23h ago" or "Streamed 2 hours ago"; shorten those to match the
    // other sources' "6m". Other text, like "Live" or "Scheduled for…", stays as it is.
    // That text is as old as the fetch, so the age counts from `publishedAt` when there is one.
    private static func shortAge(_ published: String, publishedAt: Double?) -> String {
        guard let age = publishedAge(published) else { return published }
        let seconds = publishedAt.map { Date().timeIntervalSince1970 - $0 } ?? age.seconds
        return age.prefix + Self.age(seconds)
    }

    // The age in YouTube's text, and any "Streamed " or "Premiered " before it.
    private static func publishedAge(_ published: String) -> (prefix: String, seconds: Double)? {
        let pattern = /^(?<prefix>Streamed |Premiered )?(?<count>\d+)\s?(?<unit>second|sec|minute|min|hour|hr|day|week|wk|month|mo|year|yr|[smhdwy])s? ago$/
        guard let match = try? pattern.ignoresCase().wholeMatch(in: published.replacingOccurrences(of: "\u{a0}", with: " ")),
              let count = Double(match.count), let seconds = ageSeconds[match.unit.lowercased()] else { return nil }
        return (match.prefix.map { "\($0)" } ?? "", count * seconds)
    }
}

// AsyncImage forgets an image once its row scrolls away, so scrolling back shows the
// placeholder, refetches, and the row resizes when the image lands, jolting the list.
// This keeps decoded images in memory so returning rows draw at their final size at once.
@MainActor
enum ImageCache {
    static let images: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 200 * 1024 * 1024
        return cache
    }()

    static func image(for url: URL) -> UIImage? {
        images.object(forKey: url as NSURL)
    }

    static func load(_ url: URL, fallback: URL? = nil) async -> UIImage? {
        if let image = await loadImage(url) { return image }
        guard !Task.isCancelled, let fallback, fallback != url else { return nil }
        return await loadImage(fallback)
    }

    private static func loadImage(_ url: URL) async -> UIImage? {
        if let image = image(for: url) { return image }
        guard let (data, response) = try? await URLSession.shared.data(from: url) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        guard let decoded = UIImage(data: data) else { return nil }
        // Decode off the main thread so the first display doesn't hitch the scroll.
        let image = await decoded.byPreparingForDisplay() ?? decoded
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        images.setObject(image, forKey: url as NSURL, cost: Int(pixels) * 4)
        return image
    }
}

struct CachedImage<Content: View>: View {
    let url: URL
    var fallbackURL: URL? = nil
    @ViewBuilder let content: (Image?) -> Content
    @State private var loaded: (sources: [URL?], image: UIImage)?

    var body: some View {
        let sources = [url, fallbackURL]
        let image = loaded?.sources == sources ? loaded?.image : ImageCache.image(for: url)
        content(image.map { Image(uiImage: $0) })
            .task(id: sources) {
                guard image == nil, let fetched = await ImageCache.load(url, fallback: fallbackURL),
                      !Task.isCancelled else { return }
                loaded = (sources, fetched)
            }
    }
}

// Home with every source turned off: a way to Settings to turn some on.
struct NoSourcesCard: View {
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("No sources turned on")
                .font(.title3.bold())
            Text("Turn on Reddit, RSS or YouTube in Settings to fill your feed.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button(action: openSettings) {
                HStack {
                    Image(systemName: "gearshape")
                    Text("Open Settings")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: PostRow.cornerRadius))
        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

