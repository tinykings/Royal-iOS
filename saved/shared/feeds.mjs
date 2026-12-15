export const COMPANION_ID = "hopeooihagmimipbffaommofoeboffpi";

import { normalizePost } from "./library.mjs";

export const providers = {
  reddit: { name: "Reddit", origin: "https://www.reddit.com/*" },
  youtube: { name: "YouTube", origin: "https://www.youtube.com/*" },
};

export function cleanPosts(source, posts) {
  return posts.slice(0, 100).map(normalizePost).filter(post => post?.source === source);
}

export function problem(source, error) {
  if (error === "permission") return "Choose Approve in Royal Companion, then refresh Home.";
  const { name } = providers[source];
  if (error === "login") return `Sign in to ${name} in this Chrome profile and refresh.`;
  if (error === "partial") return `Some older ${name} posts couldn't load.`;
  if (error === "offline") return "Check Royal Companion and reload this page.";
  return `Couldn't load ${name}. Check your connection and finish any sign-in prompts on ${name}.`;
}

export async function request(action, runtime = globalThis.chrome?.runtime, urls) {
  let timer;
  try {
    const result = await Promise.race([
      runtime.sendMessage(COMPANION_ID, { version: 1, action, ...(action === "rss" ? { urls } : {}) }),
      new Promise(resolve => { timer = setTimeout(() => resolve({ version: 1, error: "timeout" }), 45000); }),
    ]);
    if (result?.version === 1) {
      if (action === "status") return { connected: true, recommendations: result.recommendations === true, rss: result.rss === true };
      if (action === "rss" && Array.isArray(result.results) && result.results.length === urls.length) {
        return { results: result.results.map(row => Array.isArray(row?.posts)
          ? { posts: cleanPosts("rss", row.posts), title: typeof row.title === "string" ? row.title : null }
          : { error: row?.error === "permission" ? "permission" : "failed" }) };
      }
      if (Array.isArray(result.posts)) return { posts: cleanPosts(action.replace(/Home$/, ""), result.posts), partial: result.partial === true };
      if (result.error) return { error: result.error };
    }
  } catch { /* Extension absent, disabled or updated. */ }
  finally { clearTimeout(timer); }
  return { error: "offline" };
}

// Round-robin like FeedStore.mix, skipping duplicate IDs and links.
export function mix(lists) {
  const ids = new Set(), urls = new Set(), posts = [];
  const queues = lists.map(list => list.values());
  while (true) {
    const before = posts.length;
    for (const queue of queues) {
      for (const post of queue) {
        if (ids.has(post.id) || urls.has(post.url)) continue;
        ids.add(post.id);
        urls.add(post.url);
        posts.push(post);
        break;
      }
    }
    if (posts.length === before) return posts;
  }
}
