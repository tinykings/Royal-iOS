import { loadRSS } from "./rss.mjs";
import { fetchReddit, fetchYouTube, NotLoggedInError } from "../sources.js";
import { cleanPosts, providers } from "../saved/shared/feeds.mjs";

export function trusted(sender) {
  if (sender.frameId !== 0 || sender.origin !== "https://royal.tinyk.ing") return false;
  try {
    const url = new URL(sender.url);
    return url.origin === sender.origin && ["/saved/", "/saved/index.html"].includes(url.pathname);
  } catch { return false; }
}

export function createBridge(permissions, reddit = fetchReddit, youtube = fetchYouTube, redditHome) {
  const pending = new Map();
  async function load(action) {
    const source = action.replace(/Home$/, "");
    try {
      const access = { origins: [providers[source].origin] };
      if (!await permissions.contains(access)) return { error: "permission" };
      let partial = false;
      let posts;
      switch (action) {
        case "reddit": posts = await reddit(100, { sort: "mix" }); break;
        case "redditHome": posts = await redditHome(); break;
        case "youtubeHome": posts = await youtube(100, { feed: "home" }); break;
        case "youtube": posts = await youtube(100, { onPartial: () => { partial = true; } }); break;
      }
      if (!await permissions.contains(access)) return { error: "permission" };
      return { posts: cleanPosts(source, posts), partial };
    } catch (error) {
      return { error: error instanceof NotLoggedInError ? "login" : "failed" };
    }
  }
  return async message => {
    if (message?.version !== 1) return null;
    const { action } = message;
    if (action === "status") return { version: 1, recommendations: true, rss: true };
    if (action === "rss") {
      try { return { version: 1, ...await loadRSS(message.urls, permissions) }; }
      catch { return { version: 1, error: "failed" }; }
    }
    if (!["reddit", "youtube", "redditHome", "youtubeHome"].includes(action)) return null;
    if (!pending.has(action)) pending.set(action, load(action).finally(() => pending.delete(action)));
    return { version: 1, ...await pending.get(action) };
  };
}
