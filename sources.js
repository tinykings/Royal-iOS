// Fetching and normalizing posts from Reddit and YouTube. RSS feeds are fetched
// natively (Royal/RSSFeeds.swift), without the login cookies these requests use.
// Every post is normalized to:
//   { source, id, title, url, commentsUrl, score, comments, created, label, image?, imageAspect?,
//     mediaImage?, mediaVideo?, nsfw? }

export const CONFIG = {
  totalItems: 100,
  redditTimeWindow: "day", // hour | day | week | month | year | all
  maxPerSubreddit: 5, // keeps huge subs from crowding out small ones
  redditMixTopPages: 4, // pages of 100 the mix sort reads from Top
};

const REDDIT = "https://www.reddit.com";
const YOUTUBE = "https://www.youtube.com";

export class NotLoggedInError extends Error {}

async function getJson(url) {
  const res = await fetch(url, { credentials: "include" });
  if (res.status === 401 || res.status === 403) {
    // Reddit serves this page to some paths whatever the session, so logging in won't help.
    if ((await res.text()).includes("blocked by network security")) {
      throw new Error(`Reddit blocked ${new URL(url).pathname}`);
    }
    throw new NotLoggedInError(`${res.status} from ${new URL(url).host}`);
  }
  if (!res.ok) throw new Error(`HTTP ${res.status} from ${url}`);
  return res.json();
}

// The feed is meant to hold only followed subreddits. Reddit answers anonymous requests,
// and accounts that follow nothing, with an empty list, and their home listings fall back
// to posts from all of Reddit; so require at least one followed subreddit. One is enough
// to know, so this asks for a single entry rather than the whole list.
async function requireSubscriptions() {
  const data = await getJson(`${REDDIT}/subreddits/mine/subscriber.json?limit=1&raw_json=1`);
  if (data.data.children.length === 0) throw new NotLoggedInError("no followed subreddits");
}

function imageUrl(value, base) {
  if (typeof value !== "string") return null;
  const decoded = value.replace(/&amp;/g, "&");
  try {
    const url = new URL(decoded, base);
    return url.protocol === "https:" ? url.href : null;
  } catch {
    return null;
  }
}

// Width over height, when Reddit reports both, so the app can size an image before it loads.
function aspect(width, height) {
  return width > 0 && height > 0 ? width / height : null;
}

function sizedImage(url, width, height) {
  const href = imageUrl(url);
  return href ? { url: href, aspect: aspect(width, height) } : null;
}

