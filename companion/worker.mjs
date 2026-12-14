import { createBridge, trusted } from "./bridge.mjs";
import { redditRecommendations } from "./reddit-home.mjs";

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
