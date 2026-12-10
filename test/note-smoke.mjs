// Drives the real tray note the way a click drives it, then checks the file.
//
// This is the proof that the PowerShell side and the Node side agree: the note
// writes the list, and `lib/store.mjs` reads back exactly what it wrote. It also
// leaves a PNG of the note so the look can be checked without touching a mouse.
//
//   node test/note-smoke.mjs

import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
// RIAH_TODO_TRAY_SCRIPT lets a new copy be proven before it replaces the live one.
const trayScript = process.env.RIAH_TODO_TRAY_SCRIPT || path.join(here, "..", "tray", "riah-todo-tray.ps1");
const dir = mkdtempSync(path.join(os.tmpdir(), "riah-todo-note-"));
const file = path.join(dir, "today.json");
const shot = path.join(dir, "note.png");
const vault = path.join(dir, "vault");

function fail(message) {
  console.error(`TRAY_NOTE_SMOKE_FAILED: ${message}`);
  process.exit(1);
}

writeFileSync(file, JSON.stringify({
  date: new Date().toISOString().slice(0, 10),
  items: [
    { id: "seed-1", label: "Gumroad Shovels", completed: false, completedAt: null },
    { id: "seed-2", label: "Finish the Selah gauntlet brief", completed: true, completedAt: new Date().toISOString() },
    { id: "seed-3", label: "Call the accountant back about the quarterly filing", completed: false, completedAt: null },
  ],
}, null, 2));

function runTray(env) {
  const result = spawnSync("powershell.exe", [
    "-NoProfile", "-ExecutionPolicy", "Bypass", "-STA", "-File", trayScript,
  ], {
    env: { ...process.env, RIAH_TODO_FILE: file, ...env },
    encoding: "utf8",
    windowsHide: true,
    timeout: 120_000,
  });
  return `${result.stdout || ""}${result.stderr || ""}`.trim();
}

const output = runTray({ RIAH_TODO_TRAY_SHOT: shot, RIAH_TODO_TRAY_EXERCISE: "1" });
if (!output.includes("TRAY_NOTE_OK")) fail(`the note never drew itself: ${output || "(no output)"}`);
if (!existsSync(shot)) fail(`no picture of the note was saved at ${shot}`);

// --- a long list in a short note ---
// The note grows with the list until you give it a height of your own; past
// that the rows scroll. Nothing here is visible to a unit test, so the tray
// reports what it measured with 24 extra tasks and a height of 320.
// Read the SCROLL line and nothing else. Scanning the whole output picked up a
// later, unrelated `height=` and reported a failure the tray had not had.
const scrollLine = output.split(/\r?\n/).find((line) => line.startsWith("SCROLL "));
if (!scrollLine) fail(`the note never reported its scrolling: ${output}`);
const scroll = Object.fromEntries(
  [...scrollLine.matchAll(/(\w+)=(-?\d+)/g)].map(([, key, value]) => [key, Number(value)]),
);
if (scroll.height > 340) {
  fail(`the note grew past the height it was given (${scroll.height} > 320+slack): a long list should scroll, not stretch.`);
}
if (!(scroll.max > 0)) fail("24 extra tasks in a 320px note did not produce anything to scroll.");
if (scroll.resttop < scroll.viewtop) {
  fail(`the first row starts above the row area (${scroll.resttop} < ${scroll.viewtop}) — that is the top item clipping.`);
}
if (!(scroll.scrolledtop < scroll.resttop)) fail("scrolling down did not move the rows up.");
if (scroll.at !== 200) fail(`the scroll position did not take: ${scroll.at}`);

/**
 * A file existing proved nothing: PrintWindow can return success and write an
 * all-black PNG, which is exactly what happened three times out of four on
 * 2026-07-29 while the smoke reported OK. Read the bytes.
 */
function pngLooksDrawn(file) {
  const bytes = readFileSync(file);
  // A solid-colour PNG of this size compresses to almost nothing; a drawn note
  // with text and a pink wordmark does not.
  if (bytes.length < 3_000) return { ok: false, why: `only ${bytes.length} bytes — that is a blank image` };
  return { ok: true, bytes: bytes.length };
}
const drawn = pngLooksDrawn(shot);
if (!drawn.ok) fail(`the note's picture is not a real drawing: ${drawn.why}`);

// Read it back through the Node store — if the two sides disagree on the format,
// this is where it shows up.
process.env.RIAH_TODO_FILE = file;
const { readPriorities } = await import("../lib/store.mjs");
const list = readPriorities({ sweep: false });
const labels = list.items.map((item) => item.label);

if (!labels.includes("Added by the note")) {
  fail(`the note's add never reached the file: ${JSON.stringify(labels)}`);
}
if (labels.length !== 10) fail(`expected 10 items after the exercise, got ${JSON.stringify(labels)}`);

