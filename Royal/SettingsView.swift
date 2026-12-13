import SwiftUI
import WebKit

struct SettingsView: View {
    @EnvironmentObject private var store: FeedStore
    @Environment(\.dismiss) private var dismiss
    @State private var diagnostics = ""
    @State private var confirmingLogOut: FeedSource?
    @AppStorage(Preference.feedLayout) private var feedLayout = FeedLayout.cards

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        RSSFeedsView()
                    } label: {
                        LabeledContent("RSS Feeds", value: "\(store.rssFeeds.count)")
                    }
                    loginLink(.reddit)
                    loginLink(.youtube)
                }
                Section {
                    Picker("View", selection: $feedLayout) {
                        ForEach(FeedLayout.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Include recommendations", isOn: $store.includeRecommendations)
                } header: {
                    Text("Feed")
                } footer: {
                    Text("Royal switches to List during video playback. Recommendations come from Reddit and YouTube.")
                }
                if !signedInSources.isEmpty {
                    Section {
                        ForEach(signedInSources) { source in
                            Button("Log Out of \(source.title)", role: .destructive) { confirmingLogOut = source }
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
                        Text("Royal is an independent reader and is unaffiliated with Reddit or YouTube.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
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

    private var signedInSources: [FeedSource] {
        [.reddit, .youtube].filter { store.loggedIn[$0] == true }
    }

    @ViewBuilder
    private func loginLink(_ source: FeedSource) -> some View {
        if let url = source.loginURL {
            NavigationLink {
                LoginPage(title: source.title, url: url)
            } label: {
                LabeledContent("\(source.title) Login", value: store.loggedIn[source] == true ? "Logged in" : "Not logged in")
            }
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
