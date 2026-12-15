import { providers } from "../saved/shared/feeds.mjs";

const approve = document.querySelector("#approve");
const status = document.querySelector("#status");

function showAccess(granted) {
  approve.disabled = granted;
  approve.textContent = granted ? "Approved" : "Approve";
  status.textContent = granted ? "Refresh Home in Royal Saved to load your feeds." : "";
}

try {
  // Only request the RSS sites reported by the latest Home refresh.
  const { rssHosts = [] } = await chrome.storage.session.get("rssHosts");
  const origins = new Set(Object.values(providers).map(provider => provider.origin));
  for (const host of rssHosts) origins.add(`https://${host}/*`);
  const access = { origins: [...origins] };
  showAccess(await chrome.permissions.contains(access));

  approve.onclick = async () => {
    approve.disabled = true;
    try {
      const granted = await chrome.permissions.request(access);
      showAccess(granted);
      if (!granted) status.textContent = "Access unchanged. Choose Approve to try again.";
    } catch {
      approve.disabled = false;
      status.textContent = "Check Chrome’s site access settings and try again.";
    }
  };
} catch {
  status.textContent = "Couldn’t check site access. Reopen Royal Companion to try again.";
}
