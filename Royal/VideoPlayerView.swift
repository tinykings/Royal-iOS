import SwiftUI
import WebKit

// Keep the same web view when expanding from a feed to the whole display.
// Compact landscape expands automatically. On a wide display the player bar
// also offers a way to expand and return without using YouTube's controls.
struct VideoPanel: View {
    @EnvironmentObject private var store: FeedStore
    let post: FeedPost
    let expanded: Bool
    let toggleFullscreen: (() -> Void)?

    @State private var player = YouTubePlayer.Coordinator()
    @State private var openingYouTube = false
    @State private var showOpenError = false

    var body: some View {
        VStack(spacing: 0) {
            YouTubePlayer(videoId: post.videoId ?? "", coordinator: player)
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil)
            if !expanded {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(post.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(post.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Playing \(post.title), \(post.label)")
                    Spacer(minLength: 0)
                    playerControls
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground), ignoresSafeAreaEdges: [])
            }
        }
        // Center the video across the display, but keep the controls inside the safe area.
        .ignoresSafeArea(edges: expanded ? .horizontal : [])
        .overlay(alignment: .topTrailing) {
            if expanded {
                playerControls
                    .foregroundStyle(.white)
                    .padding(4)
            }
        }
        .background(Color.black, ignoresSafeAreaEdges: expanded ? .all : .top)
        .accessibilityAddTraits(expanded ? .isModal : [])
        .statusBarHidden(expanded)
        .alert("Couldn’t open YouTube", isPresented: $showOpenError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Make sure the YouTube app is installed and set to open YouTube links. You can keep watching here.")
        }
    }

    private var playerControls: some View {
        let layout = expanded ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            if let toggleFullscreen {
                Button(expanded ? "Exit Full Screen" : "Full Screen",
                       systemImage: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       action: toggleFullscreen)
            }
            Button("Open in YouTube", systemImage: "arrow.up.forward.app") {
                Task { await openInYouTube() }
            }
            .disabled(openingYouTube || post.videoId == nil)
            Button("Close", systemImage: "xmark") {
                store.playingVideo = nil
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(PlayerButtonStyle(expanded: expanded))
    }

    private func openInYouTube() async {
        guard !openingYouTube, let videoId = post.videoId else { return }
        openingYouTube = true
        defer { openingYouTube = false }

        let position = try? await player.webView?.evaluateJavaScript("""
            document.querySelector('.ad-showing') ? 0 : document.querySelector('video')?.currentTime
            """) as? Double
        guard store.playingVideo?.id == post.id else { return }
        let url = YouTubePlayer.watchURL(videoId: videoId, position: position)
        // Leave playback untouched if iOS can't route the link to the app.
        if await UIApplication.shared.open(url, options: [.universalLinksOnly: true]) {
            player.webView?.pauseAllMediaPlayback(completionHandler: nil)
            if store.playingVideo?.id == post.id { store.playingVideo = nil }
        } else {
            showOpenError = true
        }
    }

    private struct PlayerButtonStyle: ButtonStyle {
        let expanded: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.body.weight(.semibold))
                .frame(width: 32, height: 32)
                .background(expanded ? Color.black.opacity(0.65) : Color.secondary.opacity(0.2), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.5 : 1)
        }
    }
}

// Plays YouTube's embed page as the top-level document so it shares the app's
// YouTube login. If the embed fails (blocked embedding, missing-referrer error 153),
// it falls back to the mobile watch page.
struct YouTubePlayer: UIViewRepresentable {
    // Embeds without a referrer fail with error 153, so loads name the project's site.
    private static let referrer = "https://royal.tinyk.ing/"

    let videoId: String

    let coordinator: Coordinator

    static func watchURL(videoId: String, position: Double?) -> URL {
        var components = URLComponents(string: "https://www.youtube.com/watch")!
        components.queryItems = [URLQueryItem(name: "v", value: videoId)]
        if let position, position >= 1, let seconds = Int(exactly: position.rounded(.down)) {
            components.queryItems?.append(URLQueryItem(name: "t", value: "\(seconds)s"))
        }
        return components.url!
    }

    func makeCoordinator() -> Coordinator { coordinator }

    func makeUIView(context: Context) -> WKWebView {
        let config = WebProfile.configuration()
        config.allowsInlineMediaPlayback = true
        // No picture-in-picture: video plays only while the app is on screen.
        config.allowsPictureInPictureMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = []
        // YouTube's fullscreen button needs element fullscreen.
        config.preferences.isElementFullscreenEnabled = true
        // The embed page shows its error inside the player; report it so we can fall back.
        // Embeds fail as they load, so the check stops once the video plays, or after 30 s.
        config.userContentController.addUserScript(WKUserScript(source: """
            if (location.pathname.startsWith("/embed/")) {
              let checks = 0;
              const check = setInterval(() => {
                const error = document.querySelector(".ytp-error");
                const video = document.querySelector("video");
                if (error) {
                  clearInterval(check);
                  window.webkit.messageHandlers.playerError.postMessage(error.innerText.slice(0, 200));
                } else if ((video && video.currentTime > 0) || ++checks >= 60) {
                  clearInterval(check);
                }
              }, 500);
            }
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController.add(context.coordinator, name: "playerError")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        context.coordinator.webView = webView
        context.coordinator.loadEmbed(videoId: videoId)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "playerError")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        private var videoId = ""
        weak var webView: WKWebView?
        private var fellBack = false

        func loadEmbed(videoId: String) {
            self.videoId = videoId
            var components = URLComponents(string: "https://www.youtube.com/embed/\(videoId)")!
            components.queryItems = [
                URLQueryItem(name: "autoplay", value: "1"),
                URLQueryItem(name: "playsinline", value: "1"),
                URLQueryItem(name: "rel", value: "0"),
                URLQueryItem(name: "origin", value: String(YouTubePlayer.referrer.dropLast())),
            ]
            var request = URLRequest(url: components.url!)
            request.setValue(YouTubePlayer.referrer, forHTTPHeaderField: "Referer")
            webView?.load(request)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !fellBack else { return }
            fellBack = true
            #if DEBUG
            NSLog("Royal embed error for %@: %@", videoId, String(describing: message.body))
            #endif
            webView?.load(URLRequest(url: URL(string: "https://m.youtube.com/watch?v=\(videoId)")!))
        }
    }
}
