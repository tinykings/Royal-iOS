import { feedAddress } from "../saved/shared/rss.mjs";
import { cleanPosts } from "../saved/shared/feeds.mjs";
import { parseOffscreen } from "./offscreen.mjs";

const limit = 10_000_000;
async function download(url) {
  const response = await fetch(url, {
    credentials: "omit", referrerPolicy: "no-referrer", signal: AbortSignal.timeout(15000),
    headers: { Accept: "application/rss+xml, application/atom+xml, application/xml, text/xml, */*;q=0.5" },
  });
  if (!response.ok || new URL(response.url).origin !== new URL(url).origin ||
      Number(response.headers.get("content-length")) > limit) {
    await response.body?.cancel();
    throw new Error("Unavailable feed");
  }
  let size = 0, xml = "";
  const decoder = new TextDecoder();
  const reader = response.body.getReader();
  while (true) {
    const { done, value: chunk } = await reader.read();
    if (done) break;
    size += chunk.length;
    if (size > limit) {
      await reader.cancel();
      throw new Error("Oversized feed");
    }
    xml += decoder.decode(chunk, { stream: true });
  }
  return xml + decoder.decode();
}

export async function loadRSS(urls, permissions, parse = parseOffscreen) {
  if (!Array.isArray(urls) || !urls.every(url => /^https:\/\//i.test(url) && feedAddress(url))) return { error: "failed" };
  const hosts = urls.map(url => new URL(url).hostname);
  // Only hostnames for the popup, never subscription paths or private query strings.
  await chrome.storage.session.set({ rssHosts: [...new Set(hosts)] });
  const results = [], queue = urls.keys();
  async function next() {
    for (const index of queue) {
      const url = urls[index];
      const access = { origins: ["https://" + hosts[index] + "/*"] };
      try {
        if (!await permissions.contains(access)) { results[index] = { error: "permission" }; continue; }
        const xml = await download(url);
        const result = await parse({ target: "rss-parser", xml, url });
        if (!result) throw new Error("Invalid feed");
        results[index] = await permissions.contains(access)
          ? { title: result.title, posts: cleanPosts("rss", result.posts) } : { error: "permission" };
      } catch { results[index] = { error: "failed" }; }
    }
  }
  await Promise.all(Array.from({ length: Math.min(6, urls.length) }, next));
  return { results };
}
