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
const allowAll = document.createElement("button");
allowAll.textContent = "Allow all RSS feeds";
allowAll.hidden = true;
rss.append(heading, hint, allowAll);
document.querySelector("#providers").append(rss);

// Keep Reddit and YouTube separate because their toggles also enable signed-in reads.
const providerHosts = new Set(Object.values(providers).map(provider => new URL(provider.origin).hostname));
const sites = rssHosts.filter(host => !providerHosts.has(host)).map(host => {
  const row = document.createElement("div");
  row.className = "actions";
  const label = document.createElement("strong");
  label.textContent = host;
  const button = document.createElement("button");
  row.append(label, button);
  rss.append(row);
  const site = { origin: `https://${host}/*`, button, enabled: false };
  button.onclick = () => changeAccess([site.origin], site.enabled);
  return site;
});

function setBusy(busy) {
  allowAll.disabled = busy;
  for (const site of sites) site.button.disabled = busy;
}

async function updateRSS() {
  await Promise.all(sites.map(async site => {
    site.enabled = await chrome.permissions.contains({ origins: [site.origin] });
    site.button.textContent = site.enabled ? "Disable" : "Allow";
    site.button.classList.toggle("secondary", site.enabled);
  }));
  const pending = sites.filter(site => !site.enabled).map(site => site.origin);
  allowAll.hidden = !pending.length;
  allowAll.onclick = () => changeAccess(pending, false);
  if (!rssHosts.length) {
    hint.textContent = "Refresh Home in Royal Saved to see your feed sites here.";
  } else {
    hint.textContent = pending.length
      ? `Allow ${pending.length} more ${pending.length === 1 ? "site" : "sites"}, then refresh Home. RSS requests omit cookies.`
      : "Refresh Home to load your feeds.";
    if (sites.length < rssHosts.length) hint.textContent += " Manage Reddit and YouTube above.";
  }
  setBusy(false);
}

async function changeAccess(origins, remove) {
  setBusy(true);
  try {
    // Request directly from the click so Chrome retains the user gesture.
    const changed = remove ? await chrome.permissions.remove({ origins })
      : await chrome.permissions.request({ origins });
    await updateRSS();
    if (!changed) hint.textContent = "Site access unchanged. You can try again or allow individual sites.";
  } catch {
    hint.textContent = "Check Chrome’s site access settings.";
    setBusy(false);
  }
}

setBusy(true);
await updateRSS();
