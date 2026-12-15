// Royal Saved's page: sign in with Apple, show the saved posts, play videos, unsave.
// Storage, sign-in and sync are in site.mjs; posts render as in iOS Saved.
import { createSite, describeCloudKitError, CloudKitError, takeCallback } from "./site.mjs";
import { SYNC_SETTINGS_KEY } from "./shared/store.mjs";
import { homePosts, splitHome } from "./shared/home.mjs";
import { feedAddress } from "./shared/rss.mjs";
import { providers, problem, request } from "./shared/feeds.mjs";

const main = document.querySelector("main");
// Inside another site's frame, stay hidden, so nobody can trick clicks on Unsave
// or Sign out. (GitHub Pages can't send frame-ancestors.)
if (window.top !== window.self) throw new Error("Royal Saved won't run inside another page.");
main.hidden = false;

const $ = selector => document.querySelector(selector);
const notice = $("#notice");
function showNotice(text) { notice.textContent = text ?? ""; notice.hidden = !text; }

let site;
try {
  // Throws when the browser blocks site data for this page.
  localStorage.getItem(SYNC_SETTINGS_KEY);
  site = createSite({ storage: localStorage, pending: sessionStorage, locks: navigator.locks });
} catch {
  showNotice("Royal needs this browser to allow site data (cookies and storage) for royal.tinyk.ing.");
  throw new Error("Storage unavailable.");
}

// --- Formatting, as in iOS PostRow. ---
const AGE_UNITS = [[31536000, "y"], [2592000, "mo"], [604800, "w"], [86400, "d"], [3600, "h"], [60, "m"]];
function age(seconds) {
  for (const [unit, suffix] of AGE_UNITS) if (seconds >= unit) return `${Math.floor(seconds / unit)}${suffix}`;
  return "now";
}
const since = epochSeconds => age(Math.max(0, Date.now() / 1000 - epochSeconds));
function published(post) {
  if (!post.published) return null;
  if (post.publishedAt == null) return post.published;
  return (/^(Streamed|Premiered) /.exec(post.published)?.[0] ?? "") + since(post.publishedAt);
}
const compact = new Intl.NumberFormat(undefined, { notation: "compact", maximumFractionDigits: 1 });
const count = (value, noun) => `${compact.format(value)} ${noun}${value === 1 ? "" : "s"}`;
const savedDate = new Intl.DateTimeFormat(undefined, { month: "short", day: "numeric", year: "numeric" });
const when = ms => new Date(ms).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" });

