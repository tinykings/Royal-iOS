# Royal CloudKit sync schema (v1)

iOS and Royal Saved sync RSS subscriptions, `RoyalSavedPost` and `RoyalSeen` through the private
CloudKit database. iOS also publishes the Home recommendation setting. The
website reads this preference but never edits it. Existing Saved-only browser
libraries replay the zone once to recover records their old cursor skipped.
For Production the record types below must be created in Development and
deployed (Production never creates them). Every client must read and write
exactly this format.

Console field types: every field is String except `isSaved` and
`schemaVersion`, which are Int(64). No indexes are required.

## Zone

Private database, custom zone **`RoyalSync`** (not the default zone), so clients
can fetch incremental changes with a sync token (`records/changes` on the web,
`CKFetchRecordZoneChangesOperation` / `CKSyncEngine` on iOS). Clients create the
zone if it's missing. If the zone disappears (the user deleted iCloud data), a
client recreates it and pushes its pending intentions again.

All string fields are UTF-8 JSON or text. Times are explicit:
`savedAt` is an ISO 8601 UTC string with milliseconds (`2026-11-10T22:04:05.123Z`);
times inside JSON are Unix epoch **milliseconds** (`refreshedAt`,
`previousRefresh`); post `created` / `publishedAt` stay Unix **seconds** as
`sources.js` produces them. Do not copy Swift `JSONEncoder`'s default `Date`
encoding into these fields.

Every record has `schemaVersion` (INT64, currently `1`). A client ignores records
with a higher version rather than misreading or overwriting them.

## Records

### `RoyalSavedPost`: one per post

| | |
|---|---|
| recordName | `saved.<postID>`, e.g. `saved.t3_abc123`, `saved.hn_42`, `saved.yt_dQw4w9WgXcQ` |
| `postID` | STRING, the `FeedPost.id` |
| `post` | STRING, JSON of the normalized post (`sources.js` / `FeedPost` keys). `source` is `reddit`, `rss` or `youtube`; `hn` (Hacker News, which RSS replaced) still appears in older saves and means `rss`. Older RSS saves may carry `summary`, the item's HTML description, which no client uses any more. Clients ignore the legacy `watchLater` field on older YouTube saves. |
| `savedAt` | STRING, ISO 8601 UTC, time of the last save **or** unsave |
| `isSaved` | INT64, `1` saved, `0` unsaved (tombstone) |
| `schemaVersion` | INT64 |

Unsaving writes `isSaved = 0`; records are never deleted, so a stale client can't
resurrect them. Saved lists show `isSaved = 1` newest `savedAt` first.

Older v1 clients validate `post` before accepting an unsave. Replace its contents
with this placeholder, using the actual post ID. The URL is never displayed.

```json
{"id":"t3_abc123","source":"rss","title":"","url":"https://royal.invalid/","commentsUrl":"","label":""}
```

Clients strip old unsaved content locally on load and replay the zone once when
migrating a library with legacy unsaves. Each sync can compact up to 25 confirmed
legacy tombstones using their server change tags and original timestamps.
Cleanup yields to local edits and newer server revisions. It never creates a
record or retries a conflict as a user unsave.

### `RoyalSeen`: single record `seen`

| | |
|---|---|
| `ids` | STRING, JSON array of post ids All has shown, oldest first, at most 3000 |
| `sources` | STRING, JSON array of sources that have had posts in All (`reddit`, `rss`, `youtube`; older clients send `hn` for `rss`) |
| `schemaVersion` | INT64 |

Both clients move IDs shown again to the newest end before trimming to 3000.
On a pull, cached IDs missing from CloudKit can fill unused space. Only posts
shown locally and still pending upload can displace IDs in a full cloud history.
Pending IDs persist locally across restarts and are replayed on conflicts.
The web refresh waits for sync to finish before calculating the divider.

