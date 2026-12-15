import { test } from "node:test";
import assert from "node:assert/strict";
import { CloudKitClient } from "../shared/cloudkit.mjs";
import { splitHome } from "../shared/home.mjs";
import { fakeCloudKit } from "./fake-cloudkit.mjs";
import { SIGN_IN_STARTED_KEY, TOKEN_KEY, createSite, syncMessage, takeCallback } from "../site.mjs";

const CONFIG = { container: "iCloud.com.tinykings.Royal", environment: "production", apiToken: "site-token" };
const SITE = "https://royal.tinyk.ing/saved/";
const post = (source, id) => ({ source, id, title: `Title ${id}`, url: `https://example.com/${id}`, commentsUrl: `https://example.com/${id}#c`, label: source });
const str = value => ({ value, type: "STRING" });
const int = value => ({ value, type: "INT64" });

function webStorage() {
  const values = new Map();
  return {
    values,
    getItem: key => (values.has(key) ? values.get(key) : null),
    setItem: (key, value) => { values.set(key, String(value)); },
    removeItem: key => { values.delete(key); },
  };
}

function browser(server, clock = { now: 1_800_000_000_000 }) {
  const storage = webStorage(), pending = webStorage();
  const site = createSite({ storage, pending, fetcher: server.fetch, config: CONFIG, now: () => (clock.now += 1000) });
  return { storage, pending, site, clock };
}

// Another client (iOS) writing records straight to CloudKit.
async function phone(server, token, operations) {
  const api = new CloudKitClient(CONFIG, { fetcher: server.fetch, getToken: async () => token, setToken: async () => {} });
  await api.ensureSyncZone();
  return api.modifySyncRecords(operations.map(record => ({ operationType: "create", record })));
}
const savedRecord = (p, savedAt, isSaved = 1) => ({
  recordName: `saved.${p.id}`, recordType: "RoyalSavedPost",
  fields: { postID: str(p.id), post: str(JSON.stringify(p)), savedAt: str(savedAt), isSaved: int(isSaved), schemaVersion: int(1) },
});

async function signIn(b, server, token, user) {
  const url = await b.site.beginSignIn();
  assert.equal(url, "https://idmsa.apple.com/login");
  server.signIn(token, user);
  const callback = takeCallback(`${SITE}?ckWebAuthToken=${token}&ckSession=x`, { pending: b.pending, now: b.clock.now });
  assert.equal(callback.cleanURL, SITE);
  return b.site.finishSignIn(callback.token);
}

test("signing in shows the phone's saved posts, newest first, with separate Home history", async () => {
  const server = fakeCloudKit();
  server.signIn("ios", "_u");
  await phone(server, "ios", [
    savedRecord(post("reddit", "t3_old"), "2026-11-01T10:00:00.000Z"),
    savedRecord(post("youtube", "yt_new"), "2026-11-02T10:00:00.000Z"),
    savedRecord(post("hn", "hn_gone"), "2026-11-03T10:00:00.000Z", 0),
    { recordName: "seen", recordType: "RoyalSeen", fields: { ids: str('["a"]'), sources: str('["hn"]'), schemaVersion: int(1) } },
  ]);
  const b = browser(server);
  const result = await signIn(b, server, "web", "_u");
  assert.equal(result.ok, true);
  assert.equal(result.signedIn, true);
  assert.deepEqual(result.saved.map(p => p.id), ["yt_new", "t3_old"]);
  const stored = [...b.storage.values.entries()].find(([key]) => key.startsWith("royalLibrary:"));
  assert.deepEqual(JSON.parse(stored[1]).seen, { ids: ["a"], sources: ["rss"] });
  assert.equal(b.storage.values.get(TOKEN_KEY), '"web"');
});

