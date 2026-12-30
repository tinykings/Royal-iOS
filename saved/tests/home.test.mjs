import test from "node:test";
import assert from "node:assert/strict";
import { splitHome, homePosts, loadHomeSources, collectRSS } from "../shared/home.mjs";
import { mergeSeen } from "../shared/sync.mjs";

const post = id => ({ id, url: "https://example.com/" + id, source: id.startsWith("y") ? "youtube" : "reddit" });
const ids = rows => rows.map(p => p.id);
const seen = { ids: ["a", "b", "y1", "y2"], sources: ["reddit", "youtube"] };
const previous = { order: seen.ids, time: 10000, videos: ["y1", "y2"] };

test("Home mixes recommendations only when enabled, regular posts win duplicate URLs and IDs", () => {
  const lists = { reddit: [post("a"), post("b")], youtube: [post("y1")],
    redditHome: [post("b"), post("c")], youtubeHome: [{ ...post("y3"), url: post("b").url }, post("y4")] };
  assert.deepEqual(ids(homePosts(lists, false)), ["a", "y1", "b"]);
  const mixed = homePosts(lists, true);
  assert.deepEqual(ids(mixed), ["a", "y1", "c", "y4", "b"]);
  assert.deepEqual(ids(mixed.filter(p => p.recommended)), ["c", "y4"]);
});

test("refresh inserts new posts above the old order and doesn't call deeper videos new", () => {
  const videos = ["y0", "y1", "yNew", "y2", "yOlder"].map(post);
  const posts = [post("b"), ...videos, post("a"), post("c"), { ...post("yR"), recommended: true }];
  const result = splitHome(posts, videos, seen, previous, 20000);
  assert.equal(result.newCount, 4);
  assert.equal(result.divider, 10000);
  assert.deepEqual(ids(result.rows), ["y0", "yNew", "c", "yR", "a", "b", "y1", "y2", "yOlder"]);
  const again = splitHome(posts, videos, { ...seen, ids: ids(result.rows) }, result.history);
  assert.equal(again.newCount, 0);
  assert.equal(again.divider, null);
  assert.deepEqual(ids(again.rows), ids(result.rows));
});

test("first load caps new items per source and honors iPhone history without a divider", () => {
  const posts = Array.from({ length: 30 }, (_, i) => post("r" + i));
  const result = splitHome([...posts, post("y1"), post("y3")], [], seen);
  assert.equal(result.newCount, 21);
  assert.equal(result.divider, undefined);
  assert.equal(result.rows[20].id, "y3");
});

test("seen merges are bounded and retain legacy RSS history", () => {
  const ids = Array.from({ length: 3000 }, (_, i) => String(i));
  const merged = mergeSeen({ ids, sources: ["hn"] }, { ids: ["1", "x"], sources: ["reddit"] }, ["x"]);
  assert.deepEqual(merged.ids, [...ids.slice(1), "x"]);
  assert.deepEqual(merged.sources, ["rss", "reddit"]);
});

test("a stale desktop cannot evict posts just shown on the phone when both histories are full", () => {
  const ids = Array.from({ length: 3000 }, (_, i) => "r" + i);
  const desktop = { ids, sources: ["reddit"] };
  const repeated = ids.slice(43, 86);
  const shown = [...repeated, ...repeated.map(id => id + "_new")];
  const phone = mergeSeen(desktop, { ids: shown, sources: ["reddit"] }, shown);
  const pulled = mergeSeen(phone, desktop);
  assert.deepEqual(pulled.ids, phone.ids);
  assert.equal(splitHome(shown.map(post), [], pulled, previous, previous.time + 3600000).newCount, 0);
});

test("fast providers wait for a slow phone history pull before Home counts new posts", async t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  let history = seen;
  const requested = [];
  const request = async key => {
    requested.push(key);
    return { posts: key === "reddit" ? [post("phone"), post("fresh")] : [] };
  };
  const loading = loadHomeSources(request, async () => {
    await new Promise(resolve => setTimeout(resolve, 6000));
    history = { ...seen, ids: [...seen.ids, "phone"] };
    return { recommendations: true, urls: [] };
  });
  assert.deepEqual(requested, ["reddit", "youtube"]);
  t.mock.timers.tick(5000);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(requested.length, 2);
  t.mock.timers.tick(1000);
  const { updates, recommendations } = await loading;
  const lists = Object.fromEntries(updates.map(([key, result]) => [key, result.posts]));
  const result = splitHome(homePosts(lists, recommendations), [], history, previous);
  assert.equal(result.newCount, 1);
  assert.equal(result.rows[0].id, "fresh");
});

test("each new RSS feed contributes up to five new posts, even after an empty first read", () => {
  const feed = name => Array.from({ length: 8 }, (_, created) =>
    ({ ...post(name + created), source: "rss", created }));
  const first = collectRSS([["a", feed("a")], ["b", []]]);
  assert.deepEqual(first.loaded, ["a"]);
  assert.deepEqual(first.older, ["a2", "a1", "a0"]);
  const next = collectRSS([["a", feed("a")], ["b", feed("b")]], first.loaded);
  assert.deepEqual(next.older, ["b2", "b1", "b0"]);
  const result = splitHome(next.posts, [], { ids: [...ids(first.posts), ...next.older], sources: ["rss"] }, previous);
  assert.equal(result.newCount, 5);
  assert.deepEqual(ids(result.rows.slice(0, 5)), ["b7", "b6", "b5", "b4", "b3"]);
  assert.equal(result.rows.length, 16);
});

test("Home prioritizes newly returned YouTube recommendations and excludes NSFW posts", () => {
  const lists = { reddit: [{ ...post("a"), nsfw: true }], youtubeHome: ["y1", "y2", "y3", "y4"].map(post) };
  assert.deepEqual(ids(homePosts(lists, true, [post("y3"), post("y1")])), ["y2", "y4", "y1", "y3"]);
  assert.deepEqual(homePosts(lists, false), []);
});
