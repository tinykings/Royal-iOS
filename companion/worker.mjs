import { createBridge, trusted } from "./bridge.mjs";
import { redditRecommendations } from "./reddit-home.mjs";

const handle = createBridge(chrome.permissions, undefined, undefined, redditRecommendations);
chrome.runtime.onMessageExternal.addListener((message, sender, respond) => {
  if (!trusted(sender)) return false;
  handle(message).then(respond);
  return true;
});
