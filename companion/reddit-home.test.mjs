import test from "node:test";
import assert from "node:assert/strict";
import { redditRecommendations } from "./reddit-home.mjs";
import { NotLoggedInError } from "../sources.js";

const home = "https://www.reddit.com/";
const cards = [{ label: "r/Followed" }, { label: "r/Discovery" }];

function setup(t, snapshots = []) {
  const calls = [];
  const tab = { id: 17, url: home, active: false };
  const originalFetch = globalThis.fetch;
  t.after(() => {
    globalThis.fetch = originalFetch;
    delete globalThis.chrome;
  });
  globalThis.fetch = async () => Response.json({
    data: { children: [{ data: { display_name: "followed" } }] },
  });
  globalThis.chrome = {
    runtime: { getContexts: async () => [], sendMessage: async () => null },
    offscreen: { createDocument: async () => {}, closeDocument: async () => calls.push("closed") },
    tabs: {
      async create(options) { calls.push(options); return tab; },
      async get(id) { assert.equal(id, tab.id); return tab; },
      async update(id, { url }) { assert.equal(id, tab.id); calls.push(url); tab.url = url; },
      async remove(id) { calls.push(["removed", id]); },
    },
    scripting: {
      async executeScript({ target, files }) {
        assert.deepEqual(target, { tabId: tab.id });
        assert.deepEqual(files, ["companion/snapshot.js"]);
        calls.push("snapshot");
        return [{ result: snapshots.shift() }];
      },
    },
  };
  t.mock.method(globalThis, "setTimeout", callback => queueMicrotask(callback));
  return { calls, tab };
}

test("server-rendered Home needs no tab, even when every card is followed", async t => {
  const { calls } = setup(t);
  chrome.runtime.sendMessage = async () => cards.slice(0, 1);
  assert.deepEqual(await redditRecommendations(), []);
  assert.deepEqual(calls, ["closed"]);
});

test("empty HTML falls back to rendered For You and excludes followed communities", async t => {
  const target = home + "?feed=for-you";
  const { calls } = setup(t, [{ target, posts: cards }, { posts: null }, { posts: cards }]);
  assert.deepEqual(await redditRecommendations(), [cards[1]]);
  assert.deepEqual(calls, ["closed", { url: home, active: false }, "snapshot", target,
    "snapshot", "snapshot", ["removed", 17]]);
});

test("failed fetch can recover without following an unrelated link", async t => {
  const { calls } = setup(t, [{ target: home + "r/other", posts: cards }]);
  chrome.runtime.sendMessage = async () => { throw new Error("network"); };
  assert.deepEqual(await redditRecommendations(), [cards[1]]);
  assert.deepEqual(calls.at(-1), ["removed", 17]);
  assert.equal(calls.includes(home + "r/other"), false);
});

test("login redirects report login and close the temporary tab", async t => {
  const { tab, calls } = setup(t);
  tab.url = home + "login/";
  await assert.rejects(redditRecommendations(), NotLoggedInError);
  assert.deepEqual(calls.at(-1), ["removed", 17]);
});

test("leave a tab the user has taken over alone", async t => {
  const { tab, calls } = setup(t);
  tab.active = true;
  await assert.rejects(redditRecommendations(), /in use/);
  assert.deepEqual(calls, ["closed", { url: home, active: false }]);
});

test("stop waiting and clean up when no cards appear", async t => {
  const { calls } = setup(t);
  await assert.rejects(redditRecommendations(), /No rendered/);
  assert.deepEqual(calls.at(-1), ["removed", 17]);
});
