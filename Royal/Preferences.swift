import SwiftUI

// Preferences stored on this device.
enum Preference {
    static let homeOnLeft = "homeOnLeft"
    static let feedLayout = "feedLayout"
    static let includeRecommendations = "includeRecommendations"
    // The RSS feeds, as JSON; unset until the list is first changed.
    static let rssFeeds = "rssFeeds"
}

// How posts are shown throughout the app.
enum FeedLayout: String, CaseIterable, Identifiable {
    case list, cards

    var id: String { rawValue }
    var title: String { self == .list ? "List" : "Cards" }
}
