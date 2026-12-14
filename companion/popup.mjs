import { providers, problem } from "../saved/shared/feeds.mjs";

for (const [source, { name, origin }] of Object.entries(providers)) {
  const access = { origins: [origin] };
  const section = document.createElement("section");
  const row = document.createElement("div");
  row.className = "actions";
  const label = document.createElement("strong");
  label.textContent = name;
  const toggle = document.createElement("button");
  const test = document.createElement("button");
  test.textContent = "Test";
  const status = document.createElement("output");
  row.append(label, test, toggle);
  section.append(row, status);
  document.querySelector("#providers").append(section);
  let enabled;
  async function update() {
    enabled = await chrome.permissions.contains(access);
    test.hidden = !enabled;
    toggle.textContent = enabled ? "Disable" : "Enable";
    toggle.classList.toggle("secondary", enabled);
  }
  toggle.onclick = async () => {
    status.textContent = "";
    try {
      if (enabled) await chrome.permissions.remove(access);
      else await chrome.permissions.request(access);
    } catch { status.textContent = "Check Chrome’s site access settings."; }
    await update();
  };
  test.onclick = async () => {
    test.disabled = toggle.disabled = true;
    status.textContent = "Loading…";
    try {
      const result = await chrome.runtime.sendMessage({ version: 1, action: source });
      status.textContent = result.error ? problem(source, result.error)
        : `${result.count} posts loaded.${result.partial ? " " + problem(source, "partial") : ""}`;
    } catch { status.textContent = "Test failed. Reopen the popup and try again."; }
    finally { test.disabled = toggle.disabled = false; }
  };
  await update();
}

// Request only the specific hosts reported by the most recent Home refresh.
const { rssHosts = [] } = await chrome.storage.session.get("rssHosts");
const rss = document.createElement("section");
const heading = document.createElement("strong");
heading.textContent = "RSS feeds";
const hint = document.createElement("p");
hint.textContent = rssHosts.length ? "Allow feed sites, then refresh Home. RSS requests omit cookies."
  : "Refresh Home in Royal Saved to see your feed sites here.";
rss.append(heading, hint);
document.querySelector("#providers").append(rss);
for (const host of rssHosts) {
  // These hosts already have a toggle above that also enables signed-in reads.
  if (Object.values(providers).some(provider => new URL(provider.origin).hostname === host)) continue;
  const access = { origins: [`https://${host}/*`] };
  const row = document.createElement("div");
  row.className = "actions";
  const label = document.createElement("strong");
  label.textContent = host;
  const button = document.createElement("button");
  const update = async () => {
    const enabled = await chrome.permissions.contains(access);
    button.textContent = enabled ? "Disable" : "Allow";
    button.classList.toggle("secondary", enabled);
    button.onclick = async () => {
      try {
        if (enabled) await chrome.permissions.remove(access);
        else await chrome.permissions.request(access);
      } catch { hint.textContent = "Check Chrome’s site access settings."; }
      await update();
    };
  };
  await update();
  row.append(label, button);
  rss.append(row);
}
