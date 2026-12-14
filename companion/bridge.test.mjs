import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { createBridge, trusted } from "./bridge.mjs";
import { NotLoggedInError } from "../sources.js";
import { COMPANION_ID, mix, providers, request } from "../saved/shared/feeds.mjs";

const manifest = JSON.parse(readFileSync(new URL("./manifest.json", import.meta.url)));
const granted = { contains: async () => true };
const message = action => ({ action, version: 1 });
const post = (id, source = "reddit") => ({ id, title: id, url: "https://example.com/" + id, source });

test("the unpacked ID matches Royal Saved and feed host access stays optional", () => {
  const id = createHash("sha256").update(Buffer.from(manifest.key, "base64")).digest("hex")
    .slice(0, 32).replace(/./g, digit => String.fromCharCode(97 + parseInt(digit, 16)));
  assert.equal(id, COMPANION_ID);
  assert.deepEqual(manifest.optional_host_permissions, [...Object.values(providers).map(p => p.origin), "https://*/*"]);
  assert.deepEqual(manifest.permissions, ["offscreen", "scripting", "storage"]);
  assert.equal(manifest.host_permissions, undefined);
  assert.deepEqual(manifest.externally_connectable.matches, ["https://royal.tinyk.ing/saved/*"]);
});

test("only the top-level Royal Saved page can call the bridge", () => {
  const origin = "https://royal.tinyk.ing";
  const sender = { origin, url: origin + "/saved/", frameId: 0 };
  assert.ok(trusted(sender));
  assert.ok(trusted({ ...sender, url: origin + "/saved/index.html?x=1" }));
  for (const override of [{ frameId: 1 }, { origin: "null" }, { url: origin + "/" },
    { url: origin + ".example.com/saved/" }, { url: origin + "/saved/other" }, { url: "" }]) {
    assert.equal(trusted({ ...sender, ...override }), false);
  }
});

test("unknown commands, old versions and denied hosts never start a fetch", async () => {
  let calls = 0;
  const handle = createBridge({ contains: async () => false }, () => calls++, () => calls++);
  for (const action of ["fetch", "constructor", ["youtube"], "__proto__"]) assert.equal(await handle(message(action)), null);
  assert.equal(await handle({ version: 2, action: "reddit" }), null);
  assert.deepEqual(await handle(message("status")), { version: 1, recommendations: true, rss: true });
  assert.equal((await handle(message("youtube"))).error, "permission");
  assert.equal(calls, 0);
});

test("simultaneous tabs share a fixed mix request and get only safe normalized posts", async () => {
  let calls = 0;
  const handle = createBridge(granted, async (limit, options) => {
    calls++;
    assert.equal(limit, 100);
    assert.deepEqual(options, { sort: "mix" });
    return [{ ...post("t3_a"), secret: "private" }, post("yt_b", "youtube"), { ...post("c"), url: "javascript:void(0)" }];
  });
  const runtime = { sendMessage: (id, msg) => {
    assert.equal(id, COMPANION_ID);
    return handle({ ...msg, url: "https://example.com", sort: "top" });
  } };
  const [first, second] = await Promise.all([request("reddit", runtime), request("reddit", runtime)]);
  assert.equal(calls, 1);
  assert.deepEqual(first, second);
  assert.deepEqual(first.posts.map(p => p.id), ["t3_a"]);
  assert.equal(first.posts[0].secret, undefined);
});

test("provider errors are sanitized and partial subscriptions remain usable", async () => {
  const handle = createBridge(granted, () => { throw new NotLoggedInError("private"); }, (limit, options) => {
    options.onPartial();
    return [post("yt_a", "youtube")];
  });
  assert.deepEqual(await handle(message("reddit")), { version: 1, error: "login" });
  const result = await handle(message("youtube"));
  assert.equal(result.partial, true);
  assert.equal(result.posts.length, 1);
  assert.deepEqual(await request("status", {}), { error: "offline" });
  const fail = createBridge(granted, () => { throw new Error("private"); });
  assert.deepEqual(await fail(message("reddit")), { version: 1, error: "failed" });
});

test("revoking site access during refresh discards the response", async () => {
  let allowed = true;
  const handle = createBridge({ contains: async () => allowed }, () => {
    allowed = false;
    return [post("a")];
  });
  assert.deepEqual(await handle(message("reddit")), { version: 1, error: "permission" });
});

test("Home alternates providers, skips duplicate links and IDs and drains uneven lists", () => {
  const a = [post("a"), post("b"), post("c")];
  const b = [{ ...post("d"), url: a[0].url }, post("e"), post("b"), post("f"), post("g")];
  assert.deepEqual(mix([a, b]).map(p => p.id), ["a", "e", "b", "f", "c", "g"]);
  assert.deepEqual(mix([[], a]), a);
});

test("recommendation reads use the matching provider permissions and Home feed", async () => {
  const origins = [];
  const handle = createBridge({ contains: async access => { origins.push(access.origins[0]); return true; } },
    undefined, async (_, options) => {
      assert.equal(options.feed, "home");
      return [post("yt_video", "youtube")];
    }, async () => [post("t3_card")]);
  const runtime = { sendMessage: (_, msg) => handle(msg) };
  assert.equal((await request("status", runtime)).recommendations, true);
  assert.equal((await request("redditHome", runtime)).posts[0].id, "t3_card");
  assert.equal((await request("youtubeHome", runtime)).posts[0].id, "yt_video");
  assert.deepEqual(origins, [providers.reddit.origin, providers.reddit.origin, providers.youtube.origin, providers.youtube.origin]);
});
