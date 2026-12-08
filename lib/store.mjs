// Riah To-Do — the one list, on disk.
//
// Every surface (tray sticky note, board page, MCP tools, Riah Code) reads and
// writes THIS file. There is no server in the middle: the tray must keep working
// when nothing else is running, so the file is the source of truth and each
// writer does a read-modify-atomic-write.
//
// The rules below are the ones Riah Code already enforced (12 items, 120 chars,
// no duplicates, completed items file themselves away after two hours). They are
// duplicated here on purpose — this file is now the definition, and Riah Code
// defers to it.

import { randomUUID } from "node:crypto";
import {
  closeSync, existsSync, mkdirSync, openSync, readFileSync, renameSync, rmSync, statSync, writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";

/**
 * A small "12-task" style daily cap was rejected outright — a hundred is the
 * number.
 *
 * These are not an opinion about how many things a person should have on today —
 * they are a backstop against a paste or a runaway agent turning the file into
 * something the note cannot draw. Set high enough that nobody meets them by
 * working normally.
 */
export const MAX_ITEMS = 100;
export const MAX_SUBTASKS = 100;
/**
 * How deep a thread may go. 0 is a top-level task, so this allows six levels.
 *
 * Deep nesting is a feature — sub-threads keep nesting because the widget can
 * be resized to make room for them.
 *
 * Not unlimited, because the note indents and something has to stop a paste or a
 * bad link producing a thread nobody can read. Six is past the point most people
 * ever go, and the note narrows its indent as it descends so the words keep their
 * room.
 */
export const MAX_DEPTH = 5;

/**
 * When a task is for. The someday lane exists for the project you cannot start
 * yet but refuse to forget.
 *
 * A task carries its section; subtasks inherit it from the task they hang off,
 * so a thread can never be split across two days.
 */
export const SECTIONS = ["today", "tomorrow", "future"];
export const SECTION_LABELS = {
  today: "Today",
  tomorrow: "Tomorrow",
  future: "Later",
};
const DEFAULT_SECTION = "today";
export const MAX_LABEL_LENGTH = 120;
export const COMPLETED_TTL_MS = 2 * 60 * 60 * 1000;

/**
 * Settings live beside the list. Defaults are what the app did before settings
 * existed, so an absent file changes nothing.
 *
 * fileAfterMinutes — how long a ticked item stays visible before it is filed.
 *   0 files it the moment it is ticked; null (or "never") leaves it on the list
 *   until it is cleared by hand.
 * vaultPath — a folder to leave a dated markdown trail in, e.g. an Obsidian
 *   vault. Empty means no trail; the JSON archive is always written either way.
 */
export const DEFAULT_SETTINGS = {
  fileAfterMinutes: 120,
  vaultPath: "",
  vaultSubfolder: "",
};

/** Local calendar day, not UTC — "today" means the owner's today. */
export function localDateKey(date = new Date()) {
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, "0");
  const day = String(date.getDate()).padStart(2, "0");
  return `${year}-${month}-${day}`;
}

/**
 * His day ends at 5 am, not midnight: he works late and is never up past five
 * (owner, 2026-12-08). Until then it is still "today"; at five Tomorrow becomes
 * Today. Mirrors $script:DayEndsAtHour in the tray.
 */
export const DAY_ENDS_AT_HOUR = (() => {
  const raw = Number.parseInt(process.env.RIAH_TODO_DAY_ENDS_AT ?? "", 10);
  return Number.isInteger(raw) && raw >= 0 && raw < 24 ? raw : 5;
})();

/** The list's day for a moment: the local date, with the day ending at 5 am. */
export function listDayKey(date = new Date()) {
  return localDateKey(new Date(date.getTime() - DAY_ENDS_AT_HOUR * 60 * 60 * 1000));
}

/**
 * One fixed location every surface can compute without config. Kept out of the
 * repo because it is daily state, not a deliverable, and because Riah Code may
 * be running from a packaged build that cannot see the workspace.
 */
export function dataDir() {
  if (process.env.RIAH_TODO_DIR) return path.resolve(process.env.RIAH_TODO_DIR);
  if (process.platform === "darwin") {
    return path.join(os.homedir(), "Library", "Application Support", "Riah To-Do");
  }
  if (process.platform === "linux") {
    return path.join(os.homedir(), ".local", "share", "Riah To-Do");
  }
  const appData = process.env.APPDATA || path.join(os.homedir(), "AppData", "Roaming");
  return path.join(appData, "Riah To-Do");
}

export function storePath() {
  if (process.env.RIAH_TODO_FILE) return path.resolve(process.env.RIAH_TODO_FILE);
  return path.join(dataDir(), "today.json");
}

export function filedPath() {
  return path.join(path.dirname(storePath()), "today-filed.json");
}

export function settingsPath() {
  return path.join(path.dirname(storePath()), "settings.json");
}

export function undoPath() {
  return path.join(path.dirname(storePath()), "undo.json");
}

/**
 * One level of undo, kept on disk so it survives closing the note.
 *
 * Removing a task takes its whole thread with it, instantly, with no
 * confirmation — which is right for something you use fifty times a day, but
 * only if the mistake is cheap to reverse.
 *
 * Only the removed thread is kept, never the whole list. Restoring a snapshot of
 * the whole list used to wipe every add, tick and edit made since the removal,
 * and brought back work already cleared. The neighbours are kept so the thread
 * can go back where it was, as near as the list now allows.
 */
export const UNDO_WINDOW_MS = 10 * 60 * 1000;

function rememberForUndo(list, going) {
  try {
    const doomed = new Set([going.id, ...descendantsOf(list, going.id).map((entry) => entry.id)]);
    // The array is depth-first, so a thread is one contiguous run of it.
    const thread = list.items.filter((entry) => doomed.has(entry.id));
    const start = list.items.indexOf(going);
    const after = list.items.slice(start).find((entry) => !doomed.has(entry.id));
    const payload = {
      at: new Date().toISOString(),
      what: going.label,
      thread: structuredClone(thread),
      prevId: start > 0 ? list.items[start - 1].id : null,
      nextId: after ? after.id : null,
    };
    atomicWrite(undoPath(), `${JSON.stringify(payload, null, 2)}\n`);
  } catch {
    // An undo we cannot save is a smaller problem than refusing the removal.
  }
}

