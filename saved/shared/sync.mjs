// CloudKit sync of the saved posts: wire format, merging remote changes, and
// planning conditional writes. Pure functions over the library state; the caller
// supplies CloudKit requests. The wire format is documented in
// docs/sync-schema.md; iOS implements the same. Home preferences are read-only on the web.
//
// Local intentions are kept as dirty marks in state.sync.dirty, stored with the
// library, so they survive offline periods and page reloads and coalesce per
// item. Each mark records the state.sync.rev when it was made; a push clears it
// only if nothing changed the item again meanwhile.
//
// Conflict rules:
// - One record per post. The last accepted intention wins; a pending local
//   save/unsave is reapplied over a newer remote revision.
// - Unsaves are tombstones (isSaved 0), never deletions.
// - Imports (turning sync on with local data) never overwrite an existing remote
//   record or tombstone.
import { editSubscriptions, validSubscriptions } from "./rss.mjs";
import { normalizePost } from "./library.mjs";

export const SCHEMA_VERSION = 1;
export const SAVED_RECORD_TYPE = "RoyalSavedPost";
const PREFIX = "saved.";
export const savedRecordName = postID => `${PREFIX}${postID}`;

export function emptySync() {
  return { rssEnabled: true, homeEnabled: true, rev: 0, syncToken: null, zoneReady: false, tags: {}, dirty: { saved: {} }, lastSync: null };
}

// --- Marking local intentions -------------------------------------------------

function bump(state) {
  const rev = state.sync.rev + 1;
  return { rev, sync: { ...state.sync, rev, dirty: { ...state.sync.dirty, saved: { ...state.sync.dirty.saved } } } };
}

// Marks a saved post's change (`change` is { saved: postID }) for the next push.
export function markDirty(state, change) {
  if (!state.sync) return state;
  const { rev, sync } = bump(state);
  if (change.rss) {
    const edits = (sync.dirty.rss?.edits ?? []).filter(edit => edit.url !== change.rss.url);
    sync.dirty.rss = { rev, edits: [...edits, change.rss] };
  }
  if (change.seen) {
    const pending = sync.dirty.seen;
    const previous = pending ? pending.ids ?? state.seen.ids : [];
    sync.dirty.seen = { rev, ids: recentlyShown(previous, change.seen) };
  }
  if (change.saved) sync.dirty.saved[change.saved] = { rev, mode: "set" };
  return { ...state, sync };
}

// Turning sync on for an account: everything local is offered as an import.
export function startSync(localState) {
  const state = { ...structuredClone(localState), sync: emptySync() };
  const rev = 1;
  state.sync.rev = rev;
  for (const postID of Object.keys(state.saved)) state.sync.dirty.saved[postID] = { rev, mode: "import" };
  return state;
}

export function pendingCount(state) {
  const dirty = state.sync?.dirty;
  if (!dirty) return 0;
  return Object.keys(dirty.saved).length + Number(Boolean(dirty.seen)) + Number(Boolean(dirty.rss));
}

// --- Wire format ----------------------------------------------------------------

const str = value => ({ value, type: "STRING" });
const int = value => ({ value, type: "INT64" });
const ISO_DATE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,3})?Z$/;

// Older v1 clients require a decodable post even when isSaved is zero.
function tombstone(id) {
  return { id, source: "rss", title: "", url: "https://royal.invalid/", commentsUrl: "", label: "" };
}

function recordFor(state, recordName) {
  if (recordName === "rssFeeds") return { recordType: "RoyalAllSnapshot", fields: {
    snapshot: str(JSON.stringify(state.rss)), schemaVersion: int(SCHEMA_VERSION),
  } };
  if (recordName === "seen") return { recordType: "RoyalSeen", fields: {
    ids: str(JSON.stringify(state.seen.ids)), sources: str(JSON.stringify(state.seen.sources)),
    schemaVersion: int(SCHEMA_VERSION),
  } };
  const postID = recordName.slice(PREFIX.length);
  const entry = state.saved[postID];
  return { recordType: SAVED_RECORD_TYPE, fields: {
    postID: str(postID), post: str(JSON.stringify(entry.isSaved ? entry.post : tombstone(postID))), savedAt: str(entry.savedAt),
    isSaved: int(entry.isSaved ? 1 : 0), schemaVersion: int(SCHEMA_VERSION),
  } };
}

const field = (record, name) => record.fields?.[name]?.value;
const parse = value => { try { return JSON.parse(value); } catch { return undefined; } };