// Day arrows: a task added on tomorrow's page belongs to tomorrow.
const planned = list.items.find((item) => item.label === "Plan for tomorrow");
if (planned?.section !== "tomorrow") fail(`adding on tomorrow's page did not plan it for tomorrow: ${JSON.stringify(planned)}`);

// Sections: something parked for later must come back in its own group, last.
const parked = list.items.find((item) => item.label === "Riah Money");
if (parked?.section !== "future") fail(`parking a task for later did not stick: ${JSON.stringify(parked)}`);
if (!parked?.slept) fail("sleeping a parked task never reached the file.");
if (list.items.at(-1)?.label !== "Riah Money") {
  fail(`later work should sort after today's: ${JSON.stringify(labels)}`);
}
if (!list.items.filter((item) => !["Riah Money", "Plan for tomorrow"].includes(item.label)).every((item) => item.section === "today")) {
  fail("everything else should still be for today.");
}

const ticked = list.items.find((item) => item.label === "Gumroad Shovels");
if (!ticked?.completed) fail("the note's tick never reached the file.");
if (!ticked.completedAt || Number.isNaN(Date.parse(ticked.completedAt))) {
  fail(`the note wrote an unusable completion stamp: ${ticked.completedAt}`);
}
const untouched = list.items.find((item) => item.label === "Finish the Selah gauntlet brief");
if (!untouched?.completed) fail("the note lost a tick that was already in the file.");

// Threads: the subtasks must exist, hang off the right task, and sit under it.
const host = list.items.find((item) => item.label === "Added by the note");
const steps = list.items.filter((item) => item.parentId === host?.id);
if (steps.length !== 2) {
  fail(`the note's subtasks did not survive the write: ${JSON.stringify(list.items, null, 2)}`);
}
// "Step two" was dragged above "Step one" through the real pointer path, so it
// leads its task's steps while "Step one" keeps its own sub-thread underneath.
// Regression: dragging a step above its sibling appeared to do nothing.
const expectedOrder = [
  "Added by the note", "Step two", "Step one", "Deeper still", "Deepest of all",
];
if (JSON.stringify(labels.slice(0, 5)) !== JSON.stringify(expectedOrder)) {
  fail(`a step did not reorder among its own steps: ${JSON.stringify(labels)}`);
}
if (list.items.find((item) => item.label === "Step two")?.parentId !== host?.id) {
  fail("reordering a step tore it out of its task.");
}

// Nesting past one level is the point: a sub-thread under a sub-point.
const stepOne = list.items.find((item) => item.label === "Step one");
const deeper = list.items.find((item) => item.label === "Deeper still");
const deepest = list.items.find((item) => item.label === "Deepest of all");
if (deeper?.parentId !== stepOne?.id) {
  fail(`a sub-thread was flattened: "Deeper still" should hang off "Step one".`);
}
if (deepest?.parentId !== deeper?.id) {
  fail(`a third level was flattened: "Deepest of all" should hang off "Deeper still".`);
}
if (deeper?.depth !== 2 || deepest?.depth !== 3) {
  fail(`depth was not recorded correctly: ${JSON.stringify({ deeper: deeper?.depth, deepest: deepest?.depth })}`);
}

// A tick is for the row clicked: ticking the task leaves its steps open
// (owner, 2026-12-08: "clicking a parent shouldn't automatically click the children").
if (!host?.completed) fail("ticking the task did not tick it.");
if ([...steps, deeper, deepest].some((item) => item?.completed)) {
  fail("ticking the task ticked its steps too.");
}
if (host?.pinned !== true) fail("pinning the task never reached the file.");

// --- clearing completed tasks, with a vault trail ---
// Ticked things stay on the list until he clears them. Finish the whole thread
// by hand, set "never auto-file" and point at a vault.
const finishedThread = readPriorities({ sweep: false });
const threadIds = new Set([host.id, ...steps.map((s) => s.id), deeper.id, deepest.id]);
for (const item of finishedThread.items) {
  if (threadIds.has(item.id) && !item.completed) {
    item.completed = true;
    item.completedAt = new Date().toISOString();
  }
}
// Stamp the file as yesterday's: at the turn of the day, tomorrow's plan is today's.
// His day ends at 5 am, so "yesterday" is a day before the list's day, not the
// calendar's: at 2 am the list's day is still the calendar's yesterday.
const yesterday = new Date(Date.now() - (5 + 24) * 3_600_000);
finishedThread.date = `${yesterday.getFullYear()}-${String(yesterday.getMonth() + 1).padStart(2, "0")}-${String(yesterday.getDate()).padStart(2, "0")}`;
writeFileSync(file, JSON.stringify(finishedThread, null, 2));
writeFileSync(path.join(dir, "settings.json"), JSON.stringify({
  fileAfterMinutes: "never",
  vaultPath: vault,
  vaultSubfolder: "done",
}, null, 2));

