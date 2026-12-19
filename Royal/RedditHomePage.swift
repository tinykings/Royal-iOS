import WebKit

// A normal page load shares the in-app Reddit login and lets Reddit render its Home feed.
@MainActor
final class RedditHomePage: NSObject, WKNavigationDelegate {
    private let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844),
                                    configuration: WebProfile.configuration())
    private var pending: CheckedContinuation<[FeedPost], Error>?
    private var navigation: WKNavigation?
    private var script = ""
    private var limit = 0
    private var selectedForYou = false

    private struct Snapshot: Decodable {
        let forYouURL: URL?
        let posts: [FeedPost]?
    }

    func posts(script: String, limit: Int) async throws -> [FeedPost] {
        self.script = script
        self.limit = limit
        webView.navigationDelegate = self
        let timeout = Task {
            try await Task.sleep(for: .seconds(25))
            finish(.failure(FeedError.failed("Reddit's For You feed didn’t load.")))
        }
        defer {
            timeout.cancel()
            // The menu components can load after the feed cards.
            if Task.isCancelled { webView.stopLoading() }
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                load(URL(string: "https://www.reddit.com/")!)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    // Keep the same page: a fresh For You load can show a different set of posts.
    func showFewerPosts(like post: FeedPost) async throws {
        let result = try await webView.callAsyncJavaScript(script + """
            return await Royal.showFewerRedditPosts(document, postID);
            """, arguments: ["postID": post.id], in: nil, contentWorld: .defaultClient)
        switch result as? String {
        case "applied":
            return
        case "unavailable":
            throw FeedError.failed("Reddit didn’t offer Show Fewer for this post.")
        default:
            throw FeedError.failed("Reddit didn’t confirm your feedback.")
        }
    }

    private func load(_ url: URL) {
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    private func finish(_ result: Result<[FeedPost], Error>) {
        let continuation = pending
        pending = nil
        continuation?.resume(with: result)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, url.scheme == "https", url.host == "www.reddit.com" else {
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        self.navigation = navigation
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard pending != nil else { return }
        if webView.url?.path.hasPrefix("/login") == true {
            finish(.failure(FeedError.notLoggedIn("Reddit")))
            return
        }
        Task {
            do {
                let result = try await webView.callAsyncJavaScript(script + """
                    for (let attempt = 0; attempt < 20; attempt++) {
                        const forYouURL = selectedForYou ? null : Royal.redditForYouURL(document, location.href);
                        if (forYouURL) return JSON.stringify({ forYouURL });
                        const posts = Royal.parseRedditHome(document, limit);
                        if (posts !== null) return JSON.stringify({ posts });
                        await new Promise((resolve) => setTimeout(resolve, 500));
                    }
                    return null;
                    """, arguments: ["limit": limit, "selectedForYou": selectedForYou],
                    in: nil, contentWorld: .defaultClient)
                guard pending != nil, self.navigation === navigation, let json = result as? String else { return }
                let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
                if let url = snapshot.forYouURL {
                    selectedForYou = true
                    load(url)
                } else if let posts = snapshot.posts {
                    finish(.success(posts))
                }
            } catch {
                // A page still loading can navigate again before its script returns.
                guard self.navigation === navigation else { return }
                finish(.failure(error))
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(navigation, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(navigation, error)
    }

    private func fail(_ navigation: WKNavigation?, _ error: Error) {
        guard self.navigation === navigation,
              (error as? URLError)?.code != .cancelled else { return }
        finish(.failure(error))
    }
}
