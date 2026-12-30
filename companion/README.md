# Royal Companion for desktop Chrome

This unpacked Manifest V3 extension adds RSS, Reddit Mix and YouTube Subscriptions to
[Royal Saved](https://royal.tinyk.ing/saved/). It uses the current Chrome profile.
The Apple Account for saves and the provider accounts used for feeds are separate.
Check which accounts are active before saving, especially on a shared computer.

## Download from GitHub

Open [Releases](https://github.com/tinykings/Royal-iOS/releases) on the computer
running Chrome. Find the newest **Royal Companion** prerelease and download
**royal-companion.zip** under Assets. Extract it to a permanent folder. In
`chrome://extensions`, turn on Developer mode, choose **Load unpacked** and
select the extracted folder containing `manifest.json`. Continue with step 3 below.
Keep the folder in place while Chrome uses it.

The Royal Companion workflow tests and packages changes to the extension and
its bundled dependencies on main. Each build has a tag based on the commit,
so builds with the same manifest version remain distinct. It can also be run
manually from Actions on main. Companion prereleases leave the latest stable
release unchanged.

## Build locally and try the provider connection

1. From the repository root run `node companion/build.mjs` with Node 22 or later.
2. In Chrome open `chrome://extensions`, turn on Developer mode, choose **Load
   unpacked** and select **build/royal-companion**. After code changes, rebuild
   and use Chrome's Reload button on the extension.
3. Sign in to Reddit or YouTube in a normal tab and finish any consent prompts.
4. Refresh Home in Royal Saved to include your RSS sites. Open Royal Companion
   from Chrome’s Extensions menu, choose **Approve** and accept Chrome’s prompt
   for YouTube, Reddit and the current RSS sites. Refresh Home again.
5. To revoke access, use Chrome’s extension settings. Sign out of Royal Saved
   to clear the cached Home feed. Revoking access leaves your provider
   accounts signed in and keeps posts you saved to iCloud.

## Try the website after deployment

Reload Royal Saved and sign in with the same Apple Account used by the production
iOS app. Home loads the enabled providers together. Click **Refresh** at the top and
scroll up from the previous refresh divider for new items. Royal Saved restores the last
Home feed and divider from browser storage when you reopen it. Use the heart to save
a post, check it on iPhone, then unsave on iPhone and bring the website back to
the foreground. Also check that disabling the extension and reloading leaves Saved
usable. The existing Pages workflow includes the new module under saved/shared/.
Localhost is intentionally outside the extension's allowlist and Apple callback.

Version 0.2.1 supports the **Include recommendations** setting from iPhone.
Open an updated production iOS build once to publish the setting. Until then
recommendations default to off. The website reads it on sync and applies it on
refresh. The extension parses Reddit's server-rendered Home cards in an offscreen
document and filters followed communities. If that read fails or returns no cards,
Companion opens Reddit Home in a temporary background tab and uses Chrome’s
scripting permission to read the rendered cards. Leave the tab in the background
so Companion can close it. Switching to it interrupts the read. Like opening
Reddit normally, this can add entries to browser history. Home history syncs across devices.
If a later YouTube page fails, Companion tries scrolling Subscriptions in
a temporary background tab. This may add a history entry. Leave it in the
background so Companion can close it. If recovery fails, Home keeps the
videos it loaded and reports the partial result. Provider data formats can change.

## RSS feeds

Open the updated iOS app once to publish its subscription list. In Royal Saved
open **Settings** to add direct RSS or Atom feed URLs or remove feeds. Refresh
Home, reopen Royal Companion and choose **Approve** if you added new sites.
Refresh Home again to load the feeds.
Only individual HTTPS hosts are requested. Feed requests omit credentials and
skip responses redirected to another origin. Use the final feed URL for those.
The popup keeps hostnames in Chrome session storage. Chrome retains granted
permissions until revoked in Chrome’s extension settings.

## Boundaries

The extension bundles the repository's sources.js and post validator. Its worker
accepts status, fixed provider reads and HTTPS feed lists from the top-level Royal Saved page.
Only Reddit and YouTube account reads use browser credentials. Companion has no cookies API, persistent content scripts, Apple token or persistent feed storage. The manifest's
public key gives unpacked builds a stable ID. Recheck the ID before distributing
a store build. Run `node --test` at the repository root for mocked checks.
