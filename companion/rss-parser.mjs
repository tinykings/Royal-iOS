// Matches RSSFetcher.post in Royal/RSSFeeds.swift. Hash the original feed
// address and GUID, before normalizing the display link.
export async function itemID(feed, guid, link, comments) {
  for (const value of [comments, guid, link]) {
    try {
      const url = new URL(value);
      const id = url.searchParams.get("id");
      if (url.hostname === "news.ycombinator.com" && url.pathname === "/item" && /^\d+$/.test(id)) return "hn_" + id;
    } catch { /* Opaque GUID. */ }
  }
  const bytes = new TextEncoder().encode(feed + " " + (guid || link));
  const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  return "rss_" + Array.from(hash.slice(0, 12), n => n.toString(16).padStart(2, "0")).join("");
}

function http(value, base) {
  if (!value) return null;
  try {
    const url = new URL(value, base);
    if (["http:", "https:"].includes(url.protocol)) return base ? url.href : value;
  } catch { /* Ignore malformed links. */ }
  return null;
}

export async function parseRSS(xml, url) {
  if (/<!DOCTYPE/i.test(xml)) return null;
  const parser = new DOMParser();
  const doc = parser.parseFromString(xml, "application/xml");
  const root = doc.documentElement;
  if (doc.querySelector("parsererror") || !["rss", "RDF", "feed"].includes(root.localName)) return null;
  const child = (node, name) => [...node.children].find(el => el.localName === name);
  const text = (node, name) => child(node, name)?.textContent.trim() || null;
  const title = text(child(root, "channel") ?? root, "title");
  const label = title || new URL(url).hostname;
  const container = root.localName === "rss" ? child(root, "channel") : root;
  if (!container) return null;
  const entries = [...container.children].filter(el => ["entry", "item"].includes(el.localName));
  const posts = await Promise.all(entries.slice(0, 500).map(async item => {
    const guid = text(item, "guid") ?? text(item, "id");
    const comments = http(text(item, "comments"));
    const link = [...item.children].find(el => el.localName === "link" && (!el.hasAttribute("rel") || el.getAttribute("rel") === "alternate"));
    const href = http(link?.getAttribute("href") || link?.textContent.trim()) ?? http(guid) ?? comments;
    if (!href) return null;
    const summary = text(item, "encoded") || text(item, "content") || text(item, "description") || text(item, "summary") || "";
    const body = parser.parseFromString(summary, "text/html").body;
    const plain = body.textContent.trim();
    const headline = text(item, "title") || plain.slice(0, 120);
    if (!headline) return null;
    const image = [...item.querySelectorAll("[url]")].find(el => el.localName === "thumbnail" ||
      el.getAttribute("type")?.startsWith("image/") || el.getAttribute("medium") === "image");
    const date = Date.parse(text(item, "pubDate") || text(item, "published") || text(item, "updated") || text(item, "date"));
    return {
      source: "rss", id: await itemID(url, guid, href, comments), label, title: headline,
      url: href, commentsUrl: comments ?? href, created: Number.isFinite(date) ? date / 1000 : null,
      image: http(image?.getAttribute("url") || body.querySelector("img")?.getAttribute("src"), href),
      score: Number(plain.match(/Points:\s*(\d+)/)?.[1]) || null,
      comments: Number(plain.match(/# Comments:\s*(\d+)/)?.[1]) || null,
    };
  }));
  return { title, posts: posts.filter(Boolean).sort((a, b) => b.created - a.created).slice(0, 100) };
}
