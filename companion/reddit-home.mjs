import { fetchSubscribedSubreddits, NotLoggedInError } from "../sources.js";

export async function redditRecommendations() {
  const followed = await fetchSubscribedSubreddits({ nsfw: true });
  if (!followed.length) throw new NotLoggedInError();
  const names = new Set(followed.map(name => "r/" + name.toLowerCase()));
  const cards = await staticHome().catch(() => null);
  const posts = cards?.length ? cards : await renderedHome();
  return posts.filter(post => !names.has(post.label.toLowerCase()));
}

async function staticHome() {
  if (!(await chrome.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] })).length) {
    await chrome.offscreen.createDocument({
      url: "companion/reddit.html", reasons: ["DOM_PARSER"],
      justification: "Read recommended posts from Reddit Home without running page scripts.",
    });
  }
  try {
    return await chrome.runtime.sendMessage({ target: "reddit-parser" });
  } finally { await chrome.offscreen.closeDocument(); }
}

const home = "https://www.reddit.com/";
function isHome(url) {
  if (!url) return false;
  const { origin, pathname } = new URL(url);
  return origin === "https://www.reddit.com" && /^\/(?:home\/?|for-you\/?)?$/.test(pathname);
}

// Reddit sometimes delivers only a shell to fetch(). Let it render in a
// temporary background tab. Never read or navigate an existing Reddit tab.
async function renderedHome() {
  const { tabs, scripting } = chrome;
  const { id } = await tabs.create({ url: home, active: false });
  let selected = false;
  try {
    for (let attempt = 0; attempt < 40; attempt++) {
      await new Promise(resolve => setTimeout(resolve, 500));
      const tab = await tabs.get(id);
      if (tab.active) throw new Error("Reddit tab in use");
      if (tab.pendingUrl || !tab.url) continue;
      if (tab.url.startsWith(home + "login")) throw new NotLoggedInError();
      if (!isHome(tab.url)) break;

      const [{ result }] = await scripting.executeScript({
        target: { tabId: id }, injectImmediately: true, files: ["companion/snapshot.js"],
      });
      if (!selected && isHome(result?.target)) {
        selected = true;
        await tabs.update(id, { url: result.target });
      } else if (result?.posts?.length) {
        return result.posts;
      }
    }
    throw new Error("No rendered Reddit Home cards");
  } finally {
    const tab = await tabs.get(id).catch(() => null);
    const url = tab?.pendingUrl || tab?.url;
    if (tab && !tab.active && (isHome(url) || url?.startsWith(home + "login"))) {
      await tabs.remove(id).catch(() => {});
    }
  }
}
