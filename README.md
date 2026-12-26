<p align="center">
  <img src="images/icon.png" width="112" height="112" alt="Qeepl app icon">
</p>

<h1 align="center">Qeepl</h1>

<p align="center">
  <b>A native macOS terminal app for running multiple Claude Code and Codex agents in parallel on one infinite canvas.</b><br>
  Terminals and task notes on a zoomable map. See which agent is working, done or waiting for you.
</p>

<p align="center">
  <a href="https://github.com/halinskiy/qeepl-updates/releases/latest"><b>Download for macOS</b></a>
  &nbsp;·&nbsp;
  <a href="https://qeepl-landing.empqwork.workers.dev">Website</a>
  &nbsp;·&nbsp;
  <a href="CHANGELOG.md">Changelog</a>
  &nbsp;·&nbsp;
  <a href="#faq">FAQ</a>
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-M1%20and%20newer-111111?style=flat-square">
  <a href="https://github.com/halinskiy/qeepl-updates/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/halinskiy/qeepl-updates?style=flat-square&label=release&color=2f6fdb"></a>
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/github/license/halinskiy/qeepl?style=flat-square"></a>
  <a href="https://github.com/halinskiy/qeepl/stargazers"><img alt="GitHub stars" src="https://img.shields.io/github/stars/halinskiy/qeepl?style=flat-square"></a>
</p>

<p align="center">
  <img src="images/hero.webp" width="860" alt="The Qeepl canvas zoomed out: twelve windows on a grid. Claude Code terminals that are working, done or asking a question, a diff, a test run, a terminal on a server, two notes with tasks, and the minimap in the corner">
</p>

## What it does

- Terminals and notes sit on one infinite canvas that you pan and zoom like a map. A terminal keeps its columns and rows at any zoom, so nothing reflows.
- Claude Code and Codex run in real terminals. A chip in the title bar shows whether an agent is working, done or waiting for you, and a red glow at the edge of the screen (Edge Glow in Settings) points toward the windows that need you.
- Questions and permission prompts from Claude Code, and polls from your notes, gather in one deck in the bottom left corner. You answer with a click, without looking for the window.
- Notes are task boards that you share with your agents. The agent marks the task it is on with a spinner and a time estimate, and asks you right in the note.
- Terminals survive Qeepl quitting, updating and crashing: a pty keeper holds every shell.
- Connect a second Mac and its terminals and notes appear on your canvas. Terminals on ssh hosts work too.
- Notes and windows can be shared as live web pages, through your own Cloudflare account.

## Works with Claude Code, Codex and MCP

- Any command line agent runs in a Qeepl terminal, as it would in any other terminal.
- Claude Code reports whether it is working, done or waiting through hooks that Qeepl adds to its settings. Claude Code and Codex also report it in the terminal output, so this works over ssh as well.
- Every Qeepl terminal has `qeeplctl` in its PATH, and Qeepl registers `qeeplctl mcp` as an MCP server for Claude Code and Codex.
- Through it agents open terminals and notes, read and type into other terminals, move and dock windows, and add tasks and polls. New windows open without moving your camera or taking your keyboard.
- Dock a note to a Claude Code terminal and the agent gets your answers from that note as soon as you send them.
- Qeepl installs a `qeepl` skill for Claude Code, so Claude can explain the app to someone who has just installed it.

## Requirements