test("unsaving syncs a tombstone and never writes seen or All", async () => {
  const server = fakeCloudKit();
  server.signIn("ios", "_u");
  await phone(server, "ios", [savedRecord(post("hn", "hn_1"), "2026-11-01T10:00:00.000Z")]);
  const b = browser(server);
  await signIn(b, server, "web", "_u");
  let changed = 0;
  b.site.onLocalChange = () => { changed++; };
  const view = await b.site.setSaved(post("hn", "hn_1"), false);
  assert.deepEqual(view.saved, []);
  assert.equal(view.sync.pending, 1);
  assert.equal(changed, 1);
  const synced = await b.site.sync();
  assert.equal(synced.sync.pending, 0);
  const records = server.records("_u");
  assert.deepEqual(records.map(r => r.recordName), ["saved.hn_1"]);
  assert.equal(records[0].fields.isSaved.value, 0);
  const writes = server.requests.filter(r => r.operation === "records/modify").flatMap(r => r.body.operations.map(op => op.record.recordName));
  assert.ok(writes.every(name => name.startsWith("saved.")));
});

test("a token in the address is refused unless this tab started the sign-in recently", () => {
  const pending = webStorage();
  const forged = takeCallback(`${SITE}?ckWebAuthToken=someone-else`, { pending, now: 1000 });
  assert.deepEqual(forged, { cleanURL: SITE, token: null, refused: true });

  pending.setItem(SIGN_IN_STARTED_KEY, "1000");
  const late = takeCallback(`${SITE}?ckWebAuthToken=t`, { pending, now: 1000 + 16 * 60 * 1000 });
  assert.equal(late.refused, true);

  pending.setItem(SIGN_IN_STARTED_KEY, "1000");
  assert.deepEqual(takeCallback(`${SITE}?ckWebAuthToken=t`, { pending, now: 2000 }), { cleanURL: SITE, token: "t", refused: false });
  // The marker is used once.
  assert.equal(takeCallback(`${SITE}?ckWebAuthToken=t`, { pending, now: 3000 }).refused, true);
  assert.equal(takeCallback(`${SITE}?other=1`, { pending, now: 3000 }), null);
});

test("an expired sign-in keeps changes pending until signing in again", async () => {
  const server = fakeCloudKit();
  server.signIn("ios", "_u");
  await phone(server, "ios", [savedRecord(post("hn", "hn_1"), "2026-11-01T10:00:00.000Z")]);
  const b = browser(server);
  await signIn(b, server, "web", "_u");
  await b.site.setSaved(post("hn", "hn_1"), false);
  server.signIn("web", undefined); // Apple expires the token.
  const paused = await b.site.sync();
  assert.equal(paused.signInNeeded, true);
  assert.equal(paused.signedIn, false);
  assert.equal(paused.sync.pending, 1);
  const again = await signIn(b, server, "web2", "_u");
  assert.equal(again.sync.pending, 0);
  assert.equal(server.records("_u")[0].fields.isSaved.value, 0);
});

test("signing out forgets the token and this browser's copy", async () => {
  const server = fakeCloudKit();
  server.signIn("ios", "_u");
  await phone(server, "ios", [savedRecord(post("hn", "hn_1"), "2026-11-01T10:00:00.000Z")]);
  const b = browser(server);
  await signIn(b, server, "web", "_u");
  const view = await b.site.signOut();
  assert.equal(view.signedIn, false);
  assert.deepEqual(view.saved, []);
  assert.deepEqual([...b.storage.values.keys()].filter(key => key !== "royalLibrary"), []);
  assert.equal(server.records("_u").length, 1);
});

test("a different Apple Account than the one syncing pauses sync", async () => {
  const server = fakeCloudKit();
  const b = browser(server);
  await signIn(b, server, "a", "_a");
  server.signIn("a", "_b");
  const result = await b.site.sync();
  assert.match(result.message, /different Apple Account/);
});

