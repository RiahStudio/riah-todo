// Subtasks, dragging, the filing window, and the vault trail.
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import {
  appendVaultTrail,
  childrenOf,
  descendantsOf,
  listDayKey,
  localDateKey,
  MAX_DEPTH,
  ops,
  readPriorities,
  readSettings,
  sweepCompleted,
  topLevel,
  writePriorities,
  writeSettings,
} from "../lib/store.mjs";

function scratch() {
  const dir = mkdtempSync(path.join(os.tmpdir(), "riah-todo-threads-"));
  process.env.RIAH_TODO_FILE = path.join(dir, "today.json");
  return process.env.RIAH_TODO_FILE;
}

test("a subtask sits directly under its task, whatever order the file is in", () => {
  const file = scratch();
  const first = ops.add("Ship the launch");
  ops.add("Call the bank");
  const parentId = first.items[0].id;
  ops.add("Write the email", { parentId });
  ops.add("Check the pricing page", { parentId });

  assert.deepEqual(readPriorities().items.map((item) => item.label), [
    "Ship the launch", "Write the email", "Check the pricing page", "Call the bank",
  ]);

  // Even if the file lands out of order, reading it threads it back.
  const raw = JSON.parse(readFileSync(file, "utf8"));
  raw.items.reverse();
  writeFileSync(file, JSON.stringify(raw));
  assert.deepEqual(readPriorities().items.map((item) => item.label), [
    "Call the bank", "Ship the launch", "Check the pricing page", "Write the email",
  ]);
});

test("a thread can keep nesting, and each item knows how deep it is", () => {
  scratch();
  // Sub-threads under sub-points are fine — the widget resizes.
  let list = ops.add("Ship the launch");
  let parentId = list.items[0].id;
  const labels = ["Write the email", "Draft the subject", "Try a shorter one", "Ask Zach"];
  for (const label of labels) {
    list = ops.add(label, { parentId });
    parentId = list.items.find((item) => item.label === label).id;
  }
  assert.deepEqual(list.items.map((item) => item.label), [
    "Ship the launch", ...labels,
  ], "the thread reads top down, deepest last");
  assert.deepEqual(list.items.map((item) => item.depth), [0, 1, 2, 3, 4]);
});

test("nesting stops at a readable depth instead of going for ever", () => {
  scratch();
  let list = ops.add("Level 0");
  let parentId = list.items[0].id;
  for (let level = 1; level <= MAX_DEPTH; level += 1) {
    list = ops.add(`Level ${level}`, { parentId });
    parentId = list.items.find((item) => item.label === `Level ${level}`).id;
  }
  assert.equal(list.items.at(-1).depth, MAX_DEPTH);
  assert.throws(() => ops.add("One too far", { parentId }), /as deep as it goes/);
});

test("a task cannot be moved inside its own thread", () => {
  scratch();
  const top = ops.add("Ship the launch").items[0];
  const mid = ops.add("Write the email", { parentId: top.id }).items[1];
  const deep = ops.add("Draft the subject", { parentId: mid.id }).items[2];

  assert.throws(() => ops.setParent(top.id, top.id), /its own subtask/);
  assert.throws(() => ops.setParent(top.id, mid.id), /inside its own thread/);
  assert.throws(() => ops.setParent(top.id, deep.id), /inside its own thread/);
  // And the list survived all that intact.
  assert.equal(readPriorities().items.length, 3);
});

test("a loop written into the file is broken, not obeyed", () => {
  const file = scratch();
  writeFileSync(file, JSON.stringify({
    date: localDateKey(),
    items: [
      { id: "a", label: "A", completed: false, parentId: "b" },
      { id: "b", label: "B", completed: false, parentId: "a" },
    ],
  }));
  const list = readPriorities();
  assert.equal(list.items.length, 2, "neither task is lost");
  assert.ok(list.items.some((item) => item.parentId === null), "the loop is cut");
});

test("moving a whole thread under another respects the depth limit", () => {
  scratch();
  // A three-deep thread...
  const top = ops.add("Thread top").items[0];
  const mid = ops.add("Middle", { parentId: top.id }).items[1];
  ops.add("Bottom", { parentId: mid.id });
  // ...and a chain to hang it off.
  let list = ops.add("Other");
  let deepest = list.items.find((item) => item.label === "Other").id;
  for (let level = 1; level <= MAX_DEPTH; level += 1) {
    list = ops.add(`Deep ${level}`, { parentId: deepest });
    deepest = list.items.find((item) => item.label === `Deep ${level}`).id;
  }
  assert.throws(() => ops.setParent(top.id, deepest), /deeper than/);
});