function redditImage(post) {
  const preview = post.preview?.images?.[0];
  const galleryId = post.gallery_data?.items?.[0]?.media_id;
  const gallery = post.media_metadata?.[galleryId];
  const resolutions = preview?.resolutions ?? gallery?.p ?? [];
  const sized = resolutions.find((image) => image.width >= 640 || image.x >= 640)
    ?? resolutions[resolutions.length - 1];
  const direct = post.url_overridden_by_dest ?? post.url;
  return sizedImage(sized?.url ?? sized?.u, sized?.width ?? sized?.x, sized?.height ?? sized?.y)
    ?? sizedImage(preview?.source?.url, preview?.source?.width, preview?.source?.height)
    ?? sizedImage(gallery?.s?.u, gallery?.s?.x, gallery?.s?.y)
    ?? (/\.(?:jpe?g|png|gif|webp)(?:[?#]|$)/i.test(direct ?? "") ? sizedImage(direct) : null)
    ?? (post.crosspost_parent_list?.[0] ? redditImage(post.crosspost_parent_list[0]) : null)
    ?? sizedImage(post.thumbnail, post.thumbnail_width, post.thumbnail_height);
}

function redditVideoURL(value) {
  const url = imageUrl(value);
  if (!url) return null;
  const { hostname, pathname } = new URL(url);
  if (/\.(?:mp4|m3u8|mov)$/i.test(pathname)) return url;
  const redditVideo = /^\/([a-z0-9]+)(?:\/DASHPlaylist\.mpd|\/)?$/i.exec(pathname);
  return hostname === "v.redd.it" && redditVideo
    ? `https://v.redd.it/${redditVideo[1]}/HLSPlaylist.m3u8` : null;
}

function redditMedia(post) {
  const preview = post.preview?.images?.[0]?.source;
  const galleryId = post.gallery_data?.items?.[0]?.media_id;
  const gallery = post.media_metadata?.[galleryId]?.s;
  const direct = post.url_overridden_by_dest ?? post.url;
  const video = post.secure_media?.reddit_video ?? post.media?.reddit_video ?? post.preview?.reddit_video_preview;
  const parent = post.crosspost_parent_list?.[0];
  const inherited = parent ? redditMedia(parent) : {};
  return {
    mediaImage: imageUrl(gallery?.u)
      ?? (/\.(?:jpe?g|png|gif|webp|avif)(?:[?#]|$)/i.test(direct ?? "") ? imageUrl(direct) : null)
      ?? imageUrl(preview?.url) ?? inherited.mediaImage ?? null,
    mediaVideo: redditVideoURL(video?.hls_url) ?? redditVideoURL(video?.fallback_url)
      ?? redditVideoURL(direct)
      ?? inherited.mediaVideo ?? null,
  };
}

// Reddit can remember Following as the homepage default. Use the homepage's own
// For You link, since the query parameter and tab label can vary with its rollout.
export function redditForYouURL(document, currentURL) {
  const links = Array.from(document.querySelectorAll("a[href]"), (link) => ({
    url: imageUrl(link.getAttribute("href"), currentURL),
    name: link.textContent.trim().toLowerCase(),
  })).filter(({ url }) => url && new URL(url).origin === REDDIT);
  const isFollowing = ({ url, name }) => name === "following" || new URL(url).searchParams.get("feed") === "following";
  if (!links.some(isFollowing)) return null;
  const forYou = links.find(({ url, name }) => {
    const target = new URL(url);
    return ["for-you", "for_you", "foryou", "home"].includes(target.searchParams.get("feed"))
      || (["for you", "discover", "explore"].includes(name) && /^\/(?:home\/?|for-you\/?)?$/.test(target.pathname));
  });
  return forYou?.url === currentURL ? null : forYou?.url ?? null;
}

function packagedRedditVideo(player) {
  const encoded = player?.getAttribute("packaged-media-json");
  if (!encoded) return null;
  try {
    const variants = JSON.parse(encoded).playbackMp4s?.permutations ?? [];
    return variants.map(({ source }) => source)
      .filter((source) => imageUrl(source?.url))
      .sort((a, b) => (b.dimensions?.height ?? 0) - (a.dimensions?.height ?? 0))[0]?.url ?? null;
  } catch {
    return null;
  }
}

// Read the same posts Reddit renders in its signed-in web Home feed, in display order.
// Its legacy Best listing does not include the homepage's community recommendations.
export function parseRedditHome(document, limit) {
  const cards = document.querySelectorAll("shreddit-post");
  if (!cards.length) return null;
  const posts = [];
  const seen = new Set();
  for (const card of cards) {
    const attr = (name) => card.getAttribute(name);
    const id = attr("id") ?? attr("post-id");
    const title = attr("post-title");
    const label = attr("subreddit-prefixed-name");
    const permalink = attr("permalink");
    if (!/^t3_\w+$/.test(id ?? "") || !title || !/^r\/\w+$/.test(label ?? "")
        || !/^\/r\/\w+\/comments\//.test(permalink ?? "") || seen.has(id)
        || ["promoted", "is-promoted", "stickied", "nsfw", "over-18"].some((name) => {
          const value = attr(name);
          return value !== null && value !== "false";
        })) continue;
    const commentsUrl = new URL(permalink, REDDIT).href;
    const url = imageUrl(attr("content-href"), REDDIT) ?? commentsUrl;
    const player = card.querySelector("shreddit-player, shreddit-player-2, video");
    const video = packagedRedditVideo(player)
      ?? player?.getAttribute("src") ?? player?.querySelector("source[src]")?.getAttribute("src");
    const poster = player?.getAttribute("poster");
    const image = card.querySelector("img#post-image, img.preview-img, img.i18n-post-media-img, gallery-carousel img, [slot='thumbnail'] img");
    const thumbnail = image?.getAttribute("src") ?? image?.getAttribute("data-lazy-src");
    const lightbox = card.querySelector("img.media-lightbox-img")?.getAttribute("src");
    const original = card.querySelector("a[href^='https://i.redd.it/']")?.getAttribute("href");
    const mediaImage = imageUrl(original)
      ?? (/\.(?:jpe?g|png|gif|webp|avif)(?:[?#]|$)/i.test(url) ? url : null)
      ?? imageUrl(lightbox) ?? imageUrl(thumbnail);
    const mediaVideo = redditVideoURL(video) ?? redditVideoURL(url);
    const created = Date.parse(attr("created-timestamp"));
    seen.add(id);
    posts.push({
      source: "reddit", id, title, url, commentsUrl, label,
      score: attr("score") === null ? null : Number(attr("score")),
      comments: attr("comment-count") === null ? null : Number(attr("comment-count")),
      created: Number.isFinite(created) ? created / 1000 : null,
      image: imageUrl(poster) ?? imageUrl(thumbnail) ?? mediaImage,
      imageAspect: aspect(image?.getAttribute("width"), image?.getAttribute("height")),
      mediaImage, mediaVideo,
    });
    if (posts.length >= limit) break;
  }
  return posts;
}

// Use the exact feedback item on the rendered post. Reddit owns the account request.
export async function showFewerRedditPosts(document, postID, wait = (ms) => new Promise(resolve => setTimeout(resolve, ms))) {
  const post = Array.from(document.querySelectorAll("shreddit-post")).find(
    card => (card.id || card.getAttribute("post-id")) === postID
  );
  if (!post) return "unavailable";

  // Reddit hydrates overflow menus lazily, especially below the first screen.
  post.scrollIntoView?.({ block: "center", behavior: "instant" });
  const menuButton = 'button[slot="trigger"], button[aria-label="Open user actions"], button[aria-haspopup], button[aria-label="More options"]';
  let menu, dropdown, trigger;
  for (let attempt = 0; attempt < 20; attempt++) {
    menu = post.querySelector("shreddit-post-overflow-menu")
      ?? post.shadowRoot?.querySelector("shreddit-post-overflow-menu");
    dropdown = menu?.querySelector("faceplate-dropdown-menu")
      ?? menu?.shadowRoot?.querySelector("faceplate-dropdown-menu");
    trigger = menu?.querySelector(menuButton) ?? menu?.shadowRoot?.querySelector(menuButton)
      ?? dropdown?.shadowRoot?.querySelector(menuButton);
    if (trigger && !trigger.disabled) break;
    await wait(200);
  }
  if (!trigger || trigger.disabled) return "unavailable";

  const feedbackItem = "#post-overflow-showFewer";
  const visible = element => element.getClientRects().length > 0;
  // Mobile Reddit adds the menu to a shared bottom sheet outside the post.
  const existingItems = new Set(document.querySelectorAll(feedbackItem));
  trigger.click();

  const control = '[role="menuitem"], button, a';
  const clickable = item => item.matches(control) ? item : item.querySelector(control) ?? item;
  const findAction = root => {
    const item = root?.querySelector(feedbackItem);
    if (item) return clickable(item);
    return Array.from(root?.querySelectorAll(control) ?? []).find(element =>
      /^show fewer posts like this(?: one)?$/i.test(
        (element.getAttribute?.("aria-label") || element.textContent).replace(/\s+/g, " ").trim()
      )
    );
  };

  for (let attempt = 0; attempt < 24; attempt++) {
    const localAction = [menu, menu.shadowRoot, dropdown, dropdown?.shadowRoot]
      .map(findAction).find(Boolean);
    const newItems = Array.from(document.querySelectorAll(feedbackItem)).filter(item => !existingItems.has(item));
    const action = localAction ?? (newItems.length === 1 ? clickable(newItems[0]) : null);
    if (action) {
      const noticeSelector = 'faceplate-alert, faceplate-toast, [role="status"]';
      const notices = () => Array.from(document.querySelectorAll(noticeSelector))
        .map(node => node.textContent + (node.shadowRoot?.textContent ?? ""));
      const existing = new Set(notices());
      const wasVisible = visible(post);
      action.click();
      for (let check = 0; check < 24; check++) {
        if (!post.isConnected || (wasVisible && !visible(post)) || notices().some(text =>
          !existing.has(text) && /(?:won['’]t be recommended|show you fewer posts)/i.test(text)
        )) return "applied";
        await wait(250);
      }
      return "unconfirmed";
    }
    await wait(250);
  }
  return "unavailable";
}

// The followed subreddits, A to Z. Followed people are left out, and NSFW subreddits unless
// `nsfw` is set.
export async function fetchSubscribedSubreddits({ nsfw = false } = {}) {
  const names = [];
  let after = null;
  for (let page = 0; page < 20; page++) {
    const params = new URLSearchParams({ limit: "100", raw_json: "1" });
    if (after) params.set("after", after);
    const listing = await getJson(`${REDDIT}/subreddits/mine/subscriber.json?${params}`);
    for (const { data } of listing.data.children) {
      if (data.subreddit_type !== "user" && (nsfw || !data.over18)) names.push(data.display_name);
    }
    after = listing.data.after;
    if (!after) break;
  }
  return names.sort((a, b) => a.localeCompare(b, undefined, { sensitivity: "base" }));
}

// One page of a listing: its posts, and the name to pass as `after` for the next page.
async function redditListing(path, query = {}) {
  const params = new URLSearchParams({ limit: "100", raw_json: "1", ...query });
  const { data } = await getJson(`${REDDIT}${path}.json?${params}`);
  return { posts: data.children.map((c) => c.data), after: data.after };
}

// The home Top listing, up to `pages` pages down. A page past the first that fails ends
// the list there, so a refusal further down still leaves the posts above it.
async function redditTopPages(timeframe, pages) {
  const posts = [];
  let after = null;
  for (let page = 0; page < pages; page++) {
    let listing;
    try {
      listing = await redditListing("/top", after ? { t: timeframe, after } : { t: timeframe });
    } catch (error) {
      if (page === 0) throw error;
      break;
    }
    posts.push(...listing.posts);
    after = listing.after;
    if (!after) break;
  }
  return posts;
}

// Orders posts so every subreddit's highest-scoring post comes before any subreddit's
// second, and so on down to the cap, with the higher score first within each round.
function spreadAcrossSubreddits(posts) {
  const bySubreddit = new Map();
  for (const post of [...posts].sort((a, b) => b.score - a.score)) {
    const list = bySubreddit.get(post.subreddit) ?? [];
    if (list.length < CONFIG.maxPerSubreddit) bySubreddit.set(post.subreddit, list.concat(post));
  }
  const spread = [];
  for (let rank = 0; rank < CONFIG.maxPerSubreddit; rank++) {
    const round = [...bySubreddit.values()].map((list) => list[rank]).filter(Boolean);
    spread.push(...round.sort((a, b) => b.score - a.score));
  }
  return spread;
}

// Without `subreddit`, the home listing of everything followed. With it, that subreddit alone.
//
// The "mix" sort is the All feed's. Top ranks everything followed by score alone, and its
// first 100 posts mostly come from the busiest subreddits, so the smaller ones never
// arrive to be picked. Mix reads further down Top, adds Best, which Reddit doesn't rank
// by score alone, and spreads the result across subreddits.
export async function fetchReddit(limit, { sort = "best", timeframe = CONFIG.redditTimeWindow, subreddit = "", nsfw = false } = {}) {
  if (subreddit && !/^\w+$/.test(subreddit)) throw new Error("Invalid subreddit");
  // Reddit's network security refuses Hot and New everywhere. A single subreddit only has Top.
  if (!(subreddit ? ["top"] : ["best", "top", "mix"]).includes(sort)) throw new Error("Invalid Reddit sort");
  if (!["hour", "day", "week", "month", "year", "all"].includes(timeframe)) throw new Error("Invalid Reddit timeframe");
  await requireSubscriptions();

  let listed;
  if (sort === "mix") {
    // Best only widens what Top found, so Top alone will do when Best fails.
    const [top, best] = await Promise.all([
      redditTopPages(timeframe, CONFIG.redditMixTopPages),
      redditListing("/best").then((listing) => listing.posts, () => []),
    ]);
    listed = [...new Map(top.concat(best).map((p) => [p.name, p])).values()];
  } else {
    // Logged-in home listings cover subscriptions. Reddit now redirects combined
    // r/a+b+c listings to its home page instead of returning JSON.
    const path = subreddit ? `/r/${subreddit}/${sort}` : `/${sort}`;
    listed = (await redditListing(path, sort === "top" ? { t: timeframe } : {})).posts;
  }

  let posts = listed.filter((p) => !p.stickied && (nsfw || !p.over_18));
  if (sort === "top") posts.sort((a, b) => b.score - a.score);
  if (sort === "mix") posts = spreadAcrossSubreddits(posts);

  const perSub = new Map();
  const picked = [];
  for (const p of posts) {
    const n = perSub.get(p.subreddit) ?? 0;
    if (!subreddit && n >= CONFIG.maxPerSubreddit) continue;
    perSub.set(p.subreddit, n + 1);
    const commentsUrl = REDDIT + p.permalink;
    const image = redditImage(p);
    picked.push({
      source: "reddit",
      id: p.name,
      title: p.title,
      url: p.is_self ? commentsUrl : p.url,
      commentsUrl,
      score: p.score,
      comments: p.num_comments,
      created: p.created_utc,
      label: `r/${p.subreddit}`,
      image: image?.url ?? null,
      imageAspect: image?.aspect ?? null,
      nsfw: Boolean(p.over_18),
      ...redditMedia(p),
    });
    if (picked.length >= limit) break;
  }
  return picked;
}

// YouTube only shows ages like "3 hours ago" or "3h ago", rounded down. Returns the latest
// time (epoch seconds) the video could have been published, or null when there's no age.
const AGE_UNITS = { s: 1, m: 60, h: 3600, d: 86400, w: 604800, mo: 2592000, y: 31536000 };
const AGE_NAMES = { second: "s", sec: "s", minute: "m", min: "m", hour: "h", hr: "h", day: "d",
  week: "w", wk: "w", month: "mo", year: "y", yr: "y" };
export function youTubePublishedAt(published, now = Date.now() / 1000) {
  const match = /^(?:Streamed |Premiered )?(\d+)\s?(second|sec|minute|min|hour|hr|day|week|wk|month|year|yr|mo|[smhdwy])s? ago$/i
    .exec((published ?? "").replace(/\u00a0/g, " "));
  if (!match) return null;
  const unit = match[2].toLowerCase();
  return now - Number(match[1]) * AGE_UNITS[AGE_NAMES[unit] ?? unit];
}

// YouTube exposes its feeds in page data, not a supported public session API.
// Parse JSON only: never execute scripts from the fetched page.
export function parseYouTubeFeed(html, limit = CONFIG.totalItems) {
  return parseYouTubePage(html, limit).posts;
}

// Read the action from the video's menu, where it is distinct from other feedback such as
// "Don't recommend channel". The web feed uses both renderers and newer menu sheets.
function youTubeNotInterestedToken(menu, text) {
  function tokenIn(command) {
    const token = command?.feedbackEndpoint?.feedbackToken ?? command?.feedbackCommand?.feedbackToken;
    if (typeof token === "string" && token.length) return token;
    for (const child of command?.commandExecutorCommand?.commands ?? []) {
      const token = tokenIn(child);
      if (token) return token;
    }
  }
  function visit(node) {
    if (!node || typeof node !== "object") return;
    const item = node.menuServiceItemRenderer ?? node.listItemViewModel;
    if (item) {
      const icon = item.icon?.iconType ?? item.leadingImage?.sources?.[0]?.clientResource?.imageName;
      const label = text(item.text ?? item.title).trim().replace(/\s+/g, " ").toLowerCase();
      if (icon === "NOT_INTERESTED" || label === "not interested") {
        return tokenIn(item.serviceEndpoint ?? item.rendererContext?.commandContext?.onTap?.innertubeCommand
          ?? item.onTap?.innertubeCommand);
      }
      return;
    }
    for (const child of Object.values(node)) {
      const token = visit(child);
      if (token) return token;
    }
  }
  return visit(menu);
}

// The selected tab of a signed-in YouTube page.
function youTubePageContent(html) {
  if (/"LOGGED_IN"\s*:\s*false/.test(html)) throw new NotLoggedInError("YouTube session is logged out");
  const assignment = /(?:var\s+ytInitialData|window\["ytInitialData"\]|ytInitialData)\s*=\s*/g;
  let data;
  for (const match of html.matchAll(assignment)) {
    const start = match.index + match[0].length;
    if (html[start] !== "{") continue;
    let depth = 0, quoted = false, escaped = false;
    for (let i = start; i < html.length; i++) {
      const c = html[i];
      if (quoted) {
        if (escaped) escaped = false;
        else if (c === "\\") escaped = true;
        else if (c === '"') quoted = false;
      } else if (c === '"') quoted = true;
      else if (c === "{") depth++;
      else if (c === "}" && --depth === 0) {
        try { data = JSON.parse(html.slice(start, i + 1)); } catch { /* Try next assignment. */ }
        break;
      }
    }
    if (data) break;
  }
  if (!data) throw new Error("YouTube page data unavailable. Open YouTube, finish any consent prompts, then refresh.");
  if (data.responseContext?.mainAppWebResponseContext?.loggedOut) {
    throw new NotLoggedInError("YouTube session is logged out");
  }
  const tabs = data.contents?.twoColumnBrowseResultsRenderer?.tabs;
  const selected = tabs?.find((tab) => tab.tabRenderer?.selected)?.tabRenderer;
  if (!data.contents) throw new Error("YouTube feed unavailable. Check login and consent on YouTube.");
  return selected?.content ?? data.contents;
}

function parseYouTubePage(html, limit, notInterestedTokens) {
  return youTubeVideos(youTubePageContent(html), limit, [], notInterestedTokens);
}

// The uploads feed is bounded. Only the channel directory can establish absence.
export async function fetchYouTubeChannels() {
  const html = await fetchYouTubePage("/feed/channels");
  let page = youTubePageContent(html);
  const ids = new Set();
  const seen = new Set();
  for (;;) {
    let token;
    let rows = 0;
    function visit(node) {
      if (!node || typeof node !== "object") return;
      const row = node.channelRenderer ?? node.gridChannelRenderer;
      if (row || node.lockupViewModel) {
        const id = row?.channelId ?? node.lockupViewModel?.contentId;
        if (!/^UC[\w-]{22}$/.test(id)) throw new Error("Unknown YouTube channel row");
        ids.add(id);
        rows++;
        return;
      }
      if (node.continuationItemRenderer) {
        token = node.continuationItemRenderer.continuationEndpoint?.continuationCommand?.token;
        if (!token || seen.has(token)) throw new Error("Invalid YouTube channel continuation");
        return;
      }
      for (const child of Object.values(node)) visit(child);
    }
    visit(page);
    if (!rows) throw new Error("YouTube channel list unavailable");
    if (!token) return [...ids];
    seen.add(token);
    page = await fetchYouTubeContinuation(html, token);
  }
}

// Collects up to `limit` videos under `root`, after the `posts` already collected.
function youTubeVideos(root, limit, posts = [], notInterestedTokens) {
  const text = (value) => value?.simpleText ?? value?.runs?.map((r) => r.text).join("") ?? value?.content ?? "";
  // Lockups list views and age as unlabeled parts, e.g. "12K views", "3 days ago";
  // live streams show "693 watching" instead of an age.
  const lockupAge = (metadata) => {
    const parts = metadata?.metadata?.contentMetadataViewModel?.metadataRows
      ?.flatMap((row) => row.metadataParts ?? []).map((part) => text(part.text)) ?? [];
    if (parts.some((part) => /\bwatching\b/i.test(part))) return "Live";
    return parts.find((part) => /\bago$|^(Streamed|Premiered|Scheduled for)\b/i.test(part)) ?? "";
  };
  // The channel a video is from: the first channel link in its renderer, on its name or avatar.
  const channelIdIn = (node) => {
    if (!node || typeof node !== "object") return null;
    const id = node.browseEndpoint?.browseId;
    if (typeof id === "string" && /^UC[\w-]{22}$/.test(id)) return id;
    for (const value of Object.values(node)) {
      const found = channelIdIn(value);
      if (found) return found;
    }
    return null;
  };
  const ids = new Set(posts.map((post) => post.videoId));
  const added = [];
  let continuation = null;
  function visit(node) {
    if (!node || typeof node !== "object" || posts.length + added.length >= limit) return;
    // Ranked carousels ("Most relevant"), Shorts, and other rich shelves are
    // supplemental sections, not the feed's own list of videos.
    if (node.richSectionRenderer || node.richShelfRenderer || node.reelShelfRenderer
      || node.horizontalListRenderer) return;
    // In-feed ads can wrap ordinary video renderers for channels the user doesn't follow.
    if (node.adSlotRenderer || node.inFeedAdLayoutRenderer || node.promotedVideoRenderer
      || node.adSlotMetadata || node.feedAdMetadataViewModel) return;
    const section = node.shelfRenderer ?? node.itemSectionRenderer;
    if (section) {
      const heading = text(section.title) || text(section.header?.itemSectionHeaderRenderer?.title);
      if (/most relev[ae]nt|recommended|for you/i.test(heading)) return;
    }
    // The list's last item loads the next page when scrolled to. Playlists wrap the
    // command in a commandExecutorCommand with others.
    const endpoint = node.continuationItemRenderer?.continuationEndpoint;
    const token = endpoint?.continuationCommand?.token
      ?? endpoint?.commandExecutorCommand?.commands?.find((c) => c.continuationCommand)?.continuationCommand?.token;
    if (typeof token === "string") continuation ??= token;
    const video = node.videoRenderer ?? node.gridVideoRenderer;
    const lockup = node.lockupViewModel;
    const id = video?.videoId ?? (lockup?.contentType === "LOCKUP_CONTENT_TYPE_VIDEO" ? lockup.contentId : null);
    if (typeof id === "string" && /^[\w-]{11}$/.test(id) && !ids.has(id)) {
      const metadata = lockup?.metadata?.lockupMetadataViewModel;
      const title = text(video?.title ?? metadata?.title);
      if (title) {
        ids.add(id);
        const url = `${YOUTUBE}/watch?v=${id}`;
        added.push({
          source: "youtube", id: `yt_${id}`, videoId: id, title, url, commentsUrl: url,
          label: text(video?.ownerText ?? video?.shortBylineText ?? video?.longBylineText)
            || text(metadata?.metadata?.contentMetadataViewModel?.metadataRows?.[0]?.metadataParts?.[0]?.text)
            || "YouTube",
          published: text(video?.publishedTimeText) || lockupAge(metadata) || "",
          image: `https://i.ytimg.com/vi/${id}/maxresdefault.jpg`,
        });
        const channelId = channelIdIn(video ?? lockup);
        if (channelId) added[added.length - 1].channelId = channelId;
        if (notInterestedTokens) {
          const token = youTubeNotInterestedToken(video?.menu ?? metadata?.menuButton, text);
          if (token) notInterestedTokens[`yt_${id}`] = token;
        }
      }
    }
    for (const value of Object.values(node)) visit(value);
  }
  visit(root);
  const now = Date.now() / 1000;
  for (const post of added) post.publishedAt = youTubePublishedAt(post.published, now);
  return { posts: posts.concat(added), continuation: posts.length + added.length < limit ? continuation : null };
}

// The page behind each feed: subscription uploads, or the recommendations on YouTube's Home.
const YOUTUBE_FEEDS = new Map([["subscriptions", "/feed/subscriptions"], ["home", "/"]]);
// Most pages of subscriptions to load past the first; each holds a few dozen videos.
const YOUTUBE_MORE_PAGES = 4;

// A setting from the page's ytcfg, e.g. "INNERTUBE_CLIENT_VERSION".
function youTubeSetting(html, name) {
  return new RegExp(`"${name}"\\s*:\\s*"?([\\w.%=-]+)`).exec(html)?.[1] ?? null;
}

// The next page of the feed, the way YouTube's site loads it on scrolling to the end.
async function fetchYouTubeContinuation(html, token) {
  const version = youTubeSetting(html, "INNERTUBE_CLIENT_VERSION") ?? "2.20261101.00.00";
  const visitor = youTubeSetting(html, "VISITOR_DATA");
  const headers = {
    "Content-Type": "application/json",
    "X-Origin": YOUTUBE,
    "X-YouTube-Bootstrap-Logged-In": "1",
    "X-Goog-AuthUser": youTubeSetting(html, "SESSION_INDEX") ?? "0",
    "X-YouTube-Client-Name": "1",
    "X-YouTube-Client-Version": version,
  };
  const pageId = youTubeSetting(html, "DELEGATED_SESSION_ID");
  if (pageId) headers["X-Goog-PageId"] = pageId;
  if (visitor) headers["X-Goog-Visitor-Id"] = visitor;
  const response = await fetch(`${YOUTUBE}/youtubei/v1/browse?prettyPrint=false`, {
    method: "POST", credentials: "include", headers,
    userSession: youTubeSetting(html, "USER_SESSION_ID"),
    body: JSON.stringify({
      context: { client: { clientName: "WEB", clientVersion: version, hl: "en", ...(visitor ? { visitorData: visitor } : {}) } },
      continuation: token,
    }),
  });
  if (!response.ok) throw new Error(`YouTube HTTP ${response.status}`);
  const data = JSON.parse(await response.text());
  const actions = data.onResponseReceivedActions ?? data.onResponseReceivedEndpoints;
  if (data.responseContext?.mainAppWebResponseContext?.loggedOut ||
      !actions?.some(action => action.appendContinuationItemsAction || action.reloadContinuationItemsCommand)) {
    throw new Error("YouTube continuation unavailable");
  }
  return actions.flatMap((action) =>
    action.appendContinuationItemsAction?.continuationItems
      ?? action.reloadContinuationItemsCommand?.continuationItems ?? []);
}

// A YouTube page's HTML, as the signed-in account sees it.
async function fetchYouTubePage(path) {
  const response = await fetch(`${YOUTUBE}${path}`, { credentials: "include" });
  if (response.status === 401 || response.status === 403) throw new NotLoggedInError("YouTube login required");
  if (!response.ok) throw new Error(`YouTube HTTP ${response.status}`);
  if (response.url && new URL(response.url).hostname !== "www.youtube.com") {
    throw new Error("Open YouTube and finish login or consent, then refresh.");
  }
  return response.text();
}

export async function fetchYouTube(limit, { feed = "subscriptions", onPartial, notInterestedTokens } = {}) {
  const path = YOUTUBE_FEEDS.get(feed);
  if (!path) throw new Error("Invalid YouTube feed");
  const html = await fetchYouTubePage(path);
  let page = parseYouTubePage(html, limit, feed === "home" ? notInterestedTokens : undefined);
  // The first page holds only the latest few dozen uploads. Load on to the limit, or
  // anything uploaded since the last refresh past the first page would never show.
  // Home's recommendations go on endlessly, and only the top matters there.
  for (let more = 0; feed === "subscriptions" && page.continuation && more < YOUTUBE_MORE_PAGES; more++) {
    let items;
    try { items = await fetchYouTubeContinuation(html, page.continuation); } catch { onPartial?.(); break; }
    page = youTubeVideos(items, limit, page.posts);
  }
  return page.posts;
}