test("a desktop feed save reaches another client and stale hearts cannot save to a different account", async () => {
  const server = fakeCloudKit();
  const desktop = browser(server), other = browser(server);
  const view = await signIn(desktop, server, "desktop", "_a");
  const video = { ...post("youtube", "yt_123"), channelId: "channel" };
  await desktop.site.setSaved(video, true, view.sync.account);
  assert.equal((await desktop.site.sync()).sync.pending, 0);
  const synced = await signIn(other, server, "other", "_a");
  assert.equal(synced.saved[0].channelId, "channel");
  await desktop.site.signOut();
  await signIn(desktop, server, "new", "_b");
  const current = await desktop.site.setSaved(video, true, view.sync.account);
  assert.deepEqual(current.saved, []);
  assert.equal(current.sync.pending, 0);
});

test("saved-only upgrades replay Home preferences and history, preserving pending saves", async () => {
  const server = fakeCloudKit();
  server.signIn("ios", "_u");
  await phone(server, "ios", [
    { recordName: "homePreferences", recordType: "RoyalAllSnapshot", fields: {
      snapshot: str('{"includeRecommendations":true}'), schemaVersion: int(1) } },
    { recordName: "seen", recordType: "RoyalSeen", fields: {
      ids: str('["t3_ios"]'), sources: str('["reddit"]'), schemaVersion: int(1) } },
  ]);
  const b = browser(server);
  await signIn(b, server, "web", "_u");
  await b.site.setSaved(post("reddit", "t3_saved"), true);
  const key = [...b.storage.values.keys()].find(key => key.startsWith("royalLibrary:"));
  const legacy = JSON.parse(b.storage.getItem(key));
  delete legacy.seen;
  delete legacy.recommendations;
  delete legacy.sync.homeEnabled;
  delete legacy.sync.tags.seen;
  b.storage.setItem(key, JSON.stringify(legacy));
  const state = await b.site.sync();
  assert.equal(state.recommendations, true);
  assert.deepEqual(state.seen.ids, ["t3_ios"]);
  assert.equal(state.saved[0].id, "t3_saved");
  await b.site.noteHome(splitHome([post("youtube", "yt_web")], [], { ids: [], sources: [] }), "_u");
  assert.equal((await b.site.sync()).sync.pending, 0);
  const records = server.records("_u");
  const fields = records.find(r => r.recordName === "seen").fields;
  assert.deepEqual(JSON.parse(fields.ids.value), ["t3_ios", "yt_web"]);
  assert.deepEqual(JSON.parse(fields.sources.value), ["reddit", "youtube"]);
  const preferences = records.find(r => r.recordName === "homePreferences");
  const api = new CloudKitClient(CONFIG, { fetcher: server.fetch, getToken: async () => "ios", setToken: async () => {} });
  await api.modifySyncRecords([{ operationType: "update", record: { ...preferences, fields: {
    snapshot: str('{"includeRecommendations":false}'), schemaVersion: int(1) } } }]);
  assert.equal((await b.site.sync()).recommendations, false);
  assert.equal((await b.site.noteHome(splitHome([post("reddit", "wrong")], [], { ids: [], sources: [] }), "_other")).sync.pending, 0);
});

test("older Royal Saved libraries with separate seen and sources arrays recover after a failed Home upgrade", async () => {
  const server = fakeCloudKit();
  const b = browser(server);
  await signIn(b, server, "web", "_u");
  await b.site.setSaved(post("reddit", "t3_pending"), true);
  const key = [...b.storage.values.keys()].find(key => key.startsWith("royalLibrary:"));
  const legacy = JSON.parse(b.storage.getItem(key));
  // The failed upgrade already persisted homeEnabled and reset the cursor.
  legacy.seen = [];
  legacy.sources = [];
  legacy.sync.syncToken = null;
  b.storage.setItem(key, JSON.stringify(legacy));
  server.signIn("phone", "_u");
  await phone(server, "phone", [
    { recordName: "seen", recordType: "RoyalSeen", fields: {
      ids: str('["t3_phone"]'), sources: str('["reddit"]'), schemaVersion: int(1) } },
    { recordName: "homePreferences", recordType: "RoyalAllSnapshot", fields: {
      snapshot: str('{"includeRecommendations":true}'), schemaVersion: int(1) } },
  ]);
  const synced = await b.site.sync();
  assert.equal(synced.message, null);
  assert.deepEqual(synced.seen, { ids: ["t3_phone"], sources: ["reddit"] });
  assert.equal(synced.recommendations, true);
  assert.equal(synced.sync.pending, 0);
  assert.ok(server.records("_u").some(record => record.recordName === "saved.t3_pending"));
  assert.deepEqual(JSON.parse(b.storage.getItem(key)).seen, synced.seen);
});

