# Riah To-Do

**Riah To-Do** is a free to-do list that lives where you already look. On Windows it opens as a small note with its own taskbar button. On a Mac it opens as the same-looking page in your browser. Click, write today's list, click away. Data stays in one local JSON file with optional Obsidian filing. Limitations: no cloud sync or accounts; the Windows note does not need Node, but the Mac/board page does.


<p align="center">
  <img src="docs/screenshots/note-dark.png" width="49%" alt="Riah To-Do — the note open on a Windows desktop, with its own taskbar button" />
  <img src="docs/screenshots/note-scrolling.png" width="49%" alt="Riah To-Do — a smaller note on the Tomorrow page" />
</p>

**The to-do list you'll actually open.**

On Windows it's a small note on your taskbar. On a Mac it is a page that looks the same. Write today's list, get on with it.

We all want to be organized. We've all downloaded twenty different to-do apps to prove it. And most of us never opened one of them twice. Not because we stopped caring, but because opening it was a chore.

This one lives where you already look. Checked-off tasks clear themselves, and land in your Obsidian vault (adjustable, of course). It's one small JSON file on your own PC.

<p align="center">
  <img src="docs/screenshots/joke-license.png" width="49%" alt="Riah To-Do — Renew my license: take a number, 87. They're on 12. Make a friend in line. Go to my new friend's wedding. They're on 31." />
  <img src="docs/screenshots/joke-garage.png" width="49%" alt="Riah To-Do — the Later page: clean out the garage, learn guitar (it's in the garage), park a car in the garage, return Steve's ladder (borrowed 2019)" />
</p>

**Free, and running in about a minute.**

## Quick start

**Windows 10 or 11**

1. Download the latest ZIP from [Releases](https://github.com/RiahStudio/riah-todo/releases), or use **Code → Download ZIP**.
2. Extract it somewhere you'll keep it — `Documents\Riah To-Do` is fine.
3. Double-click **`Start Riah To-Do.bat`**.

The note opens and gets its own taskbar button. Right-click that button → **Pin to taskbar** to keep it there.

To stop later: **`Stop Riah To-Do.bat`**. For every morning: put a shortcut to `Start Riah To-Do.bat` in `shell:startup`.

**Mac**

1. Same ZIP, extract it somewhere you'll keep it.
2. Install [Node.js 18+](https://nodejs.org) if you don't have it.
3. In Terminal: `chmod +x start.sh && ./start.sh`

The board opens in your browser. Same list, same type.

## Requirements

- **Windows** 10 or 11 — PowerShell 5.1 ships with Windows; nothing else to install for the note
- **macOS** — Node.js 18+ (the board is the app; there is no menu-bar note)
- **Node.js** 18+ is also optional on Windows, for the board page and the AI tools

No accounts with us. No sync. No telemetry.

## The note (Windows)

It's a regular program on the taskbar. Click its taskbar button (or the `–` at the top right) to tuck it away; click the button again to bring it back. Starting it a second time just brings the open one forward. The `x` quits it, like any other window.

- Drag the note to move it; drag an edge or corner to resize
- Drag the top or bottom edge to lock a height — then the list scrolls inside
- Top right: `–` minimizes; `⋯` holds Clear completed tasks, Sleeping, Finished tasks, the board, Settings and Quit; `x` quits
- Every small control says what it does when you hover it

## Using it

| You do | It does |
| --- | --- |
| Click `‹` `›` by the count (or Alt + ← →) | Switches between Today, Tomorrow and Later. What you add goes on the page you're looking at |
| Click the box | Ticks it off — or un-ticks it |
| Click the words | Edits them in place. Enter saves, Esc cancels |
| Right-click a row | A small menu: Edit, or move it to Today, Tomorrow or Later (its steps go with it) |
| Drag a row | Reorders among its siblings |
| Drag a task onto `‹` or `›` | Moves it to that day |
| Hover a task, click the pin | Makes it an every-day task: it sits at the top of Today, shows on Tomorrow too, and starts each day unticked. The pin only shows while you hover |
| Hover a row, click `+` | Starts a subtask (up to six levels) |
| Hover a row, click the moon | Sleeps it — off the list, not done. `⋯` → **Sleeping** to see and wake them |
| Type at the bottom, Enter | Adds an item |
| Hover a row, click the `x` | Removes it |
| `⋯` → **Clear completed tasks** | Clears everything ticked into Finished tasks (and your Obsidian vault, if set). A ticked pinned task stays on the list, unticked for next time |

Ticking a task ticks just that task; ticking its last open step finishes it too. Unfinished work carries over. Your day ends at 5 am, not midnight: then Tomorrow becomes Today, and every-day (pinned) tasks untick, with yesterday's tick saved to Finished tasks. Ticked tasks leave the list after two hours by default, or only when you clear them if you set that in **Settings** (`⋯` → Settings), where you can also point it at an Obsidian vault.

## The board

On a Mac this *is* the app (`./start.sh`). On Windows it's optional extra room: **`Open The Board.bat`**, or `npm start` then <http://127.0.0.1:8779>. Same list, more space, keyboard-friendly. Prefer the board if you use a screen reader — the Windows note is painted, not real controls.

## Privacy

- One JSON file on your own machine (`%APPDATA%\Riah To-Do\` on Windows, `~/Library/Application Support/Riah To-Do` on a Mac)
- Nothing leaves your machine
- No accounts, no sync, no telemetry

Point somewhere else with `RIAH_TODO_FILE` or `RIAH_TODO_DIR` — a synced folder works fine.

## Letting an AI set your list

```bash
npm install
node bin/todo-mcp-server.mjs
```

Five MCP tools write the same file, so the note updates a second later.

## Checking it still works

```bash
npm test
```

`npm run smoke:note` needs a real Windows desktop (see `RELEASE-CHECKLIST.md`).

## From the maker

This is a vibe-coded project — I'm not a real developer and probably won't become one. It's just something cool I wanted for myself, to make my life easier, so I made it. I would love feedback if it's not too technical or aggressive 😅.
Hope you guys like it!

## License

MIT — free to use, fork, and ship. Keep the license file. Bundled fonts are under the SIL Open Font License (see `assets/fonts/`).

Something wrong? Open an issue and attach `scratch/tray.log` from the app folder if you can.