// Second pass: "never" means a restart files nothing.
const second = runTray({ RIAH_TODO_TRAY_SHOT: path.join(dir, "note-2.png") });
if (!second.includes("TRAY_NOTE_OK")) fail(`the note failed on the keep pass: ${second || "(no output)"}`);
const afterRestart = readPriorities({ sweep: false });
if (!afterRestart.items.some((item) => item.label === "Step one" && item.completed)) {
  fail("with auto-filing off, a restart still cleared ticked tasks.");
}
// The day turned over, so the every-day (pinned) task starts it unticked, and
// yesterday's tick of it is filed under yesterday (owner, 2026-12-08).
const everyDay = afterRestart.items.find((item) => item.label === "Added by the note");
if (!everyDay?.pinned || everyDay?.completed) {
  fail(`a new day did not untick the pinned task: ${JSON.stringify(everyDay)}`);
}
const yesterdayNote = path.join(vault, "done", `${finishedThread.date}.md`);
if (!existsSync(yesterdayNote) || !readFileSync(yesterdayNote, "utf8").includes("Added by the note")) {
  fail(`yesterday's tick of the pinned task was not filed under yesterday (${yesterdayNote})`);
}

// Third pass: the refresh button's own call clears everything ticked.
const third = runTray({ RIAH_TODO_TRAY_SHOT: path.join(dir, "note-3.png"), RIAH_TODO_TRAY_CLEAR: "1" });
if (!third.includes("TRAY_NOTE_OK")) fail(`the note failed on the clear pass: ${third || "(no output)"}`);
if (!/CLEARED [1-9]/.test(third)) fail(`"Clear completed tasks" cleared nothing: ${third}`);

const afterFiling = readPriorities({ sweep: false });
const leftBehind = afterFiling.items.filter((item) => item.completed);
if (leftBehind.length > 0) {
  fail(`"Clear completed tasks" left ticked items on the list: ${JSON.stringify(leftBehind.map((i) => i.label))}`);
}
if (!afterFiling.items.find((item) => item.label === "Added by the note")?.pinned) {
  fail("clearing took the pinned task off the list.");
}
if (afterFiling.items.find((item) => item.label === "Plan for tomorrow")?.section !== "today") {
  fail("the note did not roll yesterday's plan for tomorrow into today.");
}
if (!afterFiling.items.some((item) => item.label.startsWith("Call the accountant"))) {
  fail("filing took an item that was never ticked.");
}