test("legacy history survives Home refresh before sync and a missing iPhone setting differs from off", async () => {
  const server = fakeCloudKit();
  const b = browser(server);
  await signIn(b, server, "web", "_u");
  const key = [...b.storage.values.keys()].find(key => key.startsWith("royalLibrary:"));
  const legacy = JSON.parse(b.storage.getItem(key));
  legacy.seen = ["hn_1", "t3_old"];
  legacy.sources = ["hn", "reddit"];
  delete legacy.sync.homeEnabled;
  b.storage.setItem(key, JSON.stringify(legacy));
  const view = await b.site.view();
  assert.equal(view.recommendations, null);
  assert.deepEqual(view.seen, { ids: legacy.seen, sources: ["rss", "reddit"] });
  await b.site.noteHome(splitHome([post("youtube", "yt_new")], [], { ids: [], sources: [] }), "_u");
  assert.equal((await b.site.sync()).sync.pending, 0);
  const history = server.records("_u").find(record => record.recordName === "seen");
  assert.deepEqual(JSON.parse(history.fields.ids.value), ["hn_1", "t3_old", "yt_new"]);
  assert.deepEqual(JSON.parse(history.fields.sources.value), ["rss", "reddit", "youtube"]);
});

test("local sync errors identify the failure without disclosing exception details", () => {
  assert.match(syncMessage({ name: "QuotaExceededError" }), /storage is full/);
  assert.match(syncMessage(new TypeError("private data")), /TypeError/);
  assert.doesNotMatch(syncMessage(new TypeError("private data")), /private data/);
  assert.doesNotMatch(syncMessage({ name: "private data" }), /private data/);
});

test("RSS sync imports iOS titles, rebases URL edits and lets the last feed be removed", async () => {
  const server = fakeCloudKit();
  const a = browser(server), b = browser(server);
  const feed = { url: "https://example.com/feed", title: "Phone feed" };
  server.signIn("ios", "_u");
  await phone(server, "ios", [{ recordName: "rssFeeds", recordType: "RoyalAllSnapshot",
    fields: { snapshot: str(JSON.stringify({ feeds: [feed], modified: 123 })), schemaVersion: int(1) } }]);
  assert.deepEqual((await signIn(a, server, "a", "_u")).rss.feeds, [feed]);
  await signIn(b, server, "b", "_u");
  assert.equal((await a.site.editFeed(feed.url, true, "_someoneElse")).sync.pending, 0);
  await a.site.editFeed(feed.url, true, "_u");
  await b.site.editFeed("feed://other.example.org/rss", false, "_u");
  await b.site.sync();
  const merged = await a.site.sync();
  assert.deepEqual(merged.rss.feeds, [{ url: "https://other.example.org/rss" }]);
  assert.ok(merged.rss.modified > 123);
  assert.equal(merged.sync.pending, 0);
  assert.deepEqual((await b.site.sync()).rss, merged.rss);
  await b.site.editFeed(merged.rss.feeds[0].url, true, "_u");
  await b.site.sync();
  assert.deepEqual((await a.site.sync()).rss.feeds, []);
  assert.equal((await a.site.signOut()).rss, null);
});