// Decodes a remote saved-post record; null when it's not one Royal Saved understands
// (including a newer schemaVersion, which is left untouched rather than misread).
export function decodeRecord(record) {
  if (!record || typeof record.recordName !== "string" || record.deleted) return null;
  if (!(field(record, "schemaVersion") <= SCHEMA_VERSION)) return null;
  if (record.recordType !== SAVED_RECORD_TYPE || !record.recordName.startsWith(PREFIX)) return null;
  const postID = field(record, "postID");
  const raw = parse(field(record, "post"));
  const post = normalizePost(raw);
  const savedAt = field(record, "savedAt");
  if (record.recordName !== savedRecordName(postID) || !post || post.id !== postID || !ISO_DATE.test(savedAt ?? "")) return null;
  const flag = field(record, "isSaved");
  if (![0, 1].includes(flag) || !Number.isFinite(Date.parse(savedAt))) return null;
  const entry = { savedAt: new Date(savedAt).toISOString(), isSaved: flag === 1 };
  if (entry.isSaved) entry.post = post;
  else {
    const stub = tombstone(postID);
    if (Object.keys(raw).length !== Object.keys(stub).length ||
        Object.keys(stub).some(key => raw[key] !== stub[key])) entry.needsCompaction = true;
  }
  return { postID, entry };
}

// --- Applying remote changes ------------------------------------------------------

const SEEN_LIMIT = 3000;

// A repeat appearance renews an ID even when it was near eviction.
function recentlyShown(history, shown) {
  const recent = new Set(shown);
  return [...history.filter(id => !recent.has(id)), ...recent].slice(-SEEN_LIMIT);
}

export function mergeSeen(remote = { ids: [], sources: [] }, local = { ids: [], sources: [] }, shown = []) {
  // Fill spare room with cached IDs. Only unsent appearances can displace
  // remote history, otherwise stale devices keep resurrecting evicted IDs.
  const cloud = new Set(remote.ids);
  const extra = [...new Set(local.ids)].filter(id => !cloud.has(id));
  const spare = Math.max(0, SEEN_LIMIT - cloud.size);
  const cached = spare ? extra.slice(-spare) : [];
  const ids = recentlyShown([...cloud, ...cached], shown);
  const sources = [...new Set([...remote.sources, ...local.sources].map(s => s === "hn" ? "rss" : s))]
    .filter(s => ["reddit", "rss", "youtube"].includes(s));
  const same = (a, b) => a.length === b.length && a.every((v, i) => v === b[i]);
  return same(remote.ids, ids) && same(remote.sources, sources) ? remote : { ids, sources };
}

const strings = list => Array.isArray(list) && list.every(item => typeof item === "string");

// Applies one page of records/changes.
// Posts with pending local intentions keep the local value (and take the remote
// change tag, so the push can succeed).
export function applyRemoteChanges(state, records) {
  const next = structuredClone(state);
  const { sync } = next;
  for (const record of records) {
    const name = record?.recordName;
    if (name === "rssFeeds") {
      if (record.deleted) {
        delete sync.tags.rssFeeds;
        delete sync.unsupportedRSS;
        if (!sync.dirty.rss) delete next.rss;
        continue;
      }
      const remote = parse(field(record, "snapshot"));
      if (record.recordType !== "RoyalAllSnapshot" || field(record, "schemaVersion") !== 1 || !validSubscriptions(remote)) {
        sync.unsupportedRSS = true;
        continue;
      }
      delete sync.unsupportedRSS;
      sync.tags.rssFeeds = record.recordChangeTag;
      next.rss = sync.dirty.rss ? editSubscriptions(remote, sync.dirty.rss.edits, next.rss.modified) : remote;
      continue;
    }
    if (name === "homePreferences") {
      if (record.deleted) delete next.recommendations;
      else if (record.recordType === "RoyalAllSnapshot" && field(record, "schemaVersion") === 1) {
        const value = parse(field(record, "snapshot"))?.includeRecommendations;
        if (typeof value === "boolean") next.recommendations = value;
      }
      continue;
    }
    if (name === "seen") {
      if (record.deleted) {
        delete sync.tags.seen;
        delete sync.unsupportedSeen;
        continue;
      }
      const ids = parse(field(record, "ids")), sources = parse(field(record, "sources"));
      if (record.recordType !== "RoyalSeen" || field(record, "schemaVersion") !== 1 || !strings(ids) || !strings(sources)) {
        sync.unsupportedSeen = true;
        continue;
      }
      delete sync.unsupportedSeen;
      sync.tags.seen = record.recordChangeTag;
      const pending = sync.dirty.seen;
      const cloud = new Set(ids);
      // Older pending writes only stored a revision.
      const shown = pending ? pending.ids ?? next.seen.ids.filter(id => !cloud.has(id)) : [];
      next.seen = mergeSeen({ ids, sources }, next.seen, shown);
      continue;
    }
    if (typeof name !== "string" || !name.startsWith(PREFIX)) continue;
    const postID = name.slice(PREFIX.length);
    if (record.deleted) {
      // Royal never deletes; another client did. Forget the revision, and drop a
      // clean local copy.
      delete sync.tags[name];
      if (!sync.dirty.saved[postID]) delete next.saved[postID];
      continue;
    }
    const decoded = decodeRecord(record);
    if (typeof record.recordChangeTag === "string") sync.tags[name] = record.recordChangeTag;
    // Never reuse a cleanup request with an unknown or newer revision.
    if (next.saved[postID]?.needsCompaction) delete next.saved[postID].needsCompaction;
    if (!decoded) continue;
    if (typeof record.recordChangeTag !== "string" || !record.recordChangeTag) delete decoded.entry.needsCompaction;
    const pending = sync.dirty.saved[decoded.postID];
    if (pending?.mode === "import") delete sync.dirty.saved[decoded.postID];
    if (!pending || pending.mode === "import") next.saved[decoded.postID] = decoded.entry;
  }
  return next;
}

