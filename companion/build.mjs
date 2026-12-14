import { copyFile, mkdir, readFile, writeFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const output = resolve(root, "build/royal-companion");
for (const file of ["companion/rss.mjs", "companion/rss-parser.mjs", "companion/offscreen.mjs",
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
console.log(output);
