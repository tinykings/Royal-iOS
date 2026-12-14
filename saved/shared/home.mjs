import { mix } from "./feeds.mjs";

// Keep subscriptions ahead of duplicates from either recommendation feed.
export function homePosts(lists, recommendations) {
  const regular = [lists.reddit ?? [], lists.rss ?? [], lists.youtube ?? []];
  if (!recommendations) return mix(regular);
  const ids = new Set(regular.flat().map(post => post.id));
  const urls = new Set(regular.flat().map(post => post.url));
  const extras = [lists.redditHome ?? [], lists.youtubeHome ?? []].map(posts => posts
    .filter(post => !ids.has(post.id) && !urls.has(post.url))
    .map(post => ({ ...post, recommended: true })));
  return mix([...regular, ...extras]);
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
    history: { time: now, order: rows.map(p => p.id), videos: [...priorVideos, ...ids].slice(-1000) },
  };
}
