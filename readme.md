# Royal

Website: <https://royal.tinyk.ing/> · Saved posts on the web: <https://royal.tinyk.ing/saved/> ([`saved/`](saved/README.md))

iOS app combining Reddit, RSS feeds, and your YouTube subscriptions in one feed. SwiftUI, no third-party dependencies.

## Features

- **Home** combines RSS, Reddit, and YouTube. Saving a post moves it from Home to **Saved**. Unsaving returns it to Home if it is still in the feed.
- On an unfolded iPhone Duo in landscape, Saved starts on the left and Home on the right. The left pane is narrower to make room for the system toolbar. Below Settings, tap the view button to switch between Cards and List, the arrows to swap Home and Saved, or the star to toggle recommendations. A filled star means recommendations are on. Royal remembers the order on that device. Links and comments open on the side you tapped. Use the double arrow to expand a page or return it to its side. Videos dock above the feed where you started them. Tap the expand button to fill the display. Rotating to portrait or folding the phone brings back the Home/Saved picker.
- **RSS**: any RSS 2.0, RSS 1.0 or Atom feeds, newest first, as cards with each item's image from the feed, or as a list. New installs start with Hacker News stories over 150 points ([hnrss](https://hnrss.org/)), Krebs on Security, Pitchfork's Best New Albums and The Verge. Manage feeds from the tab's list button or Settings › RSS › Feeds: paste a feed's address, or a website's to look up the feeds it offers; swipe to remove, drag to reorder; import or export an OPML file. Tapping an item opens its link; an item with its own comments page, like a Hacker News story, offers it on a swipe right or press and hold.
- **Reddit** offers **For You** from your signed-in Reddit Home feed, including recommended communities. **Top Today** shows posts from your followed subreddits or the one you pick from the menu. Tap a photo to zoom in or a video to play it full-screen. Tap the post title to open the link or comments, depending on your settings.
- **Recommendation feedback** — Swipe partway right on a Home recommendation or press and hold it. Choose **Show Fewer** for a recommended Reddit community or **Not Interested** for a YouTube video. Royal hides the Reddit post immediately and keeps it out of recommendations for this session. If Reddit confirms feedback, Royal also removes recommendations from that community for the session. Otherwise a brief notice explains the local dismissal. YouTube videos stay visible until YouTube confirms feedback.
- **YouTube**: your **Subscriptions** or the **Recommended** videos from your Home page, with any that are new since the last refresh first.
- Uses your Reddit and YouTube logins from in-app sign-in pages—no API keys or OAuth setup. Reddit links open with that login, so you can vote and reply.
- Plays YouTube videos in-app. Tap **Open in YouTube** to continue in the installed app at the current position when available. Switch back to Royal while the video plays to use Picture in Picture if YouTube allows it.
- **iCloud sync**: saved posts, and the posts the All feed has shown, sync through your private iCloud database (CloudKit) between your devices, and saved posts appear on [Royal Saved](saved/README.md) on the web ([format](docs/sync-schema.md)). It uses the Apple Account signed in to iCloud; until one is, saves stay on the device. The RSS feed list syncs with Royal Saved Settings through CloudKit and is backed up to iCloud key-value storage, so it returns on a new device or after reinstalling and follows changes made on your other devices (the most recent change wins).
- Caps Reddit posts at five per subreddit in All and the combined Top Today view. Excludes pinned and NSFW posts.
- The All feed's Reddit posts are a mix: today's Top read four pages down, together with Best, ordered so every subreddit's highest-scoring post comes before any subreddit's second. Top's first page alone is mostly the busiest subreddits, which left the quieter ones out. Best can bring in a post older than a day.
- The All feed puts posts new since the previous refresh first, then a line with that refresh's time and the posts from before it. Feeds only refresh when pulled down; tap the current tab to jump to the top.

## Build

Requires Xcode 16 or later; targets iOS 17.0+.

```sh
git clone git@github.com:tinykings/Royal-iOS.git
cd Royal-iOS
open Royal.xcodeproj
```

Select your signing team, then build and run on a simulator or device.

## How it works

Fetching and parsing lives in `sources.js`. A build phase copies it into the app bundle, and `FeedSession` runs it in a hidden `WKWebView`, routing its `fetch()` calls through `URLSession` with the web view's login cookies. For You reads the posts rendered by Reddit's Home page in a web view that shares the in-app login. RSS feeds can be on any site, so they are fetched natively in `RSSFeeds.swift` instead, with no cookies, and parsed with `XMLParser`. Requests go directly to Reddit, YouTube, and each feed's own site; there is no backend.

RSS replaced the Hacker News tab. Stored `hn` sources, settings and saved posts read as RSS, and hnrss items keep their Hacker News ids (`hn_<id>`), so earlier saves and seen posts carry over.

YouTube access relies on undocumented page data and may break when YouTube changes its layout.

## Configuration

Edit `CONFIG` in `sources.js`:

| Setting | Default | Purpose |
| --- | --- | --- |
| `totalItems` | `100` | Maximum items per feed |
| `redditTimeWindow` | `"day"` | Reddit Top window when none is given (the app always asks for `day`) |
| `maxPerSubreddit` | `5` | Maximum posts selected per subreddit |
| `redditMixTopPages` | `4` | Pages of 100 posts the All feed's Reddit mix reads from Top |

The RSS feeds a new install starts with are `RSSFeed.defaults` in `Royal/RSSFeeds.swift`. The RSS tab shows the newest 100 items across all feeds.

## Tests

`sources.js` and the Royal Saved website have Node tests that mock network requests. Run with Node.js 22 or later:

```sh
node --test
```

The app's RSS parsing and sync rules have XCTest tests in `RoyalTests/`. Run them in Xcode with Product › Test, or:

```sh
xcodebuild test -project Royal.xcodeproj -scheme Royal -destination 'platform=iOS Simulator,name=iPhone 16'
```

## Project files

| Path | Purpose |
| --- | --- |
| `Royal/` | SwiftUI app sources |
| `Royal.xcodeproj` | Xcode project |
| `Info.plist`, `Royal.entitlements` | App configuration |
| `sources.js` | Reddit and YouTube fetching and normalization |
| `Royal/RSSFeeds.swift` | RSS and Atom fetching and parsing, OPML, and the feed list |
| `sources.test.mjs`, `youtube.test.mjs` | Tests for `sources.js` |
| `RoyalTests/` | XCTest tests for the app |
