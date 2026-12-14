import { fetchReddit, fetchYouTube, NotLoggedInError } from "../sources.js";
import { cleanPosts, providers } from "../saved/shared/feeds.mjs";

export function trusted(sender) {
  if (sender.frameId !== 0 || sender.origin !== "https://royal.tinyk.ing") return false;
  try {
    const url = new URL(sender.url);
    return url.origin === sender.origin && ["/saved/", "/saved/index.html"].includes(url.pathname);
  } catch { return false; }
}

export function createBridge(permissions, reddit = fetchReddit, youtube = fetchYouTube) {
  const pending = new Map();
  async function load(source) {
    try {
      const access = { origins: [providers[source].origin] };
      if (!await permissions.contains(access)) return { error: "permission" };
      let partial = false;
      const posts = source === "reddit" ? await reddit(100, { sort: "mix" })
        : await youtube(100, { onPartial: () => { partial = true; } });
      if (!await permissions.contains(access)) return { error: "permission" };
      return { posts: cleanPosts(source, posts), partial };
    } catch (error) {
      return { error: error instanceof NotLoggedInError ? "login" : "failed" };
    }
  }
  return async message => {
    if (message?.version !== 1) return null;
    const { action } = message;
    if (action === "status") return { version: 1 };
    if (typeof action !== "string" || !Object.hasOwn(providers, action)) return null;
    if (!pending.has(action)) pending.set(action, load(action).finally(() => pending.delete(action)));
    return { version: 1, ...await pending.get(action) };
  };
}