iOS merges the remote set into `allFeedSeenIDs` / `allFeedSources` as it arrives,
and sends its own after each All refresh and page loaded at the end of All. The merged set only takes effect at the next All
refresh (it becomes that refresh's `previouslySeen`); the posts on screen don't move.
An iOS All refresh syncs while the feeds load and waits up to 4 s for it before
recording the refresh. Note that seen means *shown by All*, not read: a refresh on
another device that nobody looked at still makes those posts not-new on iOS's next refresh.

### RSS subscriptions

The independent `rssFeeds` record uses the existing `RoyalAllSnapshot` type,
`schemaVersion` 1 and a `snapshot` JSON string. No new CloudKit fields are needed.

```json
{"feeds":[{"url":"https://example.org/feed","title":"Example"}],"modified":1800000000.125}
```

`modified` is Unix seconds. Titles are optional. An empty array removes all
subscriptions. iOS reconciles this list with its timestamped iCloud key-value
backup, keeping the newer list. On first sync it publishes the existing list
(including unedited defaults at time zero). Until then the web sets
`additionsOnly: true` so the first phone merges those additions before writing
a complete snapshot. Web clients replay pending URL edits over any newer list
before a conditional write. An older zone cursor is replayed once per account.
Article bodies stay local. Companion matches iOS IDs using the first 12 bytes
of SHA-256 of the subscription URL, a space and the GUID or article URL,
with the same Hacker News exception.

### Home preferences

The record named `homePreferences` reuses the deployed `RoyalAllSnapshot` fields.
Its `schemaVersion` is 1 and `snapshot` contains only JSON such as
`{"includeRecommendations":true}`. It contains no feed items. iOS imports the
current toggle when no remote choice exists. Explicit edits use conditional
writes and survive conflicts. Desktop defaults to off until the first update,
then applies the setting on the next Home refresh.

### Legacy `RoyalAllSnapshot` record `all`

| | |
|---|---|
| `snapshot` | STRING, JSON object below |
| `schemaVersion` | INT64 |

```json
{
  "lists": { "reddit": [FeedPost], "hn": [FeedPost], "youtube": [FeedPost] },
  "refreshedAt": 1762812245123,
  "previousRefresh": 1762790000000,
  "previouslySeen": ["t3_…", "hn_…"],
  "previousSources": ["reddit", "hn"],
  "hasMarkedRead": true
}
```

Only the retired desktop extension wrote this record, from before RSS replaced
Hacker News, so its keys still say `hn`. `lists` are the per-source lists of the
last explicit All refresh (Reddit Top today, HN Top, YouTube Subscriptions), before interleaving; each client
interleaves them (iOS `FeedStore.posts(_:)`) and splits new from earlier
(`splitByRefresh`) itself. Per-device fetch errors are not synced. Only an
explicit All refresh or Mark all read changes this record; single-source tabs never do.

## Writing and conflicts

- Writes are conditional: `update` with the last known `recordChangeTag`, or
  `create` when none is known (fails with `EXISTS` if another client created it).
  Never `forceUpdate` / `.allKeys` overwrite.
- Pending local intentions are durable and coalesced per record. On `CONFLICT` /
  `EXISTS`, fetch changes, then reapply:
  - Saved post: the pending save/unsave is written again over the newer revision
    (the last accepted intention wins; offline edits can win when they reconnect).
  - Seen: union, then write.
  - All: a pending refresh replaces the remote snapshot; a pending Mark all read
    is reapplied on top of the newest remote snapshot instead.
- Turning sync on with existing local data is an **import**: it creates records
  only where none exist and never overwrites a remote record or tombstone. (On
  iOS this covers saves made before sync turned on for an account, including the
  one-time read of the old `NSUbiquitousKeyValueStore` saved list, which iOS no
  longer writes.)
- Order competing devices by accepted writes, not by their clocks.

## Accounts

Data is per Apple Account (`userRecordName`) and per container/environment.
Changing account must hide the previous account's data and keep its pending
intentions apart, never pushing them to the new account.

## Not decided yet

- Retention and deletion of saved snapshots for content removed upstream (Reddit's
  API terms require removing deleted content).
- Whether iOS's YouTube "videos above the newest seen" rule stays per device.