/**
 * The undo on disk, if it is still fresh. An offer days old is not an undo, it
 * is a trap, so a stale or old-format file is ignored and removed.
 */
function readUndo(nowMs = Date.now()) {
  const read = readRaw(undoPath());
  if (read.state === "missing") return null;
  const data = read.state === "ok" ? read.data : null;
  const at = data && typeof data.at === "string" ? Date.parse(data.at) : NaN;
  const fresh = Array.isArray(data?.thread) && data.thread.length > 0
    && Number.isFinite(at) && nowMs - at < UNDO_WINDOW_MS && at <= nowMs + 60_000;
  if (!fresh) {
    forgetUndo();
    return null;
  }
  return { ...data, expiresAt: new Date(at + UNDO_WINDOW_MS).toISOString() };
}

function forgetUndo() {
  try {
    rmSync(undoPath(), { force: true });
  } catch {
    // A leftover file is ignored once it is stale anyway.
  }
}

/**
 * What has been ticked off and filed, newest first, grouped by the day it was
 * finished. Bounded on purpose: the archive grows for ever, and a list you
 * cannot scan is not a record you will look at.
 */
export function readFiled({ days = 14, file = filedPath() } = {}) {
  const read = readRaw(file);
  const all = read.state === "ok" && Array.isArray(read.data) ? read.data : [];
  const byDay = new Map();
  for (const item of all) {
    if (!item || typeof item.label !== "string") continue;
    const when = item.completedAt || item.filedAt;
    const stamp = when ? new Date(when) : null;
    const day = stamp && !Number.isNaN(stamp.getTime()) ? listDayKey(stamp) : "earlier";
    if (!byDay.has(day)) byDay.set(day, []);
    byDay.get(day).push({
      id: item.id,
      label: item.label,
      parentId: item.parentId ?? null,
      completedAt: item.completedAt ?? null,
    });
  }
  const ordered = [...byDay.entries()]
    .sort((a, b) => b[0].localeCompare(a[0]))
    .slice(0, days)
    .map(([day, items]) => ({
      day,
      items: items.sort((a, b) => String(a.completedAt).localeCompare(String(b.completedAt))),
    }));
  return { days: ordered, total: all.length };
}

export function undoAvailable(nowMs = Date.now()) {
  const undo = readUndo(nowMs);
  if (!undo) return null;
  return { what: undo.what, at: undo.at, expiresAt: undo.expiresAt };
}

function emptyList(today = listDayKey()) {
  return { date: today, items: [] };
}

function normalizeItem(raw) {
  if (!raw || typeof raw !== "object") return null;
  const label = typeof raw.label === "string" ? raw.label.trim() : "";
  if (!label) return null;
  return {
    id: typeof raw.id === "string" && raw.id ? raw.id : randomUUID(),
    label: label.slice(0, MAX_LABEL_LENGTH),
    completed: raw.completed === true,
    completedAt: typeof raw.completedAt === "string" ? raw.completedAt : null,
    parentId: typeof raw.parentId === "string" && raw.parentId ? raw.parentId : null,
    section: SECTIONS.includes(raw.section) ? raw.section : DEFAULT_SECTION,
    // Sleeping is not a day-lane. The task stays on the list, off the note,
    // until it is woken — so it is neither done nor gone.
    slept: raw.slept === true,
    sleptAt: raw.slept === true && typeof raw.sleptAt === "string" ? raw.sleptAt : null,
    // A pinned task leads its group. Only a task (not a step) carries a pin.
    pinned: raw.pinned === true,
    // Derived, and recomputed on every read — see threadItems.
    depth: 0,
  };
}

/**
 * The array order IS the display order: a depth-first walk, so every item sits
 * directly under its parent with its whole thread beneath it. Each item carries
 * a derived `depth` (0 = a top-level task) so no surface has to build a tree.
 *
 * `depth` is recomputed on every read, so a stale or hand-edited value heals
 * itself and can never send a surface off a cliff.
 */
function threadItems(items) {
  const byId = new Map(items.map((item) => [item.id, item]));
  const childrenOf = new Map();
  const roots = [];

  /** Does following parentId from here reach `id` again? */
  const wouldLoop = (item) => {
    const seen = new Set([item.id]);
    let cursor = item.parentId ? byId.get(item.parentId) : null;
    while (cursor) {
      if (seen.has(cursor.id)) return true;
      seen.add(cursor.id);
      cursor = cursor.parentId ? byId.get(cursor.parentId) : null;
    }
    return false;
  };

  for (const item of items) {
    const parent = item.parentId ? byId.get(item.parentId) : null;
    // A subtask whose parent is gone, or that is part of a loop, is promoted to
    // the top rather than dropped. Losing a task to a bad link is not on.
    if (!parent || parent.id === item.id || wouldLoop(item)) {
      item.parentId = null;
      roots.push(item);
      continue;
    }
    if (!childrenOf.has(parent.id)) childrenOf.set(parent.id, []);
    childrenOf.get(parent.id).push(item);
  }

  const threaded = [];
  const walk = (item, depth, section, slept) => {
    item.depth = depth;
    // A thread belongs to one section — the task's. A child cannot wander off
    // to another day on its own. Sleeping works the same way: the whole thread
    // is asleep, or none of it is.
    item.section = section;
    item.slept = slept === true;
    if (!item.slept) item.sleptAt = null;
    if (depth > 0) item.pinned = false;
    threaded.push(item);
    if (depth >= MAX_DEPTH) {
      // Too deep to show. Keep the work, flatten it to this level rather than
      // hiding it somewhere nobody will look.
      for (const child of childrenOf.get(item.id) || []) {
        child.parentId = item.parentId;
        walk(child, depth, section, slept);
      }
      return;
    }
    for (const child of (childrenOf.get(item.id) || []).slice(0, MAX_SUBTASKS)) {
      walk(child, depth + 1, section, slept);
    }
  };
  // Today first, then tomorrow, then later — order within a section is kept,
  // except that pinned tasks lead their section. Mirrors Invoke-Thread in the tray.
  const capped = roots.slice(0, MAX_ITEMS);
  // A pinned task is an every-day task: it lives on Today (the note shows it on
  // Tomorrow too). Mirrors Invoke-Thread in the tray.
  for (const root of capped) {
    if (root.pinned === true && root.section === "tomorrow") root.section = "today";
  }
  for (const section of SECTIONS) {
    for (const pinnedPass of [true, false]) {
      for (const root of capped) {
        if ((root.section ?? DEFAULT_SECTION) === section && (root.pinned === true) === pinnedPass) {
          walk(root, 0, section, root.slept === true);
        }
      }
    }
  }
  return threaded;
}