test("a subtask whose task vanished is promoted, not dropped", () => {
  const file = scratch();
  writeFileSync(file, JSON.stringify({
    date: localDateKey(),
    items: [{ id: "orphan", label: "Left behind", completed: false, parentId: "nobody" }],
  }));
  const list = readPriorities();
  assert.equal(list.items.length, 1);
  assert.equal(list.items[0].parentId, null);
});

test("ticking a task ticks that row only, and the last subtask finishes the task", () => {
  scratch();
  const parent = ops.add("Ship the launch").items[0];
  ops.add("Write the email", { parentId: parent.id });
  const both = ops.add("Check the pricing", { parentId: parent.id });
  const emailId = both.items.find((item) => item.label === "Write the email").id;
  const pricingId = both.items.find((item) => item.label === "Check the pricing").id;

  // Captain, 2026-12-08: "clicking a parent shouldn't automatically click the children".
  const parentOnly = ops.toggle(parent.id);
  assert.equal(parentOnly.items.find((item) => item.id === parent.id).completed, true);
  assert.equal(parentOnly.items.filter((item) => item.parentId === parent.id).some((item) => item.completed), false,
    "ticking the task leaves its steps open");

  const reopenedByHand = ops.toggle(parent.id);
  assert.equal(reopenedByHand.items.find((item) => item.id === parent.id).completed, false);

  ops.toggle(emailId);
  const lastStep = ops.toggle(pricingId);
  assert.equal(lastStep.items.find((item) => item.id === parent.id).completed, true,
    "ticking the last open subtask finishes the task");

  const oneOpen = ops.toggle(pricingId);
  assert.equal(oneOpen.items.find((item) => item.id === parent.id).completed, false,
    "un-ticking that step takes back the finish it caused");
  assert.equal(oneOpen.items.find((item) => item.id === emailId).completed, true,
    "and leaves the other step alone");
});

test("un-ticking a step never takes back a tick given to the task by hand", () => {
  scratch();
  const parent = ops.add("Ship the launch").items[0];
  const step = ops.add("Write the email", { parentId: parent.id }).items[1];
  ops.toggle(step.id); // finishes the task too
  ops.toggle(step.id); // takes that back
  ops.toggle(parent.id); // he ticks the task himself
  ops.toggle(step.id);
  const reopened = ops.toggle(step.id);
  assert.equal(reopened.items.find((item) => item.id === parent.id).completed, true,
    "his own tick on the task stays");
});

test("a pinned task leads its group, and a step cannot be pinned", () => {
  scratch();
  ops.add("First");
  const second = ops.add("Second").items[1];
  const pinned = ops.setPinned(second.id, true);
  assert.deepEqual(pinned.items.map((item) => item.label), ["Second", "First"]);
  assert.equal(pinned.items[0].pinned, true);
  const ticked = ops.toggle(second.id);
  assert.equal(ticked.items[0].pinned, true, "ticking a pinned task does not unpin it");
  const step = ops.add("A step", { parentId: second.id }).items.find((item) => item.label === "A step");
  assert.throws(() => ops.setPinned(step.id, true), /Only a task/);
  const unpinned = ops.setPinned(second.id, false);
  assert.equal(unpinned.items.find((item) => item.id === second.id).pinned, false);
});

test("removing a task takes its subtasks with it", () => {
  scratch();
  const parent = ops.add("Ship the launch").items[0];
  ops.add("Write the email", { parentId: parent.id });
  ops.add("Call the bank");
  assert.deepEqual(ops.remove(parent.id).items.map((item) => item.label), ["Call the bank"]);
});

test("the cap counts tasks, not rows, and sits far out of the way", () => {
  scratch();
  const first = ops.add("Task 1").items[0];
  for (let i = 2; i <= 40; i += 1) ops.add(`Task ${i}`);
  const withChild = ops.add("A step", { parentId: first.id });
  assert.equal(topLevel(withChild).length, 40, "forty tasks is fine");
  assert.equal(childrenOf(withChild, first.id).length, 1, "and subtasks do not count against them");
});

