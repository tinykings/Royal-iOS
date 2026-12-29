import SwiftUI
import WebKit

struct SettingsView: View {
    @EnvironmentObject private var store: FeedStore
    @Environment(\.dismiss) private var dismiss
    @State private var diagnostics = ""
    let showsBothFeeds: Bool
    @AppStorage(Preference.homeOnLeft) private var homeOnLeft = false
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
                    if showsBothFeeds {
                        Picker("Home side", selection: $homeOnLeft) {
                            Text("Left").tag(true)
                            Text("Right").tag(false)
                        }
                    }
                    Toggle("Include recommendations", isOn: $store.includeRecommendations)
                } header: {
                    Text("Feed")
                } footer: {
                    Text("Royal switches to List during video playback. Pull down to load recommendations from Reddit and YouTube.")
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
            .navigationDestination(for: AccountDestination.self) { destination in
                switch destination {
                case .account(let source):
                    SourceAccountView(source: source)
                case .login(let source):
                    if let url = source.loginURL {
                        LoginPage(title: source.title, url: url)
                    }
                }
            }
        }
    }

    private enum AccountDestination: Hashable {
        case account(FeedSource)
        case login(FeedSource)
    }

    private func loginLink(_ source: FeedSource) -> some View {
        let signedIn = store.loggedIn[source] == true
        return NavigationLink(value: signedIn ? AccountDestination.account(source) : .login(source)) {
            LabeledContent("\(source.title) Login", value: signedIn ? "Logged in" : "Not logged in")
        }
    }

    // "0.1 (1)": marketing version and build number.
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

private struct SourceAccountView: View {
    @EnvironmentObject private var store: FeedStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingLogOut = false
    @State private var loggingOut = false
    let source: FeedSource

    var body: some View {
        let cookies = store.loginCookies[source] ?? []
        List {
            Section("Login Cookies") {
                if cookies.isEmpty {
                    Text("No cookie details available.")
                        .foregroundStyle(.secondary)
                }
                ForEach(cookies) { cookie in
                    LabeledContent {
                        Text(expiration(cookie))
                    } label: {
                        Text(cookie.kind)
                        Text(cookie.name)
                            .font(.caption.monospaced())
                    }
                }
            }
            Section {
                Button("Log Out", role: .destructive) { confirmingLogOut = true }
                    .disabled(loggingOut)
                    .confirmationDialog("Log out of \(source.title)?", isPresented: $confirmingLogOut,
                                        titleVisibility: .visible) {
                        Button("Log Out", role: .destructive) {
                            loggingOut = true
                            Task {
                                await store.logOut(source)
                                dismiss()
                            }
                        }
                    } message: {
                        Text(source == .youtube
                             ? "Your YouTube feed will be empty until you log in again. This also signs out of Google in the app."
                             : "Your Reddit feed will be empty until you log in again.")
                    }
            }
        }
        .navigationTitle("\(source.title) Account")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.refreshLoginStatus() }
    }

    // WebKit may cap a cookie's lifetime below the expiration set by the service.
    private func expiration(_ cookie: LoginCookie) -> String {
        guard let expires = cookie.expires else { return "Until app closes" }
        return expires > Date() ? "Expires \(expires.formatted(date: .abbreviated, time: .shortened))" : "Expired"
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
