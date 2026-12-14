import { createBridge, trusted } from "./bridge.mjs";

import { fetchSubscribedSubreddits, NotLoggedInError } from "../sources.js";

async function redditRecommendations() {
  const followed = await fetchSubscribedSubreddits({ nsfw: true });
  if (!followed.length) throw new NotLoggedInError();
  const names = new Set(followed.map(name => "r/" + name.toLowerCase()));
  if (!(await chrome.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] })).length) {
    await chrome.offscreen.createDocument({
      url: "companion/reddit.html", reasons: ["DOM_PARSER"],
      justification: "Read recommended posts from Reddit Home without running page scripts.",
    });
  }
  try {
    const posts = await chrome.runtime.sendMessage({ target: "reddit-parser" });
    if (!Array.isArray(posts)) throw new Error("No Reddit Home cards");
    return posts.filter(post => !names.has(post.label.toLowerCase()));
  } finally { await chrome.offscreen.closeDocument(); }
}

const handle = createBridge(chrome.permissions, undefined, undefined, redditRecommendations);
chrome.runtime.onMessageExternal.addListener((message, sender, respond) => {
  if (!trusted(sender)) return false;
  handle(message).then(respond);
  return true;
});

// The popup can verify a provider independently of the published website.
chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (sender.url !== chrome.runtime.getURL("companion/popup.html")) return false;
  handle(message).then(result => respond({ count: result?.posts?.length, error: result?.error, partial: result?.partial }));
  return true;
});