- macOS 14 or later on an Apple Silicon Mac (M1 and newer).
- Signed with a Developer ID and notarized by Apple. Qeepl updates itself: a new version installs after a short pause in your typing, and the terminals keep running through the restart.
- Claude Code and Codex are optional: Qeepl is a terminal app on its own.
- Free. While Qeepl is in beta, the Pro features are open to everyone (see [Is it free?](#faq)).
- Open source under GPL-3.0, and it builds with `swift build` (see [Source code](#source-code)).

## Why Qeepl

I built Qeepl for my own work with several Claude Code and Codex agents at once. Once there are more than two or three of them, the hard part stops being the typing. It becomes knowing which agent has finished, which one is stuck on a question, and where its window went.

Zoom out on the canvas and you see all of your agents at once; zoom in and you are back in a normal terminal at full size.

## See it work

Claude, docked to a note, plans a release as tasks and works through them. Before the commit it asks you in the note: you answer from the card in the corner, and Claude commits on a new branch. The agent's work runs faster, as the caption marks.

<p align="center">
  <img src="images/demo.webp" width="860" alt="A Claude Code terminal docked to a note plans a release as tasks, works through them, asks before the commit in a poll, and commits on a new branch after the answer from the question card">
</p>

## Quick start

1. Download the latest `Qeepl-<version>.dmg` from [Releases](https://github.com/halinskiy/qeepl-updates/releases/latest) and move Qeepl to Applications.
2. Press ⌘N for a terminal and pick a preset with a number key: Claude, Codex or a plain shell.
3. Open a few more. Pinch, or scroll with ⌘ held, to zoom out; ⌘9 shows every window at once.
4. When an agent finishes or asks something, its title bar chip changes and its question lands in the deck in the bottom left corner. Answer there, or ⌘\` flies you to the next window.

## Keys

| Keys | What they do |
| --- | --- |
| ⌘N | New terminal, with your presets |
| ⌥⌘N | New note |
| ⌘F | Find a window by its title |
| ⌘\` and ⌘⇧\` | Fly to the next and previous window |
| ⌘9 | Show every window |
| ⌘0 | Back to 100% |
| ⌘ with scroll, or a pinch | Zoom to the pointer |
| ⌘Z and ⌘⇧T | Undo a move or a close, bring back the last closed window |
| ⌘, | Settings |
| ⌘/ | All the controls, in the app |

## Features

**Canvas**

- Two fingers pan, a pinch or Command with scroll zooms, and a double tap with two fingers shows every window and then returns to 100%.
- Windows sit in the cells of a grid and can be docked to each other. A docked group moves as one. The Nodes docking mode (Settings > Canvas > Docking) links any two windows wherever they stand, with a line through the gaps between them.
- ⌘F finds a window by its title, ⌘\` flies to the next window and ⌘9 shows them all.
- A minimap in the corner shows where you are among your windows. A click on it flies there.
- A window you have not used for a while falls asleep into a still picture (Settings > Sleep Idle Windows After), and Lock Window in its right-click menu puts it to sleep at once. A right click wakes it. A window that cannot come back says why on waking, with Close window.
- ⌘Z undoes moving and closing windows, and ⌘⇧T brings back the last closed one.
- A right click opens a small card menu at the pointer: on the empty canvas it makes a terminal or a note right there.
- Settings (⌘,) slide in as a panel at the right edge of the canvas.
- Profiles keep separate canvases that you switch between (File > Profile).
- There are only terminals and notes on the canvas. Pages and PDFs open in your Mac's own browser (`qeeplctl open <path or URL>`).

**Agents**

- ⌘N opens a terminal with your presets: Claude, Codex or any command, picked with a number key.
- An optional simple view (Settings > Simple Terminals) shows the conversation of Claude Code, Codex or the Antigravity CLI (`agy`) as clean text with the tool steps folded, while the input box stays the real terminal.
- A window's jobs chip names everything its agent is waiting on: a neighbour terminal, a note, a command on another Mac, background commands, Claude's own sub-agents.
- After the Mac itself restarts, Claude Code windows come back with `claude --resume`, and a Claude Code that was killed while Qeepl quit starts again by itself.

**Notes**

- A note with tasks shows as a board with the tabs Tasks, Done, Later and Notes, and finished tasks go to an archive sorted by date. A task opens in place with its conversation and a reply line. Edit as Text in the note's right-click menu shows the plain text, Show as Board brings the board back.
- Every task has a field for your answer. Agents ask with polls, and the options sit right in the note, so one click answers.
- Share a note as a web page that updates itself. Anyone with the link can read it and leave a comment. Sharing runs on your own Cloudflare account and is set up from Settings.
- Share windows, or the whole canvas, by link from the right-click menu. Guests watch them live in any browser and see everyone's pointers. A guest types into a terminal or edits a note only where you allow it, and nothing of the canvas is kept on the server.

**Other Macs, servers and your phone**

- A second Mac connects in Settings > Macs. Its windows stand at the same places on both Macs, which share one canvas. What you type in them runs on that Mac, and notes sync both ways. File > New Terminal On starts a terminal on the other Mac or on an ssh host. The two Macs pair once: both show the same 6-digit code, and after that they talk over an encrypted link with a key of their own.
- Claude Code on a server over ssh gets the simple view too. ⌘V pastes a picture or copied files to it: Qeepl puts them on the server and pastes their paths.
- The Telegram bot Dmitry Manager, which you create with `@BotFather` and connect in Settings, tells you when an agent waits while you are away from your Macs, and lets you answer from the chat.

## How it works

```mermaid
flowchart LR
    you["You"] --> canvas["Qeepl canvas<br/>one AppKit window over the desktop"]
    canvas --> terms["Terminals<br/>real shells in a pty"]
    canvas --> notes["Notes<br/>shared task lists"]
    keeper["pty-keeper<br/>holds every shell"] --- terms
    terms --> agents["Claude Code, Codex"]
    agents -->|hooks and terminal status| canvas
    agents -->|qeeplctl and MCP over a local socket| canvas
    canvas <-->|after you connect the Macs| other["Qeepl on your other Mac"]
```

The canvas is one AppKit scroll view, and zoom is the magnification of the whole world. That is why a terminal keeps its columns and rows at any zoom. Window positions are world coordinates, saved per profile in `~/Library/Application Support/Qeepl/` next to the control socket that `qeeplctl` and the MCP server talk to.

Shells are not started by Qeepl itself but by its pty keeper, a launchd job that runs Qeepl's own executable with `pty-keeper`. The keeper holds every pty, so quitting, updating or a crash of Qeepl leaves the shells running, and the next launch takes them back with the output they wrote in between.

## What leaves your Mac

| | What is sent | When |
| --- | --- | --- |
| Diagnostics | Crash reports, errors, counters and timings, the Mac model, the macOS version and the Mac's name. Never window titles, file paths, clipboard contents or keystrokes | Always, to Qeepl's own telemetry server |
| Updates | A request for the update feed on GitHub Pages and the download from GitHub Releases | When Qeepl looks for a new version |
| Your other Mac | Terminal output, what you type into its windows, notes | Only after you pair the Macs in Settings, directly between them over an encrypted link |
| Shared notes and windows | The text of a shared note, comments and who is viewing it. Pictures of the windows you share while guests watch, and the guests' pointers. While sharing is set up, a Mac you are using also tells your Worker once a minute that you are there, so the Telegram bot knows when you are away | Only for what you share, to your own Cloudflare Worker. Nothing of the canvas is kept there |
| Telegram | One line notices, and a screenshot of a window when you ask for one | Only if you set up the bot |
| License | Your license key and an install ID | Only when you enter a license key |

Your agents talk to their own providers directly: Qeepl runs them as ordinary programs and does not proxy that traffic.

## FAQ

<details>
<summary><b>Which agents does it work with?</b></summary>
<br>
Any command line agent. Claude Code and Codex get the most, as <a href="#works-with-claude-code-codex-and-mcp">Works with Claude Code, Codex and MCP</a> describes. The simple view, which shows an agent's conversation as clean text, also reads the Antigravity CLI (<code>agy</code>).
</details>

<details>
<summary><b>What happens to my terminals when Qeepl quits or updates?</b></summary>
<br>
They keep running. The pty keeper, a launchd job of Qeepl's own, holds every shell while Qeepl is closed, and the next launch picks them up with their output. Closing a window is what ends its shell.
</details>

<details>
<summary><b>Can I keep working in other apps under the canvas?</b></summary>
<br>
Yes, with the Empty background in Settings. The canvas is then fully transparent over your desktop: a click on an empty spot goes to the app below it, and Option with a click or a drag moves the canvas instead. With the Blur and Solid backgrounds the canvas keeps every click.
</details>

<details>
<summary><b>Do I need two Macs?</b></summary>
<br>
No. One Mac is the usual case. A second Mac only adds its terminals and notes to your canvas.
</details>

<details>
<summary><b>Is it free?</b></summary>
<br>
Qeepl has a Free plan and a Pro plan. Free is the canvas, terminals, notes and sleeping windows. Pro adds your own terminal presets, light and simple terminals, other Macs, the Telegram bot, note sharing and profiles. While Qeepl is in beta, Pro is open to everyone; the plan shows at the top of Settings.
</details>

<details>
<summary><b>Why only Apple Silicon and macOS?</b></summary>
<br>
Qeepl is a native AppKit app built for arm64 and macOS 14 or later. There is no Windows or Linux version.
</details>

## Feedback

Found a bug or missing something? [Open an issue](https://github.com/halinskiy/qeepl/issues/new/choose). Qeepl > About Qeepl shows your version; please add it, with your macOS version and what you did right before it happened.

## Source code

Qeepl is open source under the [GNU GPL v3](LICENSE). `Sources/Qeepl` is the app (Swift and AppKit), `Sources/qeeplctl` is the command line tool agents use to work with the canvas, and `Sources/PtyKeep` keeps terminals alive across restarts.

It builds with Swift 6.1 or later (Xcode 16.3+) on macOS 14 or later:

```sh
git clone https://github.com/halinskiy/qeepl.git
cd qeepl
swift build -c release
```

The Telegram bot is not part of the published source, so builds from here run without it. The signed app with automatic updates is on [Releases](https://github.com/halinskiy/qeepl-updates/releases/latest).

Copyright (C) 2026 Kostiantyn Halynskyi. Licensed under the GNU General Public License v3.0.
