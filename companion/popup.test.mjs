import test from "node:test";
import assert from "node:assert/strict";

test("one approval covers both providers and only the current RSS sites", async t => {
  const button = {}, status = {}, requests = [];
  let granted = false;
  globalThis.document = { querySelector: id => id === "#approve" ? button : status };
  globalThis.chrome = {
    storage: { session: { get: async () => ({ rssHosts: ["news.example", "www.youtube.com"] }) } },
    permissions: {
      contains: async () => granted,
      request: async access => { requests.push(access); return granted; },
    },
  };
  t.after(() => { delete globalThis.chrome; delete globalThis.document; });

  await import("./popup.mjs");
  assert.equal(requests.length, 0);
  await button.onclick();
  assert.deepEqual(requests, [{ origins: [
    "https://www.reddit.com/*", "https://www.youtube.com/*", "https://news.example/*",
  ] }]);
  assert.equal(button.disabled, false);
  assert.match(status.textContent, /try again/);

  granted = true;
  await button.onclick();
  assert.equal(button.disabled, true);
  assert.match(status.textContent, /Refresh Home/);
});
