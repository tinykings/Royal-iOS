import test from "node:test";
import assert from "node:assert/strict";
import { companionYouTube } from "./youtube.mjs";

function setup(t, result) {
  const tab = { id: 18, active: false, url: "https://www.youtube.com/feed/subscriptions" };
  const calls = [];
  const items = [
    { videoRenderer: { videoId: "video000001", title: { simpleText: "Latest" } } },
    { continuationItemRenderer: { continuationEndpoint: { continuationCommand: { token: "next" } } } },
  ];
  t.mock.method(globalThis, "fetch", async (url, init) => {
    if (init.method === "POST") {
      calls.push(init.headers);
      return Response.json({ responseContext: { mainAppWebResponseContext: { loggedOut: true } } });
    }
    return new Response("var ytInitialData = " + JSON.stringify({ contents: { items } }));
  });
  t.mock.method(globalThis, "setTimeout", callback => queueMicrotask(callback));
  t.after(() => { delete globalThis.chrome; });
  globalThis.chrome = {
    tabs: {
      async create(options) { calls.push(options); return tab; },
      async get() { return tab; },
      async remove(id) { calls.push(id); },
    },
    scripting: { async executeScript(options) { calls.push(options); return [{ result }]; } },
  };
  return { tab, calls };
}

test("a logged-out continuation can recover in YouTube's own tab", async t => {
  const posts = [1, 2].map(n => ({ source: "youtube", id: "yt_video00000" + n,
    url: "https://www.youtube.com/watch?v=video00000" + n, title: "Video " + n, private: true }));
  const { tab, calls } = setup(t, { posts, more: false });
  const videos = await companionYouTube(100, { onPartial: () => assert.fail("recovered") });
  assert.deepEqual(videos.map(p => p.id), posts.map(p => p.id));
  assert.equal(videos[1].private, undefined);
  assert.equal(calls[0]["Content-Type"], "application/json");
  assert.deepEqual(calls[1], { url: tab.url, active: false });
  assert.deepEqual(calls[2], { target: { tabId: tab.id }, world: "MAIN", files: ["companion/subscriptions.js"] });
  assert.equal(calls.at(-1), tab.id);
});

test("taking over the tab keeps the first page and prevents scripting and closing", async t => {
  const { tab, calls } = setup(t);
  tab.active = true;
  let partial = false;
  const videos = await companionYouTube(100, { onPartial: () => { partial = true; } });
  assert.equal(partial, true);
  assert.deepEqual(videos.map(p => p.id), ["yt_video000001"]);
  assert.equal(calls.length, 2);
});

test("Home recommendations never open a tab", async t => {
  const { calls } = setup(t);
  assert.equal((await companionYouTube(100, { feed: "home" })).length, 1);
  assert.deepEqual(calls, []);
});
