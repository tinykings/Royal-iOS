import { copyFile, mkdir } from "node:fs/promises";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const output = resolve(root, "build/royal-companion");
for (const file of ["companion/manifest.json", "companion/worker.mjs", "companion/bridge.mjs",
  "companion/reddit.html", "companion/reddit.mjs", "companion/popup.html", "companion/popup.mjs", "sources.js", "saved/shared/library.mjs",
  "saved/shared/feeds.mjs", "saved/shared/style.css"]) {
  const target = resolve(output, file === "companion/manifest.json" ? "manifest.json" : file);
  await mkdir(dirname(target), { recursive: true });
  await copyFile(resolve(root, file), target);
}
console.log(output);
