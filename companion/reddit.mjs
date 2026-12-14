// Parse the server-rendered cards without executing provider scripts or loading
// images. Only the worker can ask this offscreen document to read Reddit Home.
import { parseRSS } from "./rss-parser.mjs";
import { parseRedditHome, redditForYouURL } from "../sources.js";

async function home() {
  const signal = AbortSignal.timeout(10000);
  let url = "https://www.reddit.com/";
  for (let attempt = 0; attempt < 2; attempt++) {
    const response = await fetch(url, { credentials: "include", headers: { Accept: "text/html" }, signal });
    const final = new URL(response.url);
    if (!response.ok || final.origin !== "https://www.reddit.com" || final.pathname.startsWith("/login")) break;
    const doc = new DOMParser().parseFromString(await response.text(), "text/html");
    const target = redditForYouURL(doc, response.url);
    if (attempt === 0 && target && /^\/(?:home\/?|for-you\/?)?$/.test(new URL(target).pathname)) {
      url = target;
      continue;
    }
    return parseRedditHome(doc, 100);
  }
  return null;
}

chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (sender.id !== chrome.runtime.id) return false;
  if (message?.target === "rss-parser") {
    parseRSS(message.xml, message.url).then(respond, () => respond(null));
    return true;
  }
  if (message?.target !== "reddit-parser") return false;
  home().then(respond, () => respond(null));
  return true;
});
