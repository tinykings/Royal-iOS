# App Review notes for Royal 1.0

Paste the block below into App Store Connect > App Review Information > Notes
(limit 4,000 characters). Fill in the [brackets] first. Put the Reddit demo login
in the "Sign-in required" username/password fields as well.

---

SCREEN RECORDING
[Link to recording, e.g. an unlisted video or iCloud link — or "attached below"]
Recorded on [iPhone model], iOS [version], starting from launch.

1. PURPOSE AND AUDIENCE
Royal is an independent reader unaffiliated with Reddit or YouTube. The newspaper, conversation bubbles and film icons identify articles, discussions and videos. Royal combines Reddit, RSS and YouTube subscriptions in one feed. Users can also include Reddit and YouTube recommendations in Home, save posts to their private iCloud database and play videos in the app.

2. HOW TO USE / DEMO ACCOUNTS
- RSS works with no login: tap RSS Feeds in Settings to add, remove, import or export feeds. RSS posts appear in Home.
- Reddit: Settings > Reddit Login. Log in on Reddit's own login page with:
  Username: [demo username]
  Password: [demo password]
  (Use username/password. "Continue with Google" is blocked by Google inside embedded web views.) This account follows several subreddits, so Reddit posts appear in Home.
- YouTube: Settings > YouTube Login. Log in on Google's own sign-in page with:
  Email: [demo Google account]
  Password: [demo password]
  [If Google asks for verification, use: ... / contact: phone or email]
  This account subscribes to several channels, so videos appear in Home.
- Swipe left or long-press to save. Open Saved at the top of the app. Pull down in Home to refresh and see each source’s progress.

ACCOUNTS: Royal has no accounts or backend. Sign in through Reddit and Google webpages. Open the service’s login row in Settings while signed in, then tap Log Out to clear its session. Account creation and deletion are handled by each service.

USER-GENERATED CONTENT: Royal displays third-party posts. Users can report or block content on the original sites. Royal excludes posts marked NSFW.

3. EXTERNAL SERVICES
- Reddit (reddit.com): followed subreddits, Home recommendations and Show Fewer feedback using the user's own login.
- RSS feeds the user adds, fetched from each feed's own site with no cookies (by default hnrss.org, krebsonsecurity.com, pitchfork.com and theverge.com).
- YouTube / Google: sign-in, subscriptions, recommendations, subscribe/unsubscribe and Not Interested. Videos use YouTube’s embedded player with a mobile watch page fallback.
- Apple CloudKit syncs saved posts and seen IDs in the user’s private database. Royal Saved (royal.tinyk.ing/saved) uses Apple sign-in to access saved posts. iCloud key-value storage backs up RSS feed lists.
ADVERTISING: Royal has no advertising SDK and sells no ad placements. YouTube may show ads during in-app playback. Third-party sites opened in Royal may also display ads.

4. REGIONAL DIFFERENCES
The interface is English only. Availability depends on each service and region. Google may show a consent prompt.

5. REGULATED INDUSTRY / THIRD-PARTY MATERIAL
Royal links to original posts and uses the user’s signed-in sessions for Reddit and YouTube. It does not re-host videos.

Privacy policy: https://tinykings.github.io/Royal-iOS/#privacy
Source code: https://github.com/tinykings/Royal-iOS