/** Everything beneath an item, in display order. */
export function descendantsOf(list, id) {
  const out = [];
  const stack = [id];
  while (stack.length > 0) {
    const current = stack.pop();
    for (const item of list.items) {
      if (item.parentId === current) {
        out.push(item);
        stack.push(item.id);
      }
    }
  }
  return out;
}

/** Walk up from an item to its top-level task. */
function ancestorsOf(list, item) {
  const out = [];
  const byId = new Map(list.items.map((entry) => [entry.id, entry]));
  let cursor = item.parentId ? byId.get(item.parentId) : null;
  while (cursor && !out.includes(cursor)) {
    out.push(cursor);
    cursor = cursor.parentId ? byId.get(cursor.parentId) : null;
  }
  return out;
}

function normalize(raw, today = listDayKey()) {
  if (!raw || typeof raw !== "object") return emptyList(today);
  const items = Array.isArray(raw.items) ? raw.items.map(normalizeItem).filter(Boolean) : [];
  // Once the day turns over, what was planned for tomorrow IS today. The file's
  // date is the day it was last written. Mirrors Read-Store in the tray.
  const rolledTicks = [];
  if (typeof raw.date === "string" && raw.date < today) {
    for (const item of items) {
      if (item.section === "tomorrow") item.section = "today";
      // An every-day (pinned) task starts the new day unticked. Its tick is
      // handed back to be filed under the day it belonged to.
      if (item.pinned && !item.parentId && item.completed) {
        rolledTicks.push({
          id: item.id, label: item.label, completed: true,
          completedAt: item.completedAt, parentId: null,
        });
        item.completed = false;
        item.completedAt = null;
      }
    }
  }
  // Yesterday's unfinished work is still today's work — carry it over and
  // restamp the date rather than starting the owner at zero every morning.
  const list = { date: today, items: threadItems(items) };
  // Not enumerable, so it is never written into the list file.
  Object.defineProperty(list, "rolledTicks", { value: rolledTicks, enumerable: false });
  Object.defineProperty(list, "rolledDay", { value: rolledTicks.length ? raw.date : null, enumerable: false });
  return list;
}

export function childrenOf(list, id) {
  return list.items.filter((item) => item.parentId === id);
}

export function topLevel(list) {
  return list.items.filter((item) => !item.parentId);
}

function normalizeSettings(raw) {
  const source = (raw && typeof raw === "object") ? raw : {};
  let after = source.fileAfterMinutes;
  if (after === "never" || after === null) after = null;
  else if (!Number.isFinite(Number(after))) after = DEFAULT_SETTINGS.fileAfterMinutes;
  else after = Math.max(0, Math.round(Number(after)));
  return {
    fileAfterMinutes: after,
    vaultPath: typeof source.vaultPath === "string" ? source.vaultPath.trim() : "",
    vaultSubfolder: typeof source.vaultSubfolder === "string" ? source.vaultSubfolder.trim() : "",
  };
}

export function readSettings({ file = settingsPath() } = {}) {
  try {
    return normalizeSettings(JSON.parse(readFileSync(file, "utf8")));
  } catch {
    return { ...DEFAULT_SETTINGS };
  }
}

export function writeSettings(next, { file = settingsPath() } = {}) {
  const settings = normalizeSettings(next);
  atomicWrite(file, `${JSON.stringify(settings, null, 2)}\n`);
  return settings;
}

/**
 * Completed items disappear two hours after they are ticked, so the note stays a
 * list of what is left rather than a monument to what is done. They are handed
 * back so the caller can file them.
 */
export function sweepCompleted(list, nowMs = Date.now(), ttlMs = COMPLETED_TTL_MS, { resetPinned = false } = {}) {
  // null means "leave them until they are cleared by hand".
  if (ttlMs === null) return [];
  const removed = [];
  const filedIds = new Set();
  // The array is in depth-first order, so a parent is always decided before its
  // descendants — which is what lets the "goes with its parent" rule below work
  // at any depth.
  list.items = list.items.filter((item) => {
    // Anything under something already filed goes with it, whatever its own
    // stamp says, or it would be left an orphan with no context.
    if (item.parentId && filedIds.has(item.parentId)) {
      removed.push(item);
      filedIds.add(item.id);
      return false;
    }
    if (!item.completed) return true;
    // A pinned task never leaves the list. Clearing by hand (resetPinned) files
    // a record of its tick and unticks it, ready for next time; the timed filing
    // leaves it alone (owner, 2026-12-08). Its finished steps clear as usual.
    if (item.pinned) {
      if (resetPinned) {
        removed.push({
          id: item.id, label: item.label, completed: true,
          completedAt: item.completedAt, parentId: null,
        });
        item.completed = false;
        item.completedAt = null;
      }
      return true;
    }
    // No stamp means it predates the stamp — already older than the window.
    const stamped = item.completedAt ? new Date(item.completedAt).getTime() : NaN;
    if (!Number.isFinite(stamped) || nowMs - stamped >= ttlMs) {
      // Never file a task out from under work that is still open, however deep.
      const openBelow = descendantsOf(list, item.id).some((other) => !other.completed);
      if (openBelow) return true;
      removed.push(item);
      filedIds.add(item.id);
      return false;
    }
    return true;
  });
  return removed;
}

