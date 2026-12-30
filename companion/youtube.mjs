import { fetchYouTube } from "../sources.js";
import { cleanPosts } from "../saved/shared/feeds.mjs";

const subscriptions = "https://www.youtube.com/feed/subscriptions";

// Chrome's worker cannot sign continuation requests like the native client.
// On failure let YouTube itself paginate, without requesting cookie access.
export async function companionYouTube(limit, options) {
  let partial = false;
  const posts = await fetchYouTube(limit, { ...options, onPartial: () => { partial = true; } });
  if (!partial) return posts;

  const { tabs, scripting } = chrome;
  let id, best = posts;
  try {
    ({ id } = await tabs.create({ url: subscriptions, active: false }));
    let stable = 0;
    for (let attempt = 0; attempt < 30; attempt++) {
      await new Promise(resolve => setTimeout(resolve, 500));
      const tab = await tabs.get(id);
      if (tab.active) break;
      if (tab.pendingUrl || !tab.url) continue;
      if (tab.url !== subscriptions) break;
      const [{ result }] = await scripting.executeScript({
        target: { tabId: id }, world: "MAIN", files: ["companion/subscriptions.js"],
      });
      if (!result?.posts?.length) continue;
      const videos = cleanPosts("youtube", result.posts);
      // Never mix accounts or discard the original page after a navigation.
      if (!posts.every((post, i) => videos[i]?.id === post.id)) continue;
      if (videos.length > best.length) {
        best = videos;
        stable = 0;
      }
      if (best.length >= limit) return best.slice(0, limit);
      if (result.more || videos.length !== best.length) stable = 0;
      else if (best.length > posts.length && ++stable >= 3) return best;
    }
  } catch { /* The tab may have closed or access may have been revoked. */ }
  finally {
    if (id != null) {
      const tab = await tabs.get(id).catch(() => null);
      if (tab && !tab.active && (tab.pendingUrl || tab.url) === subscriptions) {
        await tabs.remove(id).catch(() => {});
      }
    }
  }
  options.onPartial?.();
  return best;
}