test("dragging a task above another moves its subtasks with it", () => {
  scratch();
  ops.add("First");
  const second = ops.add("Second").items[1];
  ops.add("A step", { parentId: second.id });
  const all = ops.add("Third");
  const firstId = all.items.find((item) => item.label === "First").id;

  assert.deepEqual(ops.moveBefore(second.id, firstId).items.map((item) => item.label),
    ["Second", "A step", "First", "Third"]);
  assert.deepEqual(ops.moveBefore(second.id, null).items.map((item) => item.label),
    ["First", "Third", "Second", "A step"]);
});

test("settings default to the behaviour from before settings existed", () => {
  scratch();
  assert.deepEqual(readSettings(), { fileAfterMinutes: 120, vaultPath: "", vaultSubfolder: "" });
});

test("the filing window is configurable, and never means never", () => {
  const file = scratch();
  const settingsFile = path.join(path.dirname(file), "settings.json");
  const old = new Date(Date.now() - 30 * 60 * 1000).toISOString();
  const seed = () => writePriorities({
    date: localDateKey(),
    items: [{ id: "a", label: "Ticked half an hour ago", completed: true, completedAt: old }],
  });

  seed();
  assert.equal(readPriorities().items.length, 1, "two hours by default, so it is still there");

  writeSettings({ fileAfterMinutes: 15 }, { file: settingsFile });
  seed();
  assert.equal(readPriorities().items.length, 0, "fifteen minutes, so it is filed");

  writeSettings({ fileAfterMinutes: "never" }, { file: settingsFile });
  seed();
  assert.equal(readPriorities().items.length, 1, "never means never");
  assert.equal(readSettings().fileAfterMinutes, null);
});

test("filing zero minutes files a tick immediately", () => {
  const file = scratch();
  writeSettings({ fileAfterMinutes: 0 }, { file: path.join(path.dirname(file), "settings.json") });
  writePriorities({
    date: localDateKey(),
    items: [{ id: "a", label: "Just ticked", completed: true, completedAt: new Date().toISOString() }],
  });
  assert.equal(readPriorities().items.length, 0);
});

test("a task is not filed while one of its subtasks is still open", () => {
  const longAgo = new Date(Date.now() - 5 * 60 * 60 * 1000).toISOString();
  const list = {
    date: localDateKey(),
    items: [
      { id: "p", label: "Ship the launch", completed: true, completedAt: longAgo, parentId: null },
      { id: "c", label: "Still to do", completed: false, completedAt: null, parentId: "p" },
    ],
  };
  assert.deepEqual(sweepCompleted(list, Date.now(), 2 * 60 * 60 * 1000), []);
  assert.equal(list.items.length, 2);
});

test("filing a task files its subtasks with it", () => {
  const longAgo = new Date(Date.now() - 5 * 60 * 60 * 1000).toISOString();
  const list = {
    date: localDateKey(),
    items: [
      { id: "p", label: "Ship the launch", completed: true, completedAt: longAgo, parentId: null },
      { id: "c", label: "Write the email", completed: true, completedAt: longAgo, parentId: "p" },
      { id: "o", label: "Untouched", completed: false, completedAt: null, parentId: null },
    ],
  };
  const removed = sweepCompleted(list, Date.now(), 2 * 60 * 60 * 1000);
  assert.deepEqual(removed.map((item) => item.id), ["p", "c"]);
  assert.deepEqual(list.items.map((item) => item.id), ["o"]);
});

