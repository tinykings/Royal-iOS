import { copyFile, mkdir, readFile, writeFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const output = resolve(root, "build/royal-companion");
for (const file of ["companion/youtube.mjs", "companion/rss.mjs", "companion/rss-parser.mjs", "companion/offscreen.mjs",
  "saved/shared/rss.mjs", "companion/manifest.json", "companion/worker.mjs", "companion/bridge.mjs",
  "companion/reddit-home.mjs", "companion/reddit.html", "companion/reddit.mjs", "companion/popup.html", "companion/popup.mjs", "sources.js", "saved/shared/library.mjs",
  "saved/shared/feeds.mjs", "saved/shared/style.css"]) {
  const target = resolve(output, file === "companion/manifest.json" ? "manifest.json" : file);
  await mkdir(dirname(target), { recursive: true });
  await copyFile(resolve(root, file), target);
}
// executeScript takes classic scripts. Wrap the shared parser so repeated
// snapshots in the isolated world don't redeclare any global bindings.
const sources = await readFile(resolve(root, "sources.js"), "utf8");
await writeFile(resolve(output, "companion/snapshot.js"), `(() => {
  if (location.origin !== "https://www.reddit.com" || !/^\\/(?:home\\/?|for-you\\/?)?$/.test(location.pathname)) return null;
  ${sources.replace(/^export /gm, "")}
  return { target: redditForYouURL(document, location.href), posts: parseRedditHome(document, 100) };
})()`);

// Only the page world has the rendered cards' data. Return normalized videos,
// never the page's account data, continuation tokens or menu commands.
await writeFile(resolve(output, "companion/subscriptions.js"), `(() => {
  if (location.href !== "https://www.youtube.com/feed/subscriptions") return null;
  ${sources.replace(/^export /gm, "")}
  const grid = document.querySelector("ytd-browse[page-subtype='subscriptions'] ytd-rich-grid-renderer")
    ?? document.querySelector("ytd-rich-grid-renderer");
  if (!grid) return null;
  const cards = [...grid.querySelectorAll("#contents > ytd-rich-item-renderer")]
    .filter(card => !card.closest("ytd-rich-shelf-renderer, ytd-rich-section-renderer"));
  const items = cards.map(card => card.data);
  const { posts } = youTubeVideos(items, 100);
  const next = grid.querySelector(":scope > #contents > ytd-continuation-item-renderer");
  if (posts.length < 100) (next ?? cards.at(-1))?.scrollIntoView({ block: "end" });
  return { posts, more: Boolean(next) };
})()`);
console.log(output);