// --- Pushing ----------------------------------------------------------------------

// The conditional writes for every pending intention: update when the record's
// revision is known, otherwise create (which fails with EXISTS if another client
// created it first).
export function planPush(state, compact = true) {
  const { dirty, tags } = state.sync;
  const items = Object.entries(dirty.saved).filter(([postID]) => state.saved[postID])
    .map(([postID, mark]) => ({ name: savedRecordName(postID), mark, postID }));
  if (dirty.rss && !state.sync.unsupportedRSS) items.push({ name: "rssFeeds", mark: dirty.rss });
  if (dirty.seen && !state.sync.unsupportedSeen) items.push({ name: "seen", mark: dirty.seen });
  if (compact) {
    let remaining = 25;
    for (const [postID, entry] of Object.entries(state.saved)) {
      const name = savedRecordName(postID);
      if (!entry.needsCompaction || entry.isSaved || dirty.saved[postID] || !tags[name]) continue;
      items.push({ name, postID });
      if (--remaining === 0) break;
    }
  }
  return items.map(({ name, mark, postID }) => ({
    postID, rev: mark?.rev, cleanup: !mark,
    operation: {
      operationType: tags[name] ? "update" : "create",
      record: { recordName: name, ...recordFor(state, name), ...(tags[name] ? { recordChangeTag: tags[name] } : {}) },
    },
  }));
}

// Applies the results of a push. Returns { state, retry, failed }: retry is true
// when a conflict means remote changes must be pulled before trying again;
// failed counts items that were refused for another reason and stay pending.
export function applyPushResults(state, plan, results) {
  const next = structuredClone(state);
  const { sync } = next;
  let retry = false, failed = 0;
  plan.forEach((item, i) => {
    const result = results[i] ?? {};
    const name = item.operation.record.recordName;
    const { postID } = item;
    const marks = postID ? sync.dirty.saved : sync.dirty;
    const key = postID ?? (name === "rssFeeds" ? "rss" : "seen");
    const mark = () => marks[key];
    const clear = () => { delete marks[key]; };
    if (!result.serverErrorCode && result.recordName === name && typeof result.recordChangeTag === "string") {
      sync.tags[name] = result.recordChangeTag;
      if (item.cleanup) delete next.saved[postID]?.needsCompaction;
      // Changed again while this push was in flight: keep it pending.
      else if (mark()?.rev === item.rev) clear();
    } else if (["CONFLICT", "EXISTS"].includes(result.serverErrorCode)) {
      // Another client wrote first. An import yields to it; anything else is
      // reapplied once the next pull brings the newer revision.
      if (item.cleanup) delete next.saved[postID]?.needsCompaction;
      else if (mark()?.mode === "import") clear();
      retry = true;
    } else failed++;
  });
  return { state: next, retry, failed };
}