test("the vault trail is a dated markdown file, indented under its task", () => {
  const file = scratch();
  const vault = path.join(path.dirname(file), "vault");
  const settings = { fileAfterMinutes: 120, vaultPath: vault, vaultSubfolder: "done" };
  const at = new Date("2026-07-28T12:00:00.000Z");

  const written = appendVaultTrail([
    { id: "p", label: "Ship the launch", completed: true, completedAt: "2026-07-28T09:05:00.000Z", parentId: null },
    { id: "c", label: "Write the email", completed: true, completedAt: "2026-07-28T09:06:00.000Z", parentId: "p" },
  ], settings, at);

  assert.ok(written, "it returns the file it wrote");
  const text = readFileSync(written, "utf8");
  assert.match(text, /^# Done - \d{4}-\d\d-\d\d$/m);
  assert.match(text, /^- \[x\] \d\d:\d\d Ship the launch$/m);
  assert.match(text, /^ {2}- \[x\] \d\d:\d\d Write the email$/m);

  // A deep thread reads in the vault the way it reads on the note. Filing it
  // flat would put a sixth-level step level with its task.
  const deep = appendVaultTrail([
    { id: "1", label: "Riah Money", completed: true, completedAt: "2026-07-28T09:05:00.000Z", parentId: null },
    { id: "2", label: "Pricing", completed: true, completedAt: "2026-07-28T09:06:00.000Z", parentId: "1" },
    { id: "3", label: "Ask the accountant", completed: true, completedAt: "2026-07-28T09:07:00.000Z", parentId: "2" },
    { id: "4", label: "Book the call", completed: true, completedAt: "2026-07-28T09:08:00.000Z", parentId: "3" },
  ], settings, at);
  const nested = readFileSync(deep, "utf8");
  assert.match(nested, /^- \[x\] \d\d:\d\d Riah Money$/m);
  assert.match(nested, /^ {2}- \[x\] \d\d:\d\d Pricing$/m);
  assert.match(nested, /^ {4}- \[x\] \d\d:\d\d Ask the accountant$/m);
  assert.match(nested, /^ {6}- \[x\] \d\d:\d\d Book the call$/m);

  appendVaultTrail([
    { id: "x", label: "Call the bank", completed: true, completedAt: "2026-07-28T10:00:00.000Z", parentId: null },
  ], settings, at);
  const after = readFileSync(written, "utf8");
  assert.match(after, /Ship the launch/, "a second filing appends rather than replacing the day");
  assert.match(after, /Call the bank/);
});

test("a vault that is not set, or has moved, costs nothing", () => {
  scratch();
  const done = [{ id: "a", label: "Done", completed: true, completedAt: null, parentId: null }];
  assert.equal(appendVaultTrail(done, { vaultPath: "", vaultSubfolder: "" }), null);
  assert.equal(appendVaultTrail(done, { vaultPath: "\u0000not a path", vaultSubfolder: "" }), null);
});

test("ticking a deep task leaves everything beneath it open", () => {
  scratch();
  const top = ops.add("Ship the launch").items[0];
  const mid = ops.add("Write the email", { parentId: top.id }).items[1];
  ops.add("Draft the subject", { parentId: mid.id });
  const list = ops.add("Pick a send time", { parentId: mid.id });
  const deepIds = descendantsOf(list, mid.id).map((item) => item.id);
  assert.equal(deepIds.length, 2);

  const afterMid = ops.toggle(mid.id);
  assert.equal(afterMid.items.find((item) => item.id === mid.id).completed, true);
  assert.ok(
    afterMid.items.filter((item) => deepIds.includes(item.id)).every((item) => !item.completed),
    "its own steps stay open",
  );
  assert.equal(afterMid.items.find((item) => item.id === top.id).completed, true,
    "the task above it is finished, since that was its only branch");
});

test("finishing the last deep step finishes each task above it, and un-ticking takes that back", () => {
  scratch();
  const top = ops.add("Ship the launch").items[0];
  const mid = ops.add("Write the email", { parentId: top.id }).items[1];
  const deep = ops.add("Draft the subject", { parentId: mid.id }).items[2];

  const done = ops.toggle(deep.id);
  assert.equal(done.items.find((item) => item.id === mid.id).completed, true);
  assert.equal(done.items.find((item) => item.id === top.id).completed, true);
  const reopened = ops.toggle(deep.id);
  assert.equal(reopened.items.find((item) => item.id === deep.id).completed, false);
  assert.equal(reopened.items.find((item) => item.id === mid.id).completed, false,
    "its parent reopened");
  assert.equal(reopened.items.find((item) => item.id === top.id).completed, false,
    "and so did the top of the thread");
});

test("removing a task takes the whole thread beneath it", () => {
  scratch();
  const top = ops.add("Ship the launch").items[0];
  const mid = ops.add("Write the email", { parentId: top.id }).items[1];
  ops.add("Draft the subject", { parentId: mid.id });
  ops.add("Call the bank");
  assert.deepEqual(ops.remove(top.id).items.map((item) => item.label), ["Call the bank"]);
});

test("a deep task is not filed while anything under it is still open", () => {
  const longAgo = new Date(Date.now() - 5 * 60 * 60 * 1000).toISOString();
  const list = {
    date: localDateKey(),
    items: [
      { id: "a", label: "Top", completed: true, completedAt: longAgo, parentId: null },
      { id: "b", label: "Middle", completed: true, completedAt: longAgo, parentId: "a" },
      { id: "c", label: "Still going", completed: false, completedAt: null, parentId: "b" },
    ],
  };
  assert.deepEqual(sweepCompleted(list, Date.now(), 2 * 60 * 60 * 1000), [],
    "nothing may be filed while work remains three levels down");
  assert.equal(list.items.length, 3);
});

test("filing a finished thread files all of it, at any depth", () => {
  const longAgo = new Date(Date.now() - 5 * 60 * 60 * 1000).toISOString();
  const list = {
    date: localDateKey(),
    items: [
      { id: "a", label: "Top", completed: true, completedAt: longAgo, parentId: null },
      { id: "b", label: "Middle", completed: true, completedAt: longAgo, parentId: "a" },
      { id: "c", label: "Deep", completed: true, completedAt: longAgo, parentId: "b" },
      { id: "d", label: "Untouched", completed: false, completedAt: null, parentId: null },
    ],
  };
  const removed = sweepCompleted(list, Date.now(), 2 * 60 * 60 * 1000);
  assert.deepEqual(removed.map((item) => item.id), ["a", "b", "c"]);
  assert.deepEqual(list.items.map((item) => item.id), ["d"]);
});

test("a step reorders among its own siblings without leaving the thread", () => {
  scratch();
  const top = ops.add("Ship the launch").items[0];
  ops.add("Step A", { parentId: top.id });
  ops.add("Step B", { parentId: top.id });
  ops.add("Step C", { parentId: top.id });
  let list = ops.add("Call the bank");

  const byLabel = (l) => list.items.find((item) => item.label === l);
  assert.deepEqual(list.items.map((i) => i.label),
    ["Ship the launch", "Step A", "Step B", "Step C", "Call the bank"]);

  // Drag C above A.
  list = ops.moveBefore(byLabel("Step C").id, byLabel("Step A").id);
  assert.deepEqual(list.items.map((i) => i.label),
    ["Ship the launch", "Step C", "Step A", "Step B", "Call the bank"],
    "the step moved within its thread, and the thread stayed put");
  assert.ok(list.items.filter((i) => i.parentId === top.id).length === 3,
    "all three are still steps of the same task");

  // And to the end of its own siblings, not the end of the list.
  list = ops.moveBefore(list.items.find((i) => i.label === "Step C").id, null);
  assert.deepEqual(list.items.map((i) => i.label),
    ["Ship the launch", "Step A", "Step B", "Step C", "Call the bank"],
    "it lands last among its siblings, still inside the thread");
});

test("reordering a step carries its own sub-thread with it", () => {
  scratch();
  const top = ops.add("Ship the launch").items[0];
  const a = ops.add("Step A", { parentId: top.id }).items[1];
  ops.add("Under A", { parentId: a.id });
  let list = ops.add("Step B", { parentId: top.id });

  const bId = list.items.find((i) => i.label === "Step B").id;
  list = ops.moveBefore(bId, a.id);
  assert.deepEqual(list.items.map((i) => i.label),
    ["Ship the launch", "Step B", "Step A", "Under A"],
    "B moved above A, and A kept its own child underneath it");
});

test("clearing completed never files open work, however deep, and never strands a step", () => {
  scratch();
  const launch = ops.add("Launch").items[0];
  const socials = ops.add("Socials", { parentId: launch.id }).items.find((i) => i.label === "Socials");
  const tiktok = ops.add("Post TikTok", { parentId: socials.id }).items.find((i) => i.label === "Post TikTok");
  ops.add("Done elsewhere");
  const doneElsewhere = readPriorities({ sweep: false }).items.find((i) => i.label === "Done elsewhere");
  ops.toggle(launch.id);
  ops.toggle(socials.id);
  ops.toggle(doneElsewhere.id);
  const after = ops.clearCompleted();
  const labels = after.items.map((i) => i.label);
  assert.deepEqual(labels, ["Launch", "Socials", "Post TikTok"], "the thread with open work stays whole");
  assert.equal(after.items.find((i) => i.id === tiktok.id).parentId, socials.id, "the open step keeps its place");
  assert.equal(after.items.find((i) => i.id === tiktok.id).completed, false);
});

test("clearing completed keeps a pinned task but unticks it, files the tick, and clears its finished steps", () => {
  const file = scratch();
  const daily = ops.add("Daily check-in").items[0];
  const step = ops.add("Inbox zero", { parentId: daily.id }).items.find((i) => i.label === "Inbox zero");
  ops.add("One-off");
  const oneOff = readPriorities({ sweep: false }).items.find((i) => i.label === "One-off");
  ops.setPinned(daily.id, true);
  ops.toggle(step.id); // its only step done, so the pinned task finishes too
  ops.toggle(oneOff.id);
  assert.equal(readPriorities({ sweep: false }).items.find((i) => i.id === daily.id).completed, true);
  const after = ops.clearCompleted();
  assert.deepEqual(after.items.map((i) => i.label), ["Daily check-in"], "the pinned task stays; the rest clears");
  const kept = after.items[0];
  assert.equal(kept.pinned, true, "still pinned");
  assert.equal(kept.completed, false, "unticked, ready for next time");
  const filed = JSON.parse(readFileSync(path.join(path.dirname(file), "today-filed.json"), "utf8"));
  assert.deepEqual(filed.map((i) => i.label).sort(), ["Daily check-in", "Inbox zero", "One-off"],
    "its tick is saved with everything else that was cleared");
  const again = ops.clearCompleted();
  assert.deepEqual(again.items.map((i) => i.label), ["Daily check-in"], "a second clear leaves it too");
  const filedAgain = JSON.parse(readFileSync(path.join(path.dirname(file), "today-filed.json"), "utf8"));
  assert.equal(filedAgain.length, 3, "an unticked pinned task files nothing");
});

test("his day ends at 5 am: 4:59 is still yesterday, 5:00 is the new day", () => {
  assert.equal(listDayKey(new Date(2026, 11, 9, 4, 59)), "2026-12-08");
  assert.equal(listDayKey(new Date(2026, 11, 9, 5, 0)), "2026-12-09");
  assert.equal(listDayKey(new Date(2026, 11, 8, 23, 30)), "2026-12-08");
});

test("a new day unticks every-day (pinned) tasks and files the tick under yesterday", () => {
  const file = scratch();
  const settingsFile = path.join(path.dirname(file), "settings.json");
  const vault = mkdtempSync(path.join(os.tmpdir(), "riah-todo-vault-"));
  writeSettings({ fileAfterMinutes: null, vaultPath: vault, vaultSubfolder: "" }, { file: settingsFile });
  const stamp = "2020-03-02T10:00:00.000Z";
  writeFileSync(file, JSON.stringify({
    date: "2020-03-02",
    items: [
      { id: "p", label: "Pick my top goals", completed: true, completedAt: stamp, pinned: true, section: "today" },
      { id: "o", label: "One-off done", completed: true, completedAt: stamp, section: "today" },
      { id: "t", label: "Planned for tomorrow", completed: false, section: "tomorrow" },
    ],
  }));
  const list = readPriorities({ settings: readSettings({ file: settingsFile }) });
  const byLabel = Object.fromEntries(list.items.map((i) => [i.label, i]));
  assert.equal(byLabel["Pick my top goals"].completed, false, "the every-day task starts the day fresh");
  assert.equal(byLabel["Pick my top goals"].pinned, true);
  assert.equal(byLabel["One-off done"].completed, true, "an ordinary tick waits for a clear");
  assert.equal(byLabel["Planned for tomorrow"].section, "today", "tomorrow became today");
  const filed = JSON.parse(readFileSync(path.join(path.dirname(file), "today-filed.json"), "utf8"));
  assert.deepEqual(filed.map((i) => i.label), ["Pick my top goals"]);
  const note = readFileSync(path.join(vault, "2020-03-02.md"), "utf8");
  assert.match(note, /Pick my top goals/, "filed under the day it was ticked");
  const saved = JSON.parse(readFileSync(file, "utf8"));
  assert.equal(saved.date > "2020-03-02", true, "the file now carries the new day");
  assert.equal(saved.items.find((i) => i.id === "p").completed, false);
  // Reading again does not file it twice.
  readPriorities({ settings: readSettings({ file: settingsFile }) });
  assert.equal(JSON.parse(readFileSync(path.join(path.dirname(file), "today-filed.json"), "utf8")).length, 1);
});

test("pinning a task planned for tomorrow makes it an every-day task on Today", () => {
  scratch();
  const later = ops.add("Stretch", { section: "tomorrow" }).items.find((i) => i.label === "Stretch");
  assert.equal(later.section, "tomorrow");
  const pinned = ops.setPinned(later.id, true).items.find((i) => i.id === later.id);
  assert.equal(pinned.section, "today");
  assert.equal(pinned.pinned, true);
});