/** The sweep window as configured, in ms. `null` means never. */
export function sweepWindowMs(settings = readSettings()) {
  if (settings.fileAfterMinutes === null) return null;
  return Math.max(0, settings.fileAfterMinutes) * 60 * 1000;
}

/**
 * Cross-process lock.
 *
 * An atomic rename stops a reader seeing half a file, but it does nothing about
 * two writers who both read "3 items", both append one, and both write "4" —
 * one of those tasks is gone. With four surfaces on one file (note, board, Riah
 * Code, MCP) that is a real way to lose work, not a theoretical one: twelve
 * simultaneous writers reliably left five to eight.
 *
 * So every read-modify-write takes this lock first. `wx` fails if the file
 * exists, which is the atomic test-and-set. The tray does the same dance in
 * PowerShell — keep the two in step.
 */
export const LOCK_STALE_MS = 10_000;

function lockPath(file) {
  return `${file}.lock`;
}

function sleepSync(ms) {
  // No async here on purpose: the whole point is that nothing else in this
  // process interleaves between read and write.
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

/** Is the process that wrote this lock still running? */
function ownerAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    // EPERM means it exists but belongs to someone else — still alive.
    return error.code === "EPERM";
  }
}

/**
 * Fifteen seconds, not five. The lock is held for milliseconds, so a real person
 * never waits — but a busy machine spawning several writers at once made 5s
 * marginal, and a refused tick is a bad way to learn that. A dead owner is
 * reclaimed immediately via its PID, so this only stretches genuine contention.
 */
export const LOCK_TIMEOUT_MS = 15_000;

export function withLock(file, work, { timeoutMs = LOCK_TIMEOUT_MS } = {}) {
  const lock = lockPath(file);
  mkdirSync(path.dirname(file), { recursive: true });
  const started = Date.now();
  let handle = null;
  for (;;) {
    try {
      handle = openSync(lock, "wx");
      // Stamp who owns it. Age alone is not evidence of abandonment: a busy
      // holder can take longer than any window you pick, and stealing its lock
      // puts two writers on one file — which is the bug this whole thing exists
      // to prevent. It showed up as 11-of-12 survivors under load.
      try {
        writeFileSync(handle, JSON.stringify({ pid: process.pid, at: Date.now() }));
      } catch {
        // An unstamped lock is still a lock; it just cannot be reclaimed early.
      }
      break;
    } catch (error) {
      if (error.code !== "EEXIST") throw error;
      // Only reclaim a lock whose owner is genuinely gone.
      try {
        const held = JSON.parse(readFileSync(lock, "utf8"));
        const age = Date.now() - (held.at ?? 0);
        if (!ownerAlive(held.pid) && age > 250) {
          rmSync(lock, { force: true });
          continue;
        }
      } catch {
        // Unreadable or unstamped (an older version, or mid-write). Fall back to
        // age only, and be generous about it.
        try {
          if (Date.now() - statSync(lock).mtimeMs > LOCK_STALE_MS) {
            rmSync(lock, { force: true });
            continue;
          }
        } catch {
          // It vanished between the failed open and the stat — just retry.
        }
        // fall through to the timeout check
      }
      if (Date.now() - started > timeoutMs) {
        // Proceeding unlocked here would quietly cancel the whole guarantee at
        // exactly the moment it matters — under contention. Refusing loudly is
        // the safe failure: nothing is written, nothing is lost, and the caller
        // can say so.
        throw new Error(
          `Riah To-Do could not get exclusive access to your list at ${file} — another window is mid-change. `
          + "Nothing was altered. Try again in a moment.",
        );
      }
      sleepSync(15);
    }
  }
  try {
    return work();
  } finally {
    try {
      closeSync(handle);
    } catch {
      // Already closed; the unlink below is what matters.
    }
    try {
      rmSync(lock, { force: true });
    } catch {
      // A lock we cannot remove goes stale on its own within LOCK_STALE_MS.
    }
  }
}

function atomicWrite(file, contents) {
  mkdirSync(path.dirname(file), { recursive: true });
  // Keep the previous good list beside the live one so a bad rewrite can be
  // undone. One rolling backup is enough — losing threads on reboot / a
  // flat rewrite is worse than an extra small file.
  try {
    if (existsSync(file)) {
      const prev = `${file}.prev`;
      const current = readFileSync(file);
      // An empty file is not a "previous good list". Copying it over the backup
      // would throw away the one copy that can still rescue the day.
      if (current.toString("utf8").trim()) writeFileSync(prev, current);
    }
  } catch {
    // Backup is best-effort; never block the real write.
  }
  const temp = `${file}.${process.pid}.tmp`;
  writeFileSync(temp, contents, "utf8");
  // Rename is the atomic step: a reader either sees the whole old file or the
  // whole new one, never a half-written list.
  renameSync(temp, file);
}

/**
 * "Missing" and "unreadable" are not the same thing, and treating them the same
 * is how work disappears: a half-written file parsed as an empty list, then
 * confidently overwritten with one new task. A file that does not exist yet may
 * start empty. A file that exists but cannot be read is a stop sign.
 */
export class ListUnreadableError extends Error {
  constructor(file, cause) {
    super(
      `Riah To-Do could not read your list at ${file}, so nothing was changed and the file was left exactly as it is. `
      + `Fix or move that file and try again. (${cause})`,
    );
    this.name = "ListUnreadableError";
    this.file = file;
    this.needsRecovery = true;
  }
}

function readRaw(file) {
  let text;
  try {
    text = readFileSync(file, "utf8");
  } catch (error) {
    if (error.code === "ENOENT") return { state: "missing" };
    // Locked, permission-denied, a directory — real, and not an empty list.
    return { state: "corrupt", why: error.message };
  }
  // There, but empty. Callers that care (the list) can tell this from absent.
  if (!text.trim()) return { state: "missing", empty: true };
  try {
    // Shape is the caller's business: this file holds the list (an object) and
    // the archive (an array), and judging both by one shape marked every archive
    // corrupt.
    return { state: "ok", data: JSON.parse(text) };
  } catch (error) {
    return { state: "corrupt", why: error.message };
  }
}

