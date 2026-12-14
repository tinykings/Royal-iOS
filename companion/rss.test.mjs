import test from "node:test";
import assert from "node:assert/strict";
import { loadRSS } from "./rss.mjs";
import { itemID } from "./rss-parser.mjs";
import { parseOffscreen } from "./offscreen.mjs";
import { homePosts, splitHome } from "../saved/shared/home.mjs";

const feed = "https://example.com/feed";
test("article IDs agree with iOS and participate in Home history", async () => {
  const id = await itemID(feed, "abc", "https://example.com/a");
  assert.equal(id, "rss_a38b34a0a4c6de02abe65739");
  assert.equal(await itemID(feed, null, feed, "https://news.ycombinator.com/item?id=42"), "hn_42");
  const rss = [{ source: "rss", id, url: feed }];
  const posts = homePosts({ rss, redditHome: [{ url: feed, id: "dup" }] }, true);
  assert.deepEqual(posts, rss);
  assert.equal(splitHome(posts, [], { ids: [id], sources: ["rss"] }).newCount, 0);
});

test("RSS uses granted origins only, omits cookies and isolates failed feeds", async t => {
  const hosts = [];
  globalThis.chrome = { storage: { session: { set: async data => hosts.push(...data.rssHosts) } } };
  t.after(() => { delete globalThis.chrome; });
  const calls = [];
  const access = { contains: async ({ origins }) => origins[0] === "https://example.com/*" };
  t.mock.method(globalThis, "fetch", async (url, options) => {
    calls.push(url);
    assert.equal(options.credentials, "omit");
    const response = new Response("<rss/>", { status: url.endsWith("bad") ? 500 : 200 });
    Object.defineProperty(response, "url", { value: url });
    return response;
  });
  const parse = async ({ xml }) => ({ title: xml, posts: [{ source: "rss", id: "abc", title: "ok", url: feed, secret: true }] });
  for (const url of ["file:///secret", "http://example.com", "https://*.example.com/rss", "https://user:key@example.com"]) {
    assert.equal((await loadRSS([url], access, parse)).error, "failed");
  }
  const { results } = await loadRSS([feed, "https://denied.org/?token=secret", feed + "/bad"], access, parse);
  assert.deepEqual(hosts, ["example.com", "denied.org"]);
  assert.deepEqual(calls, [feed, feed + "/bad"]);
  assert.equal(results[0].title, "<rss/>");
  assert.equal(results[0].posts[0].secret, undefined);
  assert.equal(results[1].error, "permission");
  assert.equal(results[2].error, "failed");
});

test("RSS and Reddit can share the parser without closing it mid-refresh", async t => {
  let opened = 0, closed = 0;
  globalThis.chrome = {
    runtime: { getContexts: async () => [], sendMessage: async msg => msg.target },
    offscreen: { createDocument: async () => { opened++; }, closeDocument: async () => { closed++; } },
  };
  t.after(() => { delete globalThis.chrome; });
  const targets = ["rss-parser", "reddit-parser", "rss-parser"];
  assert.deepEqual(await Promise.all(targets.map(target => parseOffscreen({ target }))), targets);
  assert.equal(opened, 1);
  assert.equal(closed, 1);
});
