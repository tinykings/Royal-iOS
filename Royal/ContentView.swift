import SwiftUI

struct ContentView: View {
    @StateObject private var store = FeedStore()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @AppStorage(Preference.homeOnLeft) private var homeOnLeft = false
    @State private var savedOnly = false
    @State private var playingFromSaved = false
    @State private var browsers = FeedBrowsers()
    @State private var fullscreen = false
    @State private var playerHeight: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let split = Self.showsBothFeeds(in: size)
            let expanded = fullscreen || (!split && verticalSizeClass == .compact)
            let hidden = expanded && store.playingVideo != nil
            let fullBrowser = browsers.fullScreenPane(split: split)
            let widths = FeedWidths(available: size.width, toolbar: geometry.safeAreaInsets.trailing, split: split)
            let homeWidth = homeOnLeft ? widths.left : widths.right
            let savedWidth = homeOnLeft ? widths.right : widths.left
            let homeSide: Alignment = homeOnLeft ? .topLeading : .topTrailing
            let savedSide: Alignment = homeOnLeft ? .topTrailing : .topLeading

            ZStack(alignment: .top) {
                ZStack {
                    feed(saved: split ? .constant(false) : $savedOnly, split: split,
                         hasPlayer: !split || !playingFromSaved)
                        .accessibilityHidden(fullBrowser != nil || browsers.pages[.home] != nil)
                        .frame(width: homeWidth)
                        .frame(maxWidth: .infinity, alignment: homeSide)
                    if split {
                        Color(uiColor: .separator).frame(width: 1)
                            .padding(.leading, widths.left)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        feed(saved: .constant(true), split: true, hasPlayer: playingFromSaved)
                            .accessibilityHidden(fullBrowser != nil || browsers.pages[.saved] != nil)
                            .frame(width: savedWidth)
                            .frame(maxWidth: .infinity, alignment: savedSide)
                    }
                }
                .opacity(hidden ? 0 : 1)
                .allowsHitTesting(!hidden)
                .accessibilityHidden(hidden)

                // Keep the same web view alive when folding or swapping sides.
                if let post = store.playingVideo {
                    VideoPanel(post: post, expanded: expanded,
                               toggleFullscreen: split || fullscreen ? { fullscreen.toggle() } : nil)
                        .id(post.id)
                        .accessibilityHidden(!hidden && (fullBrowser != nil || browsers.pages[playingFromSaved ? .saved : .home] != nil))
                        .frame(width: expanded ? size.width : (playingFromSaved ? savedWidth : homeWidth), height: expanded ? size.height : nil)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if !expanded { playerHeight = height }
                        }
                        .frame(maxWidth: .infinity, alignment: playingFromSaved ? savedSide : homeSide)
                }
                // Resize in place so expanding, swapping sides and folding retain web history.
                ForEach(FeedPane.allCases, id: \.self) { pane in
                    if let url = browsers.pages[pane] {
                        let full = fullBrowser == pane
                        let visible = !hidden && (fullBrowser == nil || full)
                        AppBrowser(url: url, expanded: full,
                                   toggleFullscreen: split ? { browsers.toggleFullscreen(pane) } : nil,
                                   close: { browsers.close(pane) })
                            .frame(width: full ? size.width : (pane == .saved ? savedWidth : homeWidth))
                            // Clip sideways swipes at the divider, including the bars outside the safe area.
                            .clipped()
                            .ignoresSafeArea(.container, edges: .vertical)
                            .frame(maxWidth: .infinity, alignment: pane == .saved ? savedSide : homeSide)
                            .opacity(visible ? 1 : 0)
                            .allowsHitTesting(visible)
                            .accessibilityHidden(!visible)
                    }
                }
            }
            .feedToolbarLayout(split: split)
        }
        .background(Color(.systemGroupedBackground), ignoresSafeAreaEdges: .all)
        .onChange(of: store.playingVideo?.id) { fullscreen = false }
        .task(id: store.combinedKeys) { await store.load(store.combinedKeys) }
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
        .task { await store.refreshLoginStatus() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                store.savedSync.scheduleSync(after: 0)
            } else if phase == .background {
                // The sync library's routine writes wait a moment; don't leave one waiting.
                store.savedSync.writeNow()
            }
        }
        .tint(.royalAccent)
        .environmentObject(store)
    }

    static func showsBothFeeds(in size: CGSize) -> Bool {
        // Leave room for two feeds and for scrolling below a docked video.
        size.width > size.height && size.width >= 620 && size.height >= 500
    }

    private func feed(saved: Binding<Bool>, split: Bool, hasPlayer: Bool) -> some View {
        let docked = hasPlayer && store.playingVideo != nil
        return FeedListView(savedOnly: saved, showsBothFeeds: split,
                            showsSettings: !split || saved.wrappedValue == homeOnLeft,
                            hasPlayer: docked, play: { post in
            playingFromSaved = saved.wrappedValue
            savedOnly = playingFromSaved
            store.playingVideo = post
        }, openInPane: { url in
            browsers.open(url, in: saved.wrappedValue ? .saved : .home)
        }, keys: store.combinedKeys)
        .padding(.top, docked ? playerHeight : 0)
    }
}

private extension View {
    @ViewBuilder
    func feedToolbarLayout(split: Bool) -> some View {
        if #available(iOS 27.1, *) {
            // Keep Settings in the top row even when the Duo uses its cover display.
            toolbarVerticalBehavior(split ? .automatic : .disabled)
        } else {
            self
        }
    }
}

struct FeedWidths {
    let left: CGFloat
    let right: CGFloat

    init(available: CGFloat, toolbar: CGFloat, split: Bool) {
        // Preserve the right pane’s original half of the display when the system reserves its toolbar.
        right = split ? (available + toolbar - 1) / 2 : available
        left = split ? available - right - 1 : available
    }
}

enum FeedPane: CaseIterable { case home, saved }

struct FeedBrowsers {
    private(set) var pages: [FeedPane: URL] = [:]
    private var expanded: FeedPane?
    private var mostRecent: FeedPane?

    mutating func open(_ url: URL, in pane: FeedPane) {
        pages[pane] = url
        mostRecent = pane
    }

    mutating func toggleFullscreen(_ pane: FeedPane) {
        expanded = expanded == pane ? nil : pane
        mostRecent = pane
    }

    mutating func close(_ pane: FeedPane) {
        pages[pane] = nil
        if expanded == pane { expanded = nil }
        if mostRecent == pane { mostRecent = pages.keys.first }
    }

    func fullScreenPane(split: Bool) -> FeedPane? {
        split ? expanded : mostRecent
    }
}
