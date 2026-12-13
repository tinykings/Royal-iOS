import AVFoundation
import SwiftUI

@main
struct RoyalApp: App {
    init() {
        // Play video sound even with the silent switch on. There is no background audio
        // mode, so playback stops when the app leaves the screen.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)

        // Keep an existing layout choice when the old source settings agree.
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Preference.feedLayout) == nil {
            let previousLayouts = Set(["redditLayout", "rssLayout", "youtubeLayout"].compactMap {
                defaults.string(forKey: $0).flatMap(FeedLayout.init(rawValue:))
            })
            if previousLayouts.count == 1, let layout = previousLayouts.first {
                defaults.set(layout.rawValue, forKey: Preference.feedLayout)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