/** Parsed list, or a throw naming the file. Never silently empty. */
function loadList(file) {
  const read = readRaw(file);
  if (read.state === "corrupt") throw new ListUnreadableError(file, read.why);
  if (read.state === "missing" && read.empty) {
    // A zero-byte list is what a crash or a full disk mid-write leaves behind.
    // Reading it as a fresh empty day lets the next add overwrite it with one
    // task, so take the backup instead when it holds real work. The next write
    // puts it back in the live file.
    const backup = readRaw(`${file}.prev`);
    if (backup.state === "ok" && Array.isArray(backup.data?.items) && backup.data.items.length > 0) {
      return normalize(backup.data);
    }
  }
  if (read.state === "missing") return normalize(null);
  const { data } = read;
  if (!data || typeof data !== "object" || !Array.isArray(data.items)) {
    throw new ListUnreadableError(file, "the file is not a Riah To-Do list");
  }
  return normalize(data);
}

/**
 * The markdown trail. One file per day in the configured vault, appended to, so
 * a second brain ends up holding what actually got done rather than only what
 * was planned. Subtasks are indented under the task they belonged to.
 */
export function appendVaultTrail(removed, settings = readSettings(), now = new Date(), dayKey = null) {
  if (removed.length === 0) return null;
  if (!settings.vaultPath) return null;
  try {
    const folder = settings.vaultSubfolder
      ? path.join(settings.vaultPath, settings.vaultSubfolder)
      : settings.vaultPath;
    mkdirSync(folder, { recursive: true });
    // His day (it ends at 5 am), or the one given.
    const day = dayKey || listDayKey(now);
    const file = path.join(folder, `${day}.md`);
    let out = "";
    try {
      out = readFileSync(file, "utf8");
    } catch {
      // Plain hyphen, not an em-dash: the tray writes this same header from an
      // ASCII-only PowerShell file, and the two must agree on it.
      out = `# Done - ${day}\n\n`;
    }
    const byId = new Map(removed.map((item) => [item.id, item]));
    /** How far under its task this sits, counting only what is being filed. */
    const depthOf = (item) => {
      let depth = 0;
      let cursor = item.parentId ? byId.get(item.parentId) : null;
      while (cursor && depth < 20) {
        depth += 1;
        cursor = cursor.parentId ? byId.get(cursor.parentId) : null;
      }
      return depth;
    };
    for (const item of removed) {
      const time = item.completedAt ? new Date(item.completedAt) : now;
      const stamp = Number.isNaN(time.getTime())
        ? ""
        : `${String(time.getHours()).padStart(2, "0")}:${String(time.getMinutes()).padStart(2, "0")} `;
      // Indent by real depth, so a six-level thread reads in the vault the way
      // it reads in the note — not flattened to one level.
      out += `${"  ".repeat(depthOf(item))}- [x] ${stamp}${item.label}\n`;
    }
    // Not atomic on purpose: appending to a note a person may have open is
    // friendlier than swapping the file out from under their editor.
    writeFileSync(file, out, "utf8");
    return file;
  } catch {
    // A vault that has moved or is offline must never cost the owner a tick.
    return null;
  }
}

/**
 * File completed work into the archive. THROWS if the archive cannot be written.
 *
 * The README promises ticked items are filed, not deleted. Swallowing an archive
 * failure and then trimming the active list anyway breaks that promise silently:
 * the task is gone from both files. So the caller only removes items from the
 * live list once this has returned.
 *
 * Appending is idempotent on (id, completedAt), so a retry after a half-finished
 * sweep files each task exactly once instead of duplicating it.
 */
function fileCompleted(removed, settings = readSettings(), dayKey = null) {
  if (removed.length === 0) return;
  const file = filedPath();
  let existing = [];
  const read = readRaw(file);
  if (read.state === "ok") {
    if (!Array.isArray(read.data)) {
      // Something else is living at that path. Do not clobber it, and do not
      // pretend the filing worked.
      throw new Error(
        `Riah To-Do could not file finished work into ${file} — that file is not an archive, `
        + "so the finished items were left on your list instead of being lost.",
      );
    }
    existing = read.data;
  } else if (read.state === "corrupt") {
    throw new Error(
      `Riah To-Do could not file finished work into ${file}, so it was left on your list `
      + `instead of being lost. (${read.why})`,
    );
  }
  const seen = new Set(existing.map((item) => `${item?.id}@${item?.completedAt ?? ""}`));
  const fresh = removed.filter((item) => !seen.has(`${item.id}@${item.completedAt ?? ""}`));
  if (fresh.length > 0) {
    const filedAt = new Date().toISOString();
    atomicWrite(file, `${JSON.stringify([...existing, ...fresh.map((item) => ({ ...item, filedAt }))], null, 2)}\n`);
  }
  // The vault trail is a convenience, not the record — a moved or offline vault
  // must not hold up filing.
  appendVaultTrail(fresh, settings, new Date(), dayKey);
}

/**
 * How long a plain read waits for the lock before giving up on tidying. Short on
 * purpose: the board polls every two seconds, and a read that cannot tidy now
 * simply shows the list as it stands and tidies on the next one.
 */
const READ_LOCK_TIMEOUT_MS = 2_000;

/** Would reading this list roll the day or file anything — i.e. write? */
function needsSettling(list, config) {
  if ((list.rolledTicks ?? []).length > 0) return true;
  const probe = { items: structuredClone(list.items) };
  return sweepCompleted(probe, Date.now(), sweepWindowMs(config)).length > 0;
}

/**
 * Read today's list, rolling the date and filing anything past its window.
 *
 * A read that has to write does it inside the same lock as every mutation, and
 * re-reads the file once it holds it. Writing what it read before taking the
 * lock would save over a tick the note made in between — the poll runs every
 * two seconds, so that window is real.
 */
