import SwiftUI
import WebKit

struct SettingsView: View {
    @EnvironmentObject private var store: FeedStore
    @Environment(\.dismiss) private var dismiss
    @State private var diagnostics = ""
    @State private var confirmingLogOut: FeedSource?
    @AppStorage(Preference.feedLayout) private var feedLayout = FeedLayout.cards
    @AppStorage(Preference.youtubePlayback) private var youtubePlayback = VideoPlayback.inApp
    @AppStorage(Preference.redditOpen) private var redditOpen = OpenTarget.link
    @AppStorage(Preference.feedTextSize) private var feedTextSize = FeedTextSize.standard

    var body: some View {
        NavigationStack {
            List {
                // The app's crown, its website, and its version, centered above everything else.
                Section {
                    VStack(spacing: 10) {
                        RoyalCrown()
                            .fill(Color.royalAccent)
                            .frame(width: 72, height: 72 / RoyalCrown.aspectRatio)
                            .accessibilityHidden(true)
                        Link("royal.tinyk.ing", destination: URL(string: "https://royal.tinyk.ing")!)
                            .font(.subheadline.weight(.medium))
                        Text("Version \(appVersion)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section {
                    VStack(spacing: 8) {
                        HStack(spacing: 12) {
                            Image(systemName: "textformat.size.smaller")
                                .accessibilityHidden(true)
                            Slider(value: textSizeStep, in: 0...Double(FeedTextSize.allCases.count - 1), step: 1) {
                                Text("Text size")
                            }
                            .accessibilityValue(feedTextSize.title)
                            Image(systemName: "textformat.size.larger")
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(.secondary)
                        // Live sample at the chosen size.
                        Text("The quick brown fox jumps over the lazy dog")
                            .font(.body)
                            .feedTextSize(feedTextSize)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 4)
                } header: {
                    HStack {
                        Text("Text Size")
                        Spacer()
                        Text(feedTextSize.title)
                    }
                } footer: {
                    Text("Sets the size of post text in every feed. Default follows the text size in the Settings app.")
                }
                Section {
                    Picker("View", selection: $feedLayout) {
                        ForEach(FeedLayout.allCases) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("Sources")
                } footer: {
                    Text("The layout applies to Home and Saved. Royal switches to List during in-app video playback. Royal is an independent reader and is unaffiliated with the services listed here.")
                }
                ForEach(FeedSource.allCases) { source in
                    Section {
                        Toggle(source.title, isOn: Binding {
                            store.isEnabled(source)
                        } set: {
                            store.setEnabled(source, $0)
                        })
                        if store.isEnabled(source) {
                            sourceSettings(source)
                        }
                    } footer: {
                        if store.isEnabled(source) {
                            sourceHelp(source)
                        }
                    }
                }
                SyncSection(sync: store.savedSync)
                #if DEBUG
                Section("Diagnostics") {
                    Button("Run diagnostics") {
                        Task {
                            diagnostics = "Running…"
                            diagnostics = await store.diagnostics()
                        }
                    }
                    cookieExpirations(.youtube)
                    cookieExpirations(.reddit)
                    if !diagnostics.isEmpty {
                        Text(diagnostics)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                    }
                }
                #endif
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            // Runs again when returning from a login page.
            .onAppear { Task { await store.refreshLoginStatus() } }
            .confirmationDialog(confirmingLogOut.map { "Log out of \($0.title)?" } ?? "",
                                isPresented: Binding { confirmingLogOut != nil } set: { if !$0 { confirmingLogOut = nil } },
                                titleVisibility: .visible, presenting: confirmingLogOut) { source in
                Button("Log Out", role: .destructive) {
                    Task { await store.logOut(source) }
                }
            } message: { source in
                Text(source == .youtube
                     ? "Your \(source.title) feed will be empty until you log in again. This also signs out of Google in the app."
                     : "Your \(source.title) feed will be empty until you log in again.")
            }
        }
    }

    @ViewBuilder
    private func sourceSettings(_ source: FeedSource) -> some View {
        if let url = source.loginURL {
            NavigationLink {
                LoginPage(title: source.title, url: url)
            } label: {
                LabeledContent("Account", value: status(source))
            }
            logOutButton(source)
        }
        switch source {
        case .reddit:
            Toggle("Include recommendations in Home", isOn: $store.includeRedditRecommendations)
            Picker("Tapping a post title opens", selection: $redditOpen) {
                ForEach(OpenTarget.allCases) { Text($0.title).tag($0) }
            }
        case .rss:
            NavigationLink {
                RSSFeedsView()
            } label: {
                LabeledContent("Feeds", value: "\(store.rssFeeds.count)")
            }
        case .youtube:
            Toggle("Include recommendations in Home", isOn: $store.includeYouTubeRecommendations)
            Picker("Play videos in", selection: $youtubePlayback) {
                ForEach(VideoPlayback.allCases) { Text($0.title).tag($0) }
            }
        }
    }

    @ViewBuilder
    private func sourceHelp(_ source: FeedSource) -> some View {
        switch source {
        case .reddit:
            Text("Log in with a username and password. Reddit’s Google sign-in is unavailable in Royal. Long-press a post to choose how to open it.")
        case .rss:
            Text("Add, remove, import or export feeds under Feeds. Swipe right or press and hold a post to open its comments, when available.")
        case .youtube:
            Text("YouTube feeds rely on undocumented page data and may break when YouTube changes its site.")
        }
    }

    // The slider works in Doubles; snap to a FeedTextSize step.
    private var textSizeStep: Binding<Double> {
        Binding {
            Double(feedTextSize.rawValue)
        } set: {
            feedTextSize = FeedTextSize(rawValue: Int($0.rounded())) ?? .standard
        }
    }

    // "0.1 (1)": marketing version and build number.
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    // When each login cookie runs out, as set by the service and capped by WebKit.
    // Shown under Diagnostics, so each row names its service.
    @ViewBuilder
    private func cookieExpirations(_ source: FeedSource) -> some View {
        if store.loggedIn[source] == true {
            ForEach(store.loginCookies[source] ?? []) { cookie in
                LabeledContent {
                    Text(expiration(cookie))
                } label: {
                    Text("\(source.title): \(cookie.kind)")
                    Text(cookie.name)
                        .font(.caption.monospaced())
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(source.title): \(cookie.kind), \(expiration(cookie))")
            }
        }
    }

    private func expiration(_ cookie: LoginCookie) -> String {
        guard let expires = cookie.expires else { return "Until app closes" }
        return expires > Date() ? "Expires \(expires.formatted(date: .abbreviated, time: .omitted))" : "Expired"
    }

    @ViewBuilder
    private func logOutButton(_ source: FeedSource) -> some View {
        if store.loggedIn[source] == true {
            Button("Log Out", role: .destructive) { confirmingLogOut = source }
        }
    }

    private func status(_ source: FeedSource) -> String {
        store.loggedIn[source] == true ? "Logged in" : "Not logged in"
    }
}

struct LoginPage: View {
    let title: String
    let url: URL

    var body: some View {
        WebView(url: url)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct WebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: WebProfile.configuration())
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}
