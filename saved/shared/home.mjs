import { normalizePost } from "./library.mjs";
import { mix } from "./feeds.mjs";

// Regular sources can load during sync. The divider is frozen once calculated,
// so even a slow pull must finish before we return posts for classification.
export async function loadHomeSources(request, syncSettings) {
  const load = async key => [key, await request(key)];
  const regular = Promise.all(["reddit", "youtube"].map(load));
  const settings = await syncSettings();
  if (!settings) return null;
  const { recommendations, urls, rss } = settings;
  const extras = recommendations ? Promise.all(["redditHome", "youtubeHome"].map(load)) : [];
  const articles = rss ? request("rss", undefined, urls) : null;
  return { recommendations, urls, updates: [...await regular, ...await extras], resultRSS: await articles };
}

// Keep subscriptions ahead of duplicates from either recommendation feed.
export function homePosts(lists, recommendations, previousYouTube = []) {
  const regular = [lists.reddit ?? [], lists.rss ?? [], lists.youtube ?? []];
  if (!recommendations) return mix(regular).filter(post => !post.nsfw);
  const ids = new Set(regular.flat().map(post => post.id));
  const urls = new Set(regular.flat().map(post => post.url));
  const known = new Set(previousYouTube.map(post => post.id));
  const videos = lists.youtubeHome ?? [];
  const ranked = [...videos.filter(post => !known.has(post.id)), ...videos.filter(post => known.has(post.id))];
  const extras = [lists.redditHome ?? [], ranked].map(posts => posts
    .filter(post => !ids.has(post.id) && !urls.has(post.url))
    .map(post => ({ ...post, recommended: true })));
  return mix([...regular, ...extras]).filter(post => !post.nsfw);
}

// Like FeedStore.fetchRSS, only the newest five articles from each site
// count as new the first time it returns posts. Empty or failed reads can retry.
export function collectRSS(feeds, previous = []) {
  const loaded = new Set(previous);
  const articles = new Map(), older = [];
  for (const [url, posts] of feeds) {
    if (!posts?.length) continue;
    if (!loaded.has(url)) {
      loaded.add(url);
      older.push(...posts.toSorted((a, b) => b.created - a.created).slice(5).map(post => post.id));
    }
    for (const post of posts) if (!articles.has(post.id)) articles.set(post.id, post);
  }
  const posts = [...articles.values()].sort((a, b) => b.created - a.created).slice(0, 100);
  return { posts, older, loaded: [...loaded] };
}

// Match FeedStore.splitByRefresh and orderedSeen. Freeze the split for this
// refresh even when another tab or the phone subsequently sends more seen IDs.
export function splitHome(posts, videos, seen, previous, now = Date.now()) {
  const known = new Set(seen.ids);
  const priorVideos = new Set(previous?.videos);
  const firstKnown = videos.findIndex(p => known.has(p.id));
  const deepest = videos.findLastIndex(p => priorVideos.has(p.id));
  const positions = new Map(videos.map((p, index) => [p.id, index]));
  const counts = new Map(), fresh = [], earlier = new Map();
  function isNew(post) {
    if (!previous || !known.size || !seen.sources.includes(post.source)) {
      const count = (counts.get(post.source) ?? 0) + 1;
      counts.set(post.source, count);
      return count <= 20 && !known.has(post.id);
    }
    if (known.has(post.id)) return false;
    if (post.recommended || post.source !== "youtube") return true;
    if (firstKnown < 0) return post.publishedAt == null || post.publishedAt * 1000 > previous.time;
    const index = positions.get(post.id);
    return index < firstKnown || (index <= deepest && !priorVideos.has(post.id));
  }
  for (const post of posts) {
    if (isNew(post)) fresh.push(post);
    else earlier.set(post.id, post);
  }
  const ordered = [];
  for (const id of previous?.order ?? []) {
    if (earlier.has(id)) ordered.push(earlier.get(id));
    earlier.delete(id);
  }
  const rows = [...fresh, ...ordered, ...earlier.values()];
  const ids = videos.map(p => p.id);
  for (const id of ids) priorVideos.delete(id);
  return {
    rows, newCount: fresh.length,
    divider: fresh.length && fresh.length < rows.length ? previous?.time : null,
    history: { time: now, rssFeeds: previous?.rssFeeds ?? [], order: rows.map(p => p.id), videos: [...priorVideos, ...ids].slice(-1000) },
  };
}

// Restore the split as displayed. The synced seen set already includes these
// rows, so running splitHome again would move every post below the divider.
export function restoreHome(snapshot, existingFeeds = []) {
  if (!snapshot) return null;
  const { rows, newCount, divider, time, videos, rssFeeds = existingFeeds } = snapshot;
  if (!Array.isArray(rssFeeds) || rssFeeds.some(url => typeof url !== "string") ||
      !Array.isArray(rows) || !rows.length || rows.length > 500 ||
      !Number.isInteger(newCount) || newCount < 0 || newCount > rows.length ||
      !Number.isFinite(time) || (divider != null && !Number.isFinite(divider)) ||
      !Array.isArray(videos) || videos.length > 1000 || videos.some(id => typeof id !== "string")) return null;
  const posts = rows.map(normalizePost);
  if (posts.includes(null)) return null;
  const visible = posts.filter(post => !post.nsfw);
  if (!visible.length) return null;
  const count = posts.slice(0, newCount).filter(post => !post.nsfw).length;
  return { rows: visible, newCount: count, divider: count && count < visible.length ? divider : null,
    history: { time, videos, rssFeeds, order: visible.map(p => p.id) } };
}