export function readPriorities({ sweep = true, file = storePath(), settings, lockTimeoutMs } = {}) {
  const list = loadList(file);
  if (!sweep) return list;
  const config = settings ?? readSettings();
  if (!needsSettling(list, config)) return list;
  try {
    return withLock(file, () => settle(loadList(file), file, config), {
      timeoutMs: lockTimeoutMs ?? READ_LOCK_TIMEOUT_MS,
    });
  } catch (error) {
    if (error instanceof ListUnreadableError) throw error;
    // Someone else is mid-change. Show the list as it is; nothing was written.
    return list;
  }
}

/** Roll and sweep a freshly read list, writing it back. Call only inside the lock. */
function settle(list, file, config) {
  // The day turned over: yesterday's ticks of every-day (pinned) tasks are filed
  // under yesterday, and the list is saved with them unticked. If filing fails
  // the file keeps its old date, so the next read tries again.
  if ((list.rolledTicks ?? []).length > 0) {
    try {
      fileCompleted(list.rolledTicks, config, list.rolledDay);
      atomicWrite(file, `${JSON.stringify(list, null, 2)}\n`);
    } catch (error) {
      process.emitWarning(`Riah To-Do could not file yesterday's every-day ticks: ${error.message}`);
    }
  }
  const before = structuredClone(list.items);
  const removed = sweepCompleted(list, Date.now(), sweepWindowMs(config));
  if (removed.length > 0) {
    try {
      // Archive FIRST. Only if that lands does the live list lose them.
      fileCompleted(removed, config);
      atomicWrite(file, `${JSON.stringify(list, null, 2)}\n`);
    } catch (error) {
      // Put them back. Finished work stays visible and gets retried rather than
      // evaporating because a disk was full or a folder went missing.
      list.items = before;
      process.emitWarning(`Riah To-Do kept finished work on the list: ${error.message}`);
    }
  }
  return list;
}

/**
 * For surfaces that must render something rather than crash. A list that cannot
 * be read is reported as needing recovery — never drawn as a convincing empty
 * list, which is what makes a person add work on top of the file they just lost.
 */
export function readPrioritiesForDisplay(options = {}) {
  try {
    return { ok: true, priorities: readPriorities(options) };
  } catch (error) {
    if (error instanceof ListUnreadableError) {
      return { ok: false, error: error.message, file: error.file, needsRecovery: true };
    }
    throw error;
  }
}

export function writePriorities(list, { file = storePath() } = {}) {
  const next = normalize(list);
  atomicWrite(file, `${JSON.stringify(next, null, 2)}\n`);
  return next;
}

function validLabel(value) {
  const label = typeof value === "string" ? value.trim() : "";
  if (!label) throw new Error("Priority text cannot be empty.");
  if (label.length > MAX_LABEL_LENGTH) {
    throw new Error(`Keep each priority under ${MAX_LABEL_LENGTH} characters.`);
  }
  return label;
}

/**
 * Duplicate labels are ALLOWED.
 *
 * The same job under two different tasks is two different jobs — "post on
 * socials" can sit under two launches at once, and refusing the second was
 * obnoxious.
 *
 * The knock-on: tools that address an item BY LABEL can now match more than one.
 * They take the first, and say so, rather than refusing to act.
 */
function findByLabel(list, label) {
  const lowered = label.toLowerCase();
  const matches = list.items.filter((item) => item.label.toLowerCase() === lowered);
  return { first: matches[0] ?? null, count: matches.length };
}

/**
 * A tick is for the row you clicked. Ticking a task leaves its steps alone
 * (owner, 2026-12-08: "clicking a parent shouldn't automatically click the
 * children"). Ticking the last open step still finishes the task above it; un-
 * ticking that step takes back only the finish it caused (same stamp), never a
 * tick he gave the task himself. Mirrors Toggle-PriorityUnlocked in the tray.
 */
function setDone(list, item, done) {
  if (item.completed === done) return;
  const prevStamp = item.completedAt;
  const stamp = done ? new Date().toISOString() : null;
  item.completed = done;
  item.completedAt = stamp;

  for (const ancestor of ancestorsOf(list, item)) {
    if (done) {
      const allDone = childrenOf(list, ancestor.id).every((child) => child.completed);
      if (!allDone || ancestor.completed) break;
      ancestor.completed = true;
      ancestor.completedAt = stamp;
    } else {
      if (!ancestor.completed || !prevStamp || ancestor.completedAt !== prevStamp) break;
      ancestor.completed = false;
      ancestor.completedAt = null;
    }
  }
}

/**
 * Sleeping is for work that is still real, just not on the note right now.
 * The whole thread goes together, the same way a section does — a step cannot
 * nap while its task stays on the list.
 */
function applySlept(list, item, slept) {
  const byId = new Map(list.items.map((entry) => [entry.id, entry]));
  let root = item;
  while (root.parentId && byId.has(root.parentId)) root = byId.get(root.parentId);
  const stamp = slept ? new Date().toISOString() : null;
  root.slept = slept;
  root.sleptAt = stamp;
  for (const child of descendantsOf(list, root.id)) {
    child.slept = slept;
    child.sleptAt = stamp;
  }
}

/**
 * Read, change, write — all three inside one lock, so a second writer cannot
 * read the same "before" state and overwrite this change.
 */
export function mutate(change, { file = storePath(), timeoutMs } = {}) {
  return withLock(file, () => {
    // Already holding the lock, so tidy directly rather than through
    // readPriorities, which would wait on the lock this call holds.
    const list = loadList(file);
    const config = readSettings();
    if (needsSettling(list, config)) settle(list, file, config);
    change(list);
    return writePriorities(list, { file });
  }, timeoutMs === undefined ? {} : { timeoutMs });
}