test("web-first subscriptions stay additive until iPhone publishes its list", async () => {
  const server = fakeCloudKit(), b = browser(server);
  await signIn(b, server, "b", "_u");
  await b.site.editFeed("example.org/rss", false, "_u");
  await b.site.editFeed("http://example.org/rss", false, "_u");
  await assert.rejects(b.site.editFeed("file:///etc/test", false, "_u"));
  await b.site.sync();
  const snapshot = JSON.parse(server.records("_u")[0].fields.snapshot.value);
  assert.equal(snapshot.additionsOnly, true);
  assert.deepEqual(snapshot.feeds, [{ url: "https://example.org/rss" }]);
});

test("reopening Home preserves the divider and the next refresh counts unseen posts past position 20", async () => {
  const server = fakeCloudKit();
  const b = browser(server);
  await signIn(b, server, "web", "_u");
  const posts = Array.from({ length: 100 }, (_, i) => post("reddit", "r" + i));
  const video = post("youtube", "yt_old");
  const original = splitHome([...posts.filter((_, i) => i % 3), video], [video],
    { ids: ["r1", "yt_old"], sources: ["reddit", "youtube"] },
    { time: 1000, order: ["yt_old", "r1"], videos: ["yt_prior"] }, 2000);
  await b.site.noteHome(original, "_u");
  await b.site.sync();

  const reopened = createSite({ storage: b.storage, pending: b.pending, fetcher: server.fetch, config: CONFIG });
  const state = await reopened.sync();
  const cached = await reopened.cachedHome("_u");
  assert.equal(cached.divider, 1000);
  assert.equal(cached.newCount, 65);
  assert.deepEqual(cached.history, original.history);
  assert.deepEqual(cached.rows.map(p => p.id), original.history.order);
  assert.deepEqual(cached.history.videos, ["yt_prior", "yt_old"]);
  assert.equal(splitHome(posts, [], state.seen).newCount, 7);
  const next = splitHome(posts, [], state.seen, cached.history, 3000);
  assert.equal(next.newCount, 34);
  assert.equal(next.divider, 2000);
  assert.deepEqual(server.records("_u").map(record => record.recordName), ["seen"]);
  await reopened.noteHome(next, "_u");
  assert.equal((await reopened.cachedHome("_u")).newCount, 34);
  await reopened.noteHome(null, "_u");
  assert.equal(await reopened.cachedHome("_u"), null);
});

test("Home is private to the signed-in account and cleared on sign-out", async () => {
  const server = fakeCloudKit();
  const b = browser(server);
  const view = await signIn(b, server, "web", "_u");
  const home = splitHome([post("reddit", "t3_a")], [], view.seen);
  await b.site.noteHome(home, "_u");
  assert.equal(await b.site.cachedHome("_other"), null);
  await b.site.noteHome(null, "_other");
  assert.ok(await b.site.cachedHome("_u"));
  await b.site.signOut();
  await signIn(b, server, "again", "_u");
  assert.equal(await b.site.cachedHome("_u"), null);
});

test("invalid or oversized Home caches leave seen history usable", async () => {
  const server = fakeCloudKit();
  const b = browser(server);
  const view = await signIn(b, server, "web", "_u");
  const home = splitHome([post("reddit", "t3_a")], [], view.seen);
  await b.site.noteHome(home, "_u");
  const snapshot = JSON.parse(b.storage.getItem("royalHome"));
  snapshot.rows[0].url = "javascript:alert(1)";
  b.storage.setItem("royalHome", JSON.stringify(snapshot));
  assert.equal(await b.site.cachedHome("_u"), null);
  const write = b.storage.setItem;
  b.storage.setItem = (key, value) => {
    if (key === "royalHome") throw new DOMException("Full", "QuotaExceededError");
    write(key, value);
  };
  const next = splitHome([post("reddit", "t3_b")], [], view.seen, home.history);
  const after = await b.site.noteHome(next, "_u");
  assert.deepEqual(after.seen.ids, ["t3_a", "t3_b"]);
  assert.equal(b.storage.getItem("royalHome"), null);
});