// Titles and labels come from Reddit and YouTube users, so everything is built as
// DOM nodes with textContent; nothing is ever parsed as HTML.
function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
}
function link(href, label, className) {
  const a = element("a", className, label);
  a.href = href; a.target = "_blank"; a.rel = "noopener noreferrer";
  return a;
}
function image(src) {
  const img = element("img");
  img.src = src; img.alt = ""; img.loading = "lazy"; img.decoding = "async"; img.referrerPolicy = "no-referrer";
  return img;
}
function heart() {
  const ns = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(ns, "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("aria-hidden", "true");
  const path = document.createElementNS(ns, "path");
  path.setAttribute("fill", "currentColor");
  path.setAttribute("d", "M12 21s-7.5-4.6-9.6-9.3C.9 8.2 3 4.5 6.7 4.5c2.1 0 3.6 1.1 5.3 3 1.7-1.9 3.2-3 5.3-3 3.7 0 5.8 3.7 4.3 7.2C19.5 16.4 12 21 12 21z");
  svg.append(path);
  return svg;
}

const SOURCE_NAMES = { reddit: "Reddit", hn: "Hacker News", rss: "RSS", youtube: "YouTube" };
const SOURCE_MARKS = { reddit: "r", hn: "Y", rss: "", youtube: "" };
// YouTube thumbnails, sharpest first: 1280×720, then 640×480, then 480×360, which
// every video has. A size a video lacks comes back as a 404 or a 120×90 gray stand-in.
const YOUTUBE_SIZES = ["maxresdefault", "sddefault", "hqdefault"];
const thumbnails = post => (post.videoId
  ? YOUTUBE_SIZES.map(size => `https://i.ytimg.com/vi/${encodeURIComponent(post.videoId)}/${size}.jpg`)
  : post.image ? [post.image] : []);

// --- Player, docked under the header. ---
const player = $("#player");
const header = $("header");
new ResizeObserver(() => document.documentElement.style.setProperty("--header-height", `${header.offsetHeight}px`)).observe(header);
new ResizeObserver(() => document.documentElement.style.setProperty("--player-height", `${player.offsetHeight}px`)).observe(player);
let playingID = null;
function play(post) {
  playingID = post.id;
  player.querySelector("iframe").src = `https://www.youtube.com/embed/${encodeURIComponent(post.videoId)}?autoplay=1&rel=0`;
  $("#player-title").textContent = post.title;
  $("#player-label").textContent = post.label;
  $("#player-open").href = post.url;
  player.hidden = false;
  render();
  window.scrollTo({ top: 0, behavior: "smooth" });
}
$("#player-close").addEventListener("click", () => {
  playingID = null;
  player.hidden = true;
  player.querySelector("iframe").src = "about:blank";
  render();
});
function playsHere(anchor, post) {
  if (!post.videoId) return;
  anchor.addEventListener("click", event => {
    if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    play(post);
  });
}

const revealedNSFW = new Set();
function blursNSFW(anchor, post) {
  if (!post.nsfw || revealedNSFW.has(post.id)) return;
  anchor.classList.add("nsfw");
  anchor.title = "Click to show";
  anchor.addEventListener("click", event => {
    if (!anchor.classList.contains("nsfw")) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    revealedNSFW.add(post.id);
    anchor.classList.remove("nsfw");
    anchor.removeAttribute("title");
  });
}

// Posts are cards with a large image above the text. While a video plays, they turn
// into rows with a small thumbnail, so more of the list fits beside the player.
function renderPost(post, saved) {
  const href = post.url;
  const card = playingID === null && (feed === "home" || layout === "cards");
  const item = element("li", `post ${card ? "card" : "row"}${post.videoId ? " video" : ""}`);
  item.dataset.postId = post.id;
  item.classList.toggle("playing", post.id === playingID);
  const body = element("div", "details");
  const title = link(href, post.title, "title");
  playsHere(title, post);
  body.append(title);

  const meta = element("span", "meta");
  const mark = element("span", `source-icon ${post.source}`, SOURCE_MARKS[post.source]);
  mark.title = SOURCE_NAMES[post.source];
  mark.setAttribute("aria-hidden", "true");
  meta.append(mark);
  const text = element("span");
  text.append([post.recommended && "✦ Recommended", post.label || SOURCE_NAMES[post.source], post.score != null && count(post.score, "pt"),
    post.created != null ? since(post.created) : published(post), post.nsfw && "NSFW"].filter(Boolean).join(" · "));
  const other = post.commentsUrl !== post.url;
  if (post.comments != null) {
    text.append(" · ", other ? link(post.commentsUrl, count(post.comments, "comment")) : count(post.comments, "comment"));
  }
  if (feed === "saved" && Number.isFinite(Date.parse(post.savedAt))) {
    const date = new Date(post.savedAt);
    const stamp = element("time", null, "Saved " + savedDate.format(date));
    stamp.dateTime = post.savedAt;
    stamp.title = when(date);
    text.append(" · ", stamp);
  }
  meta.append(text);
  body.append(meta);
  item.append(body);

  const [src, ...fallbacks] = thumbnails(post);
  if (src) {
    const anchor = link(href, null, card ? "media" : "thumb");
    anchor.tabIndex = -1;
    anchor.setAttribute("aria-hidden", "true");
    const img = image(src);
    // A dead image (an old Reddit preview link, say) leaves the post as text.
    const next = () => {
      if (fallbacks.length) img.src = fallbacks.shift();
      else anchor.remove();
    };
    img.addEventListener("error", next);
    if (post.videoId) img.addEventListener("load", () => { if (img.naturalWidth <= 120) next(); });
    if (card && !post.videoId && post.imageAspect) {
      // Very tall or wide images are shown whole, on a blurred copy that fills the card.
      const aspect = Math.min(Math.max(post.imageAspect, 0.8), 2);
      anchor.style.setProperty("--aspect", String(aspect));
      if (Math.abs(aspect - post.imageAspect) > 0.01) {
        img.classList.add("fit");
        const backdrop = image(src);
        backdrop.classList.add("backdrop");
        anchor.append(backdrop);
      }
    } else if (card && post.videoId) anchor.style.setProperty("--aspect", "16 / 9");
    anchor.append(img);
    blursNSFW(anchor, post);
    playsHere(anchor, post);
    if (card) item.prepend(anchor);
    else item.append(anchor);
  }

  const save = element("button", "save");
  save.append(heart());
  save.setAttribute("aria-pressed", String(saved));
  save.title = saved ? "Unsave" : "Save";
  save.setAttribute("aria-label", `${save.title} ${post.title}`);
  save.addEventListener("click", () => changeSaved(post, !saved, save));
  item.append(save);
  return item;
}

// --- State and rendering ---
let current = null; // the last view from site.mjs
let lastMessage = null;

// Feed contents stay in the tab. Subscriptions and shown IDs sync to iCloud.
let companion = {}, feed = "saved", lists = {}, home = null, warnings = [];
let refreshing = false, session = 0;
const tabs = $("#feeds");
const refresh = $("#refresh");
const list = $("#saved-list");

tabs.addEventListener("click", event => {
  const tab = event.target.dataset.feed;
  if (!tab) return;
  feed = tab;
  render();
  window.scrollTo(0, 0);
  if (tab === "home" && rssNeedsRefresh) refreshHome();
  else if (tab === "home" && home?.unrecorded) recordHome();
});

async function recordHome() {
  const generation = session;
  const shown = home;
  shown.unrecorded = false;
  try {
    const view = await site.noteHome(shown, current.sync.account);
    if (generation === session) apply(view, { message: lastMessage });
  } catch {
    shown.unrecorded = true;
    if (generation === session) showNotice("Couldn't save Home history. Check browser storage and try again.");
  }
}

const dialog = $("#preferences");
const feedURL = $("#feed-url");
const rssStatus = $("#rss-status");
const rssResults = new Map();
let rssNeedsRefresh = false;

$("#settings").onclick = () => {
  rssStatus.textContent = "";
  renderSettings();
  dialog.showModal();
};
$("#done").onclick = () => dialog.close();
dialog.onclose = () => {
  if (rssNeedsRefresh && feed === "home") refreshHome();
};

function renderSettings() {
  const feeds = current.rss?.feeds ?? [];
  $("#rss-help").textContent = current.unsupportedRSS ? "Update Royal to edit this feed list."
    : !current.rss || current.rss.additionsOnly ? "Open the updated iPhone app with iCloud sync on to bring over your existing feeds."
    : !companion.rss ? "Feeds sync with iPhone. Install or update Royal Companion to read them in Home."
    : "Feeds sync with iPhone. Refresh Home, then approve new sites in Royal Companion.";
  $("#add-feed").hidden = current.unsupportedRSS;
  const rows = feeds.map(({ url, title }) => {
    const result = rssResults.get(url);
    const name = result?.title || title || new URL(url).hostname;
    const row = element("li");
    const details = element("div");
    details.append(element("strong", null, name), element("small", null, url));
    if (result?.error) details.append(element("small", "rss-error", result.error === "permission"
      ? "Approve access in Royal Companion" : "Couldn’t read this feed. Check the feed URL."));
    const remove = element("button", "secondary", "Remove");
    remove.setAttribute("aria-label", "Remove " + name);
    remove.disabled = current.unsupportedRSS;
    remove.onclick = () => editFeed(url, true);
    row.append(details, remove);
    return row;
  });
  $("#subscriptions").replaceChildren(...(rows.length ? rows : [element("li", "hint", "No feeds yet.")]));
}

$("#add-feed").onsubmit = event => {
  event.preventDefault();
  const url = feedAddress(feedURL.value);
  if (!url) { rssStatus.textContent = "Enter a valid HTTPS feed address."; return; }
  if (current.rss?.feeds.some(feed => feedAddress(feed.url) === url)) {
    rssStatus.textContent = "This feed is already on your list.";
    return;
  }
  editFeed(url, false);
};

async function editFeed(url, remove) {
  const generation = session;
  try {
    const next = await site.editFeed(url, remove, current.sync.account);
    if (generation !== session) return;
    apply(next);
    if (generation !== session || next.unsupportedRSS) return;
    if (!remove) feedURL.value = "";
    rssStatus.textContent = remove ? "Feed removed." : "Feed added.";
    rssNeedsRefresh = true;
    if (!dialog.open && feed === "home") refreshHome();
  } catch {
    rssStatus.textContent = "Couldn’t save this change. Check browser storage and try again.";
  }
}

function readingPosition() {
  if (window.scrollY <= 2) return null;
  const top = (player.hidden ? header : player).getBoundingClientRect().bottom;
  const row = [...list.children].find(node => node.dataset.postId && node.getBoundingClientRect().bottom > top);
  return row && { id: row.dataset.postId, y: row.getBoundingClientRect().top };
}

async function refreshHome(initial = false) {
  if (refreshing || feed !== "home") return;
  const generation = session;
  refreshing = true;
  render();
  try {
    // Start regular sources immediately. Give the phone's latest setting and
    // seen history time to arrive before requesting personalized suggestions.
    const load = async key => [key, await request(key)];
    const regular = Promise.all(["reddit", "youtube"].map(load));
    if (!initial) await Promise.race([syncNow(), new Promise(resolve => setTimeout(resolve, 4000))]);
    if (generation !== session) return;
    const recommendations = current.recommendations && companion.recommendations;
    const extras = recommendations ? Promise.all(["redditHome", "youtubeHome"].map(load)) : [];
    const urls = (current.rss?.feeds ?? []).map(item => item.url);
    const rss = companion.rss ? request("rss", undefined, urls) : null;
    rssNeedsRefresh = false;
    const updates = [...await regular, ...await extras];
    const resultRSS = await rss;
    if (generation !== session) return;
    warnings = [];
    delete lists.rss;
    rssResults.clear();
    if (urls.length && !companion.rss) warnings.push("Update Royal Companion to load RSS feeds.");
    if (resultRSS?.results) {
      const activeURLs = new Set(current.rss?.feeds.map(item => item.url));
      const articles = [];
      resultRSS.results.forEach((result, index) => {
        if (!activeURLs.has(urls[index])) return;
        rssResults.set(urls[index], { title: result.title, error: result.error });
        if (result.posts) articles.push(...result.posts);
      });
      if (resultRSS.results.some(result => result.error === "permission")) {
        warnings.push(problem("rss", "permission"));
      }
      if (resultRSS.results.some(result => result.error === "failed")) warnings.push("Check Settings for RSS feeds that failed to load.");
      const unique = new Map(articles.map(post => [post.id, post]));
      lists.rss = [...unique.values()].sort((a, b) => b.created - a.created).slice(0, 100);
    } else if (rss && urls.length) warnings.push("Couldn’t load RSS. Check Royal Companion and refresh.");
    if (current.recommendations && !companion.recommendations) {
      warnings.push("Update Royal Companion to include recommendations from your iPhone settings.");
    }
    if (!recommendations) {
      delete lists.redditHome;
      delete lists.youtubeHome;
    }
    for (const [key, result] of updates) {
      const source = key.replace(/Home$/, "");
      if (result.error || result.partial) {
        const issue = problem(source, result.error ?? "partial");
        warnings.push(key.endsWith("Home") && result.error === "failed"
          ? `${providers[source].name} recommendations couldn’t load.` : issue);
      }
      if (result.posts) lists[key] = result.posts;
      else if (["permission", "login", "offline"].includes(result.error)) delete lists[key];
    }
    const posts = homePosts(lists, recommendations);
    const hadRows = Boolean(home?.rows.length);
    const active = feed === "home";
    const anchor = active && readingPosition();
    const atTop = active && window.scrollY <= 2;
    const loaded = updates.some(([, result]) => result.posts) || Boolean(lists.rss?.length);
    // A restored feed has no in-memory provider lists to fall back on.
    // Keep it through a transient outage, but respect revoked access.
    if (!loaded && updates.every(([, result]) => ["failed", "timeout", "offline"].includes(result.error))
        && !resultRSS?.results?.some(result => result.error === "permission")) return;
    if (!posts.length) {
      home = null;
      await site.noteHome(null, current.sync.account);
      if (generation !== session) return;
    } else if (loaded) {
      home = splitHome(posts, lists.youtube ?? [], current.seen, home?.history);
    } else if (home) {
      const remaining = new Set(posts.map(post => post.id));
      const count = home.rows.slice(0, home.newCount).filter(post => remaining.has(post.id)).length;
      home.rows = home.rows.filter(post => remaining.has(post.id));
      home.newCount = count;
      if (!count || count === home.rows.length) home.divider = null;
    }
    rendered = {};
    render();
    const divider = list.querySelector(".divider");
    if (loaded && atTop && hadRows && divider) divider.scrollIntoView({ block: "start" });
    else if (anchor) {
      const row = [...list.children].find(node => node.dataset.postId === anchor.id);
      if (row) window.scrollBy(0, row.getBoundingClientRect().top - anchor.y);
    }
    if (home && loaded) {
      home.unrecorded = true;
      if (active) await recordHome();
    }
  } catch {
    if (generation === session) lastMessage = "Couldn’t finish refreshing Home. Check browser storage and try again.";
  } finally {
    if (generation === session) {
      refreshing = false;
      render();
      if (rssNeedsRefresh && !dialog.open && feed === "home") refreshHome();
    }
  }
}
refresh.addEventListener("click", () => refreshHome());

const viewKey = "royal.saved.layout";
let layout = localStorage.getItem(viewKey) === "list" ? "list" : "cards";
$("#layout").onclick = event => {
  const button = event.target.closest("button");
  if (!button) return;
  layout = button.dataset.view;
  try { localStorage.setItem(viewKey, layout); } catch { /* Still switch for this visit. */ }
  render();
};

// Size each card independently so short text posts can stack beside tall images.
// The desktop grid uses 8px tracks, including two tracks of space below each card.
const cardSizes = new ResizeObserver(entries => {
  for (const { target, contentRect } of entries) {
    target.style.setProperty("--tracks", String(Math.ceil(contentRect.height / 8) + 2));
  }
});

let rendered = {};
function showFeed(saved) {
  const browsing = feed === "home";
  tabs.hidden = !companion.connected || !current.signedIn || !current.sync.enabled;
  for (const button of tabs.children) button.setAttribute("aria-pressed", String(button.dataset.feed === feed));
  refresh.hidden = !browsing;
  refresh.disabled = refreshing;
  refresh.textContent = refreshing ? "Refreshing…" : "Refresh";
  const library = !browsing && current.sync.enabled;
  $("#library-bar").hidden = !library;
  $("#total").textContent = saved.length.toLocaleString();
  $("#layout").hidden = !saved.length || playingID !== null;
  for (const button of $("#layout").children) button.setAttribute("aria-pressed", String(button.dataset.view === layout));
  main.classList.toggle("library", library && playingID === null);
  list.classList.toggle("grid", library && layout === "cards" && playingID === null);
  let status = library && !saved.length ? "Nothing saved yet. Save a post with ♥ in Royal on iPhone to see it here." : "";
  if (browsing) {
    status = refreshing ? "Refreshing Home…" : home
      ? `${home.newCount} new · ${home.rows.length} posts · ${when(home.history.time)}`
      : "Refresh to load Home from this Chrome profile.";
  }
  const warning = $("#feed-problem");
  warning.hidden = !browsing || !warnings.length;
  warning.textContent = [...new Set(warnings)].join(" ");
  $("#saved-status").textContent = status;

  // A CloudKit pass must not rebuild the rows under the reader.
  const savedKey = JSON.stringify(saved);
  if (rendered.layout === layout && rendered.feed === feed && rendered.home === home && rendered.savedKey === savedKey
    && rendered.playingID === playingID) return;
  rendered = { layout, feed, home, savedKey, playingID };
  const ids = new Set(saved.map(post => post.id));
  const posts = browsing ? home?.rows ?? [] : saved;
  const rows = posts.map(post => renderPost(post, ids.has(post.id)));
  if (browsing && home?.divider) {
    const divider = element("li", "divider");
    const above = element("button", "secondary", `↑ ${home.newCount} new`);
    above.addEventListener("click", () => window.scrollTo({ top: 0, behavior: "smooth" }));
    divider.append(above, `Previous refresh · ${when(home.divider)}`);
    rows.splice(home.newCount, 0, divider);
  }
  cardSizes.disconnect();
  list.replaceChildren(...rows);
  if (list.classList.contains("grid")) {
    for (const row of rows) cardSizes.observe(row);
  }
}

function render() {
  if (!current) return;
  const signedIn = current.signedIn;
  const synced = current.sync?.enabled;
  const firstVisit = !(synced || signedIn);
  $("#reauth").hidden = !synced || signedIn;
  $("#companion-hint").hidden = Boolean(companion.connected);
  $("#auth-status").textContent = "";
  $("#intro").hidden = !firstVisit;
  $("#settings").hidden = !signedIn;
  $("#feed-settings").hidden = !synced;
  if (dialog.open) renderSettings();
  showFeed(current.saved);
  const status = $("#sync-status");
  if (!synced) status.textContent = "Not synced yet.";
  else {
    const last = current.sync.lastSync ? `Last synced ${when(current.sync.lastSync)}` : "Not synced yet";
    const pending = current.sync.pending ? `, ${current.sync.pending} change${current.sync.pending === 1 ? "" : "s"} pending` : "";
    status.textContent = `${last}${pending}.`;
  }
  showNotice(lastMessage ?? (synced && !signedIn ? "Your iCloud sign-in expired. Sign in again to see new saves; changes made here stay pending until then." : null));
}

function apply(result, { message } = {}) {
  if (current && (current.sync.account !== result.sync.account || (current.signedIn && !result.signedIn))) {
    session++;
    rssResults.clear();
    if (companion.rss) request("rss", undefined, []);
    rssNeedsRefresh = false;
    dialog.close();
    feedURL.value = "";
    lists = {};
    home = null;
    warnings = [];
    refreshing = false;
    feed = "saved";
    undoPost = null;
    $("#undo").hidden = true;
    revealedNSFW.clear();
    playingID = null;
    player.hidden = true;
    player.querySelector("iframe").src = "about:blank";
    $("#player-title").textContent = $("#player-label").textContent = "";
    $("#player-open").removeAttribute("href");
  }
  current = result;
  lastMessage = message !== undefined ? message : result.message ?? null;
  render();
}

let syncing = null, syncTimer, lastSyncAt = 0;
function syncNow() {
  clearTimeout(syncTimer);
  syncing ??= (async () => {
    try {
      const view = await site.view();
      if (!view.signedIn) { apply(view, { message: null }); return; }
      apply(await site.sync());
      lastSyncAt = Date.now();
    } finally { syncing = null; }
  })();
  return syncing;
}
function scheduleSync(delay = 1500) {
  clearTimeout(syncTimer);
  syncTimer = setTimeout(syncNow, delay);
}
site.onLocalChange = () => scheduleSync();

// Unsaving removes the post straight away, with Undo for a slip.
let undoPost = null;
async function changeSaved(post, saved, button) {
  button.disabled = true;
  const generation = session;
  try {
    apply(await site.setSaved(post, saved, current.sync.account), { message: null });
    if (generation !== session) return;
    undoPost = saved ? null : post;
    $("#undo").hidden = saved;
    if (!saved) $("#undo-text").textContent = `Unsaved “${post.title.length > 60 ? `${post.title.slice(0, 57)}…` : post.title}”.`;
  } catch {
    showNotice("Couldn't update Saved. Check browser storage and try again.");
  } finally { button.disabled = false; }
}
$("#dismiss").onclick = () => {
  undoPost = null;
  $("#undo").hidden = true;
};
$("#undo-button").addEventListener("click", event => {
  if (undoPost) changeSaved(undoPost, true, event.currentTarget);
});

async function onAccount(event) {
  const button = event.currentTarget;
  button.disabled = true;
  try {
    if (current?.signedIn) {
      const pending = current.sync?.pending ?? 0;
      if (pending && !confirm(`${pending} change${pending === 1 ? " hasn't" : "s haven't"} synced to iCloud yet and will be lost. Sign out anyway?`)) return;
      undoPost = null;
      $("#undo").hidden = true;
      apply(await site.signOut(), { message: "Signed out. Your saved posts are still in iCloud." });
      return;
    }
    $("#auth-status").textContent = "Opening Apple sign-in…";
    location.assign(await site.beginSignIn());
  } catch (error) {
    dialog.close();
    $("#auth-status").textContent = "";
    showNotice(error instanceof CloudKitError ? describeCloudKitError(error)
      : /token/i.test(error?.message ?? "") ? "Royal isn't set up yet: it needs its CloudKit web API token (site.mjs)."
        : "Couldn't start Apple sign-in. Check your connection and try again.");
  } finally { button.disabled = false; }
}
$("#reauth").addEventListener("click", onAccount);
$("#account").addEventListener("click", onAccount);
$("#sign-in").addEventListener("click", onAccount);

// Other Royal Saved tabs in this browser follow along.
addEventListener("storage", event => {
  if (event.key === null || event.key.startsWith("royal")) site.view().then(view => apply(view, { message: lastMessage }));
});
// Check for new saves when the page comes back into view, and every two minutes
// while it's showing.
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible" && Date.now() - lastSyncAt > 15000) syncNow();
});
setInterval(() => { if (document.visibilityState === "visible") syncNow(); }, 120000);

// Coming back from Apple's sign-in: take the token out of the address bar first.
const callback = takeCallback(location.href, { pending: sessionStorage });
if (callback) history.replaceState(null, "", callback.cleanURL);
apply(await site.view(), { message: null });
const handshake = request("status");
if (callback?.token) {
  $("#intro").hidden = true;
  $("#auth-status").textContent = "Signing in…";
  apply(await site.finishSignIn(callback.token));
  lastSyncAt = Date.now();
} else {
  await syncNow();
  if (callback?.refused) { lastMessage = "That sign-in didn't start on this page, so it was ignored. Sign in again."; render(); }
}

companion = await handshake;
if (companion.connected && current.signedIn && current.sync.enabled) {
  const generation = session;
  const cached = await site.cachedHome(current.sync.account);
  if (generation === session) {
    feed = "home";
    home = cached;
    render();
    if (!home && document.visibilityState === "visible") refreshHome(true);
  }
}