export const ops = {
  /** `parentId` makes it a subtask of that item. */
  add(label, options = {}) {
    const value = validLabel(label);
    const parentId = options.parentId ?? null;
    const section = SECTIONS.includes(options.section) ? options.section : DEFAULT_SECTION;
    return mutate((list) => {
      if (parentId) {
        const parent = list.items.find((entry) => entry.id === parentId);
        if (!parent) throw new Error("That task is no longer on today's list.");
        if ((parent.depth ?? 0) >= MAX_DEPTH) {
          throw new Error(`That thread is as deep as it goes (${MAX_DEPTH + 1} levels).`);
        }
        if (childrenOf(list, parentId).length >= MAX_SUBTASKS) {
          throw new Error(`That task is full at ${MAX_SUBTASKS} subtasks.`);
        }
      } else if (topLevel(list).length >= MAX_ITEMS) {
        throw new Error(`Today's list is full at ${MAX_ITEMS} priorities.`);
      }
      list.items.push({
        id: randomUUID(), label: value, completed: false, completedAt: null, parentId,
        section, slept: false, sleptAt: null, pinned: false,
      });
    }, options);
  },

  /** Hide a task without completing it. Its whole thread goes with it. */
  setSlept(id, slept, options) {
    return mutate((list) => {
      const item = list.items.find((entry) => entry.id === id);
      if (!item) throw new Error("That priority is no longer on today's list.");
      applySlept(list, item, slept === true);
    }, options);
  },

  setSleptByLabel(label, slept, options) {
    const value = validLabel(label);
    return mutate((list) => {
      const { first: item } = findByLabel(list, value);
      if (!item) throw new Error(`Priority not found: ${value}`);
      applySlept(list, item, slept === true);
    }, options);
  },

  /** Pin a task to the top of its group, or unpin it. Steps cannot be pinned. */
  setPinned(id, pinned, options) {
    return mutate((list) => {
      const item = list.items.find((entry) => entry.id === id);
      if (!item) throw new Error("That priority is no longer on today's list.");
      if (item.parentId) throw new Error("Only a task can be pinned, not a step.");
      item.pinned = pinned === true;
    }, options);
  },

  /** Move a task to another section. Its whole thread goes with it. */
  setSection(id, section, options) {
    if (!SECTIONS.includes(section)) throw new Error(`Not a section: ${section}`);
    return mutate((list) => {
      const item = list.items.find((entry) => entry.id === id);
      if (!item) throw new Error("That priority is no longer on today's list.");
      // Always section the TASK, never a step: a thread stays whole.
      const byId = new Map(list.items.map((entry) => [entry.id, entry]));
      let root = item;
      while (root.parentId && byId.has(root.parentId)) root = byId.get(root.parentId);
      root.section = section;
      for (const child of descendantsOf(list, root.id)) child.section = section;
    }, options);
  },

  /** Move an item under a task, or back out to the top level with null. */
  setParent(id, parentId, options) {
    return mutate((list) => {
      const item = list.items.find((entry) => entry.id === id);
      if (!item) throw new Error("That priority is no longer on today's list.");
      if (!parentId) {
        if (topLevel(list).length >= MAX_ITEMS && item.parentId) {
          throw new Error(`Today's list is full at ${MAX_ITEMS} priorities.`);
        }
        item.parentId = null;
        return;
      }
      if (parentId === id) throw new Error("A task cannot be its own subtask.");
      const parent = list.items.find((entry) => entry.id === parentId);
      if (!parent) throw new Error("That task is no longer on today's list.");
      // Dropping something into its own thread would orphan the lot.
      if (descendantsOf(list, id).some((entry) => entry.id === parentId)) {
        throw new Error("A task cannot be moved inside its own thread.");
      }
      if (childrenOf(list, parentId).length >= MAX_SUBTASKS) {
        throw new Error(`That task is full at ${MAX_SUBTASKS} subtasks.`);
      }
      // The whole thread moves, so it is the DEEPEST part that has to fit.
      const own = descendantsOf(list, id);
      const ownDepth = own.reduce((max, entry) => Math.max(max, (entry.depth ?? 0) - (item.depth ?? 0)), 0);
      if ((parent.depth ?? 0) + 1 + ownDepth > MAX_DEPTH) {
        throw new Error(`That would nest deeper than ${MAX_DEPTH + 1} levels.`);
      }
      item.parentId = parentId;
    }, options);
  },

  rename(id, label, options) {
    const value = validLabel(label);
    return mutate((list) => {
      const item = list.items.find((entry) => entry.id === id);
      if (!item) throw new Error("That priority is no longer on today's list.");
      item.label = value;
    }, options);
  },

  toggle(id, options) {
    return mutate((list) => {
      const item = list.items.find((entry) => entry.id === id);
      if (!item) throw new Error("That priority is no longer on today's list.");
      setDone(list, item, !item.completed);
    }, options);
  },

  setCompleted(label, completed, options) {
    const value = validLabel(label);
    return mutate((list) => {
      const { first: item } = findByLabel(list, value);
      if (!item) throw new Error(`Priority not found: ${value}`);
      setDone(list, item, completed === true);
    }, options);
  },

  remove(id, options) {
    return mutate((list) => {
      const going = list.items.find((entry) => entry.id === id);
      // Keep just this thread and where it sat. The label is all a surface
      // shows — it supplies its own "Removed …" wording.
      if (going) rememberForUndo(list, going);
      // A task takes its WHOLE thread with it, however deep. Leaving descendants
      // behind would silently promote work you thought you had just deleted.
      const doomed = new Set([id, ...descendantsOf(list, id).map((entry) => entry.id)]);
      list.items = list.items.filter((entry) => !doomed.has(entry.id));
    }, options);
  },

  /**
   * Put back what the last removal took — the task and its thread, with their
   * ids, ticks and section — into the list as it is NOW. Everything done since
   * the removal stays done.
   */
  undo(options) {
    const undo = readUndo();
    if (!undo) throw new Error("There is nothing to undo.");
    const thread = undo.thread.map(normalizeItem).filter(Boolean);
    const root = thread[0];
    const result = mutate((list) => {
      const present = new Set(list.items.map((entry) => entry.id));
      // Already back (a second click, or another window got there first):
      // putting it in twice would duplicate the work, and the offer is spent.
      if (!root || present.has(root.id)) {
        forgetUndo();
        throw new Error("That is already back on the list.");
      }
      const missing = thread.filter((entry) => !present.has(entry.id));
      if (!root.parentId || !present.has(root.parentId)) {
        if (topLevel(list).length >= MAX_ITEMS) {
          throw new Error(`Today's list is full at ${MAX_ITEMS} priorities.`);
        }
      }
      // Back before whatever followed it, else after whatever preceded it, else
      // at the end. normalize() re-threads it under its parent if that is still
      // here, and promotes it to a task if not — never drops it.
      const nextAt = undo.nextId ? list.items.findIndex((entry) => entry.id === undo.nextId) : -1;
      const prevAt = undo.prevId ? list.items.findIndex((entry) => entry.id === undo.prevId) : -1;
      const at = nextAt >= 0 ? nextAt : prevAt >= 0 ? prevAt + 1 : list.items.length;
      list.items.splice(at, 0, ...missing);
    }, options);
    forgetUndo();
    return result;
  },

  removeByLabel(label, options) {
    const value = validLabel(label);
    return mutate((list) => {
      const { first: item } = findByLabel(list, value);
      if (!item) throw new Error(`Priority not found: ${value}`);
      const doomed = new Set([item.id, ...descendantsOf(list, item.id).map((entry) => entry.id)]);
      list.items = list.items.filter((entry) => !doomed.has(entry.id));
    }, options);
  },

  reorder(ids, options) {
    return mutate((list) => {
      const byId = new Map(list.items.map((item) => [item.id, item]));
      const ordered = [];
      for (const id of Array.isArray(ids) ? ids : []) {
        const item = byId.get(id);
        if (item && !ordered.includes(item)) ordered.push(item);
      }
      // Anything the caller did not mention keeps its place at the end rather
      // than silently vanishing.
      for (const item of list.items) if (!ordered.includes(item)) ordered.push(item);
      // normalize() re-threads children under their parents afterwards, so a
      // caller only has to get the task order right.
      list.items = ordered;
    }, options);
  },

  /** Drag a task above another one. Its subtasks travel with it. */
  moveBefore(id, beforeId, options) {
    return mutate((list) => {
      const item = list.items.find((entry) => entry.id === id);
      if (!item) throw new Error("That priority is no longer on today's list.");
      // The whole thread travels, however deep.
      const moving = [item, ...descendantsOf(list, item.id)];
      const movingIds = new Set(moving.map((entry) => entry.id));
      const rest = list.items.filter((entry) => !movingIds.has(entry.id));
      const at = beforeId ? rest.findIndex((entry) => entry.id === beforeId) : -1;
      if (at < 0) rest.push(...moving);
      else rest.splice(at, 0, ...moving);
      list.items = rest;
    }, options);
  },

  replace(labels, options) {
    if (!Array.isArray(labels)) throw new Error("Replacement priorities must be a list of labels.");
    if (labels.length > MAX_ITEMS) throw new Error(`Today's list is full at ${MAX_ITEMS} priorities.`);
    const values = labels.map(validLabel);
    const lowered = values.map((label) => label.toLowerCase());
    if (new Set(lowered).size !== lowered.length) {
      throw new Error("Replacement priorities contain duplicates.");
    }
    return mutate((list) => {
      // "Replace today's list" means today's awake, unpinned tasks — nothing
      // else. Tomorrow, Later, sleeping and every-day (pinned) work are not part
      // of it and are left exactly as they are. Rebuilding the whole list from
      // the labels used to delete all of that outright.
      const roots = topLevel(list);
      const replaceable = (item) => item.section === "today" && !item.slept && !item.pinned;
      // A named label that is already a task keeps that task — its id, tick,
      // pin and steps. Today's own tasks are matched first, so a same-named task
      // on Tomorrow is not pulled across when today already has one.
      const byLabel = new Map();
      for (const item of [...roots.filter(replaceable), ...roots.filter((r) => !replaceable(r))]) {
        const key = item.label.toLowerCase();
        if (!byLabel.has(key)) byLabel.set(key, item);
      }
      const named = values.map((label) => {
        const previous = byLabel.get(label.toLowerCase());
        if (!previous) {
          return {
            id: randomUUID(), label, completed: false, completedAt: null, parentId: null,
            section: "today", slept: false, sleptAt: null, pinned: false,
          };
        }
        // Naming it for today brings it to today, awake. Its steps follow,
        // because a thread takes its section and sleep from its task.
        previous.section = "today";
        previous.slept = false;
        previous.sleptAt = null;
        return previous;
      });
      const namedIds = new Set(named.map((item) => item.id));
      // Today's tasks that were not named go, and their steps go with them.
      const dropped = new Set();
      for (const item of roots) {
        if (replaceable(item) && !namedIds.has(item.id)) {
          dropped.add(item.id);
          for (const step of descendantsOf(list, item.id)) dropped.add(step.id);
        }
      }
      const rest = list.items.filter((item) => !dropped.has(item.id) && !namedIds.has(item.id));
      const topCount = named.length + rest.filter((item) => !item.parentId).length;
      if (topCount > MAX_ITEMS) throw new Error(`Today's list is full at ${MAX_ITEMS} priorities.`);
      // Named tasks first, in the order given; normalize() keeps each thread's
      // steps under it and files every section in its place.
      list.items = [...named, ...rest];
    }, options);
  },

  /**
   * Everything ticked, now — the same rule as the timed sweep with no wait, so a
   * ticked task with an open step stays (with its steps) instead of filing the
   * task and leaving its open step stranded at the top level.
   */
  clearCompleted(options) {
    return mutate((list) => {
      // A ticked pinned task is filed as done and stays on the list, unticked.
      const removed = sweepCompleted(list, Date.now(), 0, { resetPinned: true });
      if (removed.length > 0) fileCompleted(removed);
    }, options);
  },

  saveSettings(next, options = {}) {
    const settings = writeSettings(next, options.settingsFile ? { file: options.settingsFile } : {});
    // A shorter window can make things due for filing right now, so run a read
    // straight away rather than waiting for the next poll.
    readPriorities({ ...options, settings });
    return settings;
  },
};
