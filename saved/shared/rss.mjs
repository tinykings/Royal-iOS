// Keep the original subscription string for the iOS item hash, even if URL
// would add a trailing slash. Only normalize newly typed addresses.
export function feedAddress(input) {
  if (typeof input !== "string") return null;
  let text = input.trim().replace(/^feed:(\/\/)?/i, "").replace(/^http:/i, "https:");
  if (text.startsWith("//") || /[\\\s]/.test(text)) return null;
  if (!text.includes("://")) text = "https://" + text;
  try {
    const url = new URL(text);
    if (url.protocol !== "https:" || url.username || url.password || !url.hostname.includes(".")
        || url.hostname.includes("*")) return null;
    return url.href;
  } catch { return null; }
}

export function validSubscriptions(value) {
  return Number.isFinite(value?.modified) && value.modified >= 0 &&
    (value.additionsOnly == null || typeof value.additionsOnly === "boolean") &&
    Array.isArray(value.feeds) && value.feeds.every(feed =>
      /^https:\/\//i.test(feed?.url) && feedAddress(feed.url) &&
      (feed.title == null || typeof feed.title === "string")) &&
    new Set(value.feeds.map(feed => feed.url)).size === value.feeds.length;
}

// Replay just the pending URLs on a newer iPhone list, preserving its ordering.
export function editSubscriptions(snapshot, edits, modified) {
  const feeds = [...(snapshot?.feeds ?? [])];
  for (const { url, remove } of edits) {
    const index = feeds.findIndex(feed => feedAddress(feed.url) === feedAddress(url));
    if (remove && index >= 0) feeds.splice(index, 1);
    if (!remove && index < 0) feeds.push({ url });
  }
  return { feeds, modified: Math.max(modified, (snapshot?.modified ?? 0) + 0.001),
    ...(!snapshot || snapshot.additionsOnly ? { additionsOnly: true } : {}) };
}
