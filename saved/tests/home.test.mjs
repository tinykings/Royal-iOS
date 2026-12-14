import test from "node:test";
import assert from "node:assert/strict";
import { splitHome, homePosts } from "../shared/home.mjs";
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
  const merged = mergeSeen({ ids, sources: ["hn"] }, { ids: ["1", "x"], sources: ["reddit"] });
  assert.deepEqual(merged.ids, [...ids.slice(1), "x"]);
  assert.deepEqual(merged.sources, ["rss", "reddit"]);
});