const trailDir = path.join(vault, "done");
if (!existsSync(trailDir)) fail(`no vault trail folder at ${trailDir}`);
// Two dated notes: yesterday's (the pinned task's tick, filed when the day
// turned) and today's (the clear).
const notes = readdirSync(trailDir).filter((name) => name.endsWith(".md")).sort();
if (notes.length !== 2) fail(`expected yesterday's and today's notes in the vault, got ${JSON.stringify(notes)}`);
const trail = readFileSync(path.join(trailDir, notes[1]), "utf8");
if (!/^# Done - \d{4}-\d\d-\d\d/m.test(trail)) fail(`the vault note has no dated heading:\n${trail}`);
if (!trail.includes("Gumroad Shovels")) fail(`the vault note is missing a filed task:\n${trail}`);
if (!/^ {2}- \[x\] .*Deeper still$/m.test(trail)) {
  fail(`subtasks are not indented under their task in the vault note:\n${trail}`);
}

const filed = JSON.parse(readFileSync(path.join(dir, "today-filed.json"), "utf8"));
if (!filed.some((item) => item.label === "Step one" && item.parentId)) {
  fail("the JSON archive lost which task a filed step belonged to.");
}

// --- open work deep in a thread keeps the whole thread on the list ---
// Ticking a task no longer ticks its steps, so "task ticked, a step two levels
// down still open" is ordinary. Clearing must leave that thread alone.
const stamp = new Date().toISOString();
writeFileSync(file, JSON.stringify({
  date: new Date().toISOString().slice(0, 10),
  items: [
    { id: "L", label: "Launch", completed: true, completedAt: stamp },
    { id: "S", label: "Socials", completed: true, completedAt: stamp, parentId: "L" },
    { id: "T", label: "Post TikTok", completed: false, completedAt: null, parentId: "S" },
    { id: "D", label: "Done elsewhere", completed: true, completedAt: stamp },
    // Pinned and ticked: clearing must leave it (owner, 2026-12-08).
    { id: "P", label: "Pinned daily", completed: true, completedAt: stamp, pinned: true },
  ],
}, null, 2));
const fourth = runTray({ RIAH_TODO_TRAY_SHOT: path.join(dir, "note-4.png"), RIAH_TODO_TRAY_CLEAR: "1" });
if (!/CLEARED 1(?![0-9])/.test(fourth)) fail(`clearing should have taken only "Done elsewhere": ${fourth}`);
const deepKept = readPriorities({ sweep: false }).items.map((item) => item.label).sort();
if (JSON.stringify(deepKept) !== JSON.stringify(["Launch", "Pinned daily", "Post TikTok", "Socials"])) {
  fail(`clearing filed open work or a pinned task: ${JSON.stringify(deepKept)}`);
}
const pinKept = readPriorities({ sweep: false }).items.find((item) => item.label === "Pinned daily");
// Clearing keeps a pinned task, unticked for next time (owner, 2026-12-08).
if (!pinKept?.pinned || pinKept?.completed) fail(`clearing should keep the pinned task, unticked: ${JSON.stringify(pinKept)}`);

// --- an every-day (pinned) task shows on Tomorrow's page too ---
const beforeTomorrow = readFileSync(file, "utf8");
const fifth = runTray({ RIAH_TODO_TRAY_SHOT: path.join(dir, "note-5.png"), RIAH_TODO_TRAY_DAY: "tomorrow" });
if (!/rows=1\b/.test(fifth)) fail(`Tomorrow should show just the pinned task: ${fifth}`);
if (readFileSync(file, "utf8") !== beforeTomorrow) fail("looking at Tomorrow changed the list file.");

// --- right-click a task: Edit, and the days it can move to ---
// (owner, 2026-12-08: "I should be able to right-click on an item and change its day.")
writeFileSync(file, JSON.stringify({
  date: new Date().toISOString().slice(0, 10),
  items: [
    { id: "R1", label: "Move me", completed: false, completedAt: null, section: "today" },
    { id: "R2", label: "My step", completed: false, completedAt: null, parentId: "R1", section: "today" },
    { id: "R3", label: "Stay put", completed: false, completedAt: null, section: "today" },
  ],
}, null, 2));
const sixth = runTray({ RIAH_TODO_TRAY_SHOT: path.join(dir, "note-6.png"), RIAH_TODO_TRAY_ROWMENU: "1" });
const menuLine = sixth.split(/\r?\n/).find((line) => line.startsWith("ROWMENU "));
if (menuLine !== "ROWMENU id=R1 items=Edit|Move to Tomorrow|Move to Later") {
  fail(`the right-click menu should offer Edit, Tomorrow and Later for a Today task: ${menuLine || sixth}`);
}
const moved = readPriorities({ sweep: false }).items;
const sectionOf = (id) => moved.find((item) => item.id === id)?.section;
if (sectionOf("R1") !== "tomorrow" || sectionOf("R2") !== "tomorrow" || sectionOf("R3") !== "today") {
  fail(`Move to Tomorrow should move the task with its step and nothing else: ${JSON.stringify(moved)}`);
}

// The top right reads - ... x. The dash: hover names it, a click minimizes.
const seventh = runTray({ RIAH_TODO_TRAY_SHOT: path.join(dir, "note-7.png"), RIAH_TODO_TRAY_MINBTN: "1" });
const minLine = seventh.split(/\r?\n/).find((line) => line.startsWith("MINBTN "));
if (minLine !== "MINBTN state=Minimized tip=Minimize order=True") {
  fail(`the minimize button should say Minimize, minimize the note, and sit left of ... and x: ${minLine || seventh}`);
}
if (!seventh.includes("TRAY_NOTE_OK")) {
  fail(`the note should come back up after minimizing: ${seventh}`);
}

// The x quits the program, like any other window's x.
const eighth = runTray({ RIAH_TODO_TRAY_SHOT: path.join(dir, "note-8.png"), RIAH_TODO_TRAY_CLOSEBTN: "1" });
const closeLine = eighth.split(/\r?\n/).find((line) => line.startsWith("CLOSEBTN "));
if (closeLine !== "CLOSEBTN tip=Quit quitting=True") {
  fail(`the x should say Quit and quit the program: ${closeLine || eighth}`);
}

console.log(
  `TRAY_NOTE_SMOKE_OK add=true tick=true stamp=true read_back=true `
  + `subtasks=true own_tick=true pin=true day_arrows=true day_roll=true drag_reorder=true keep_ticked=true clear=true deep_open_kept=true pinned_unticked=true every_day=true day_ends_5am=true vault_trail=true row_menu=true min_button=true x_quits=true shot=${shot}`,
);
