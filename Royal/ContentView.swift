import SwiftUI

struct ContentView: View {
    @StateObject private var store = FeedStore()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        // Landscape has no room for the feed under the video.
        let expanded = verticalSizeClass == .compact
        let feedHidden = expanded && store.playingVideo != nil
        VStack(spacing: 0) {
            if let post = store.playingVideo {
                VideoPanel(post: post, expanded: expanded)
                    .id(post.id)
            }
            FeedListView(keys: store.combinedKeys)
                .frame(maxHeight: feedHidden ? 0 : .infinity)
                .opacity(feedHidden ? 0 : 1)
                .allowsHitTesting(!feedHidden)
                .accessibilityHidden(feedHidden)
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
}
