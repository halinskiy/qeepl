# Changelog

What's New in English. Each item starts with a short sentence about what changed for the person; earlier releases are in the Russian changelog only.

## 0.4.526

- Pairing two Macs: both show the 6-digit code large and on its own, and the Mac that connects asks in a window with Cancel as the default instead of a toast.
- A Mac whose key is turned down no longer starts pairing by itself: it says so and offers Pair Again, and the old key stays until the new pairing is done. When a Mac is already allowed, the question says which one a new pairing replaces.
- After three refused or abandoned pairings in ten minutes, Qeepl asks about no new Mac for ten minutes. Devices holding connections open can no longer keep your own Mac out.
- If the port for the other Mac is briefly taken, Qeepl tries it again before using another one, and pairing no longer hangs when it cannot listen. "Older Qeepl" shows only for a real older Qeepl, not a slow Mac.
- A broken window frame or gap from the other Mac no longer ends Qeepl, also at launch.
- Opening a terminal no longer waits behind a slow terminal keeper, and an agent's Stop or Notification is not lost while Qeepl is busy.
- A Keychain that was locked or refused no longer turns note sharing off until restart. New Profile keeps the left profile's docks with the other Mac's windows. Prompt marks keep their times when a transcript is only touched.
- A toast's button under the pointer darkens in the toast's own colour instead of melting into it.
- Note tabs show their name under the pointer only when it is cut.
- Edits a guest makes through a share link leave a "(web)" line under the task, and agents see them as the guest's, not yours.
- Paths in notes and Open on link cards never start a program, and cards open only web and mail links. Location and Java Web Start files show in Finder.
- The Telegram bot's owner and the map's write key are kept in the Keychain. Agents can no longer turn on Allow Other Macs through settings: `qeeplctl remote-allow` asks you on screen.
- The Telegram map server limits and size-checks the Mac's calls.

## 0.4.525

- Qeepl on two Macs now talks over an encrypted link with its own key for each pair of Macs. Update both Macs: a Mac with an older Qeepl cannot connect, and Qeepl says so.
- The first connection after the update pairs the two Macs once: both show the same 6-digit code; check it, press Pair on the Mac that connects and Allow on the other. Macs allowed before show "Needs pairing again" in Settings until then.
- The menu at the pointer closes when Settings, What's New or the menu bar opens.
- The pairing alert for another Mac defaults to Deny and no longer jumps in front of other apps. Settings lists the Macs allowed to connect, with Remove.
- Agents need a yes on screen before turning on remote access, connecting to another Mac or setting up the Telegram bot.
- Comments from a shared note page are marked as a guest's: they never count as your answer and never wake the agent.
- A canvas link ends by itself after 24 hours, and a guest can no longer write note markers or change lines hidden from them.
- Links to apps and scripts show them in Finder instead of running them. Files copied from the other Mac or a server are marked as downloaded.
- Tokens, keys and Telegram file links never reach the log, and telemetry carries no paths or names. The note share key is kept in the Keychain.
- The canvas map in Telegram opens only for the bot's owner, and its snapshot is gone after 10 minutes.
- Windows from the other Mac land on their cells after either Mac changes Window Gap, and both Macs settle on one docking mode and gap.
- Idle terminals running a dev server or a script no longer go to sleep.
- Quit and update restart no longer hang when a terminal floods output. Opening a terminal waits at most 2 seconds for a slow terminal keeper.
- A broken session file is kept aside and its previous copy loads instead of an empty canvas. A new profile gets its own window ids, so notes and history stay apart.
- Broken numbers, repeated windows or bad lines from the other Mac are dropped and logged without their content instead of crashing Qeepl.
- The simple view keeps a prompt with a large screenshot and copies emoji whole. Select All in Claude's input copies wrapped lines as one line.
- An answer picked on a question card is sent only while the terminal still asks the same question.
- Comments posted on a shared note at the same moment all stay, and two board tasks with the same words are two cards.
- When a dock holds a window's size, the whole dock turns coral again, not only its knob.

## 0.4.524

- Guests of a shared canvas no longer read a window's history unless Scroll Back is switched on in Settings.

## 0.4.523

- The other Mac's windows stay in their cells while Window Gap is dragged here; before, they jumped a cell or two at every step.

## 0.4.522

- Settings has an Appearance section in place of Theme: Color Theme, Background with Wallpaper, Loading Screen with Animation, and Highlight Working.

## 0.4.521

- Hover hints are Qeepl's own: the terminal font in regular weight on a small card like the menus, right at the pointer and following it.
- A grey menu item says why at once ("Canvas Sharing is off"); close buttons, Send and numbers wait a moment, so nothing flickers on the way past.

## 0.4.520

- The subtitle in the Settings and What's New headers sits closer to the title.

## 0.4.519

- Canvas Sharing is now its own row in Integrations. Until it is on, Share Window is grey and says where to turn it on.
- Choose what guests may do on a shared canvas: type in terminals, edit notes, scroll back, see your pointer.
- Settings pages no longer repeat the status above each row.

## 0.4.518

- Setting up note sharing and the Telegram bot is now three rows, like the rest of Settings: open the page, paste the token, connect. Each step shows its own button or a check, and progress shows right in the row.

## 0.4.517

- Hold the middle mouse button to pan the canvas from anywhere, over windows too.

## 0.4.516

- The Nodes gap goes from 40 to 88 pt, with the old 64 pt in the middle.

## 0.4.515

- The bot takes videos and any files, not only photos: a video comes to the agent with a picture of its frames, and an album comes as one message.
- Photos and files for an agent on the other Mac reach it: the file goes to that Mac first.

## 0.4.514

- Window Gap works in Nodes docking: there it sets the Nodes gap, 40 to 128 pt, and Default keeps a gap of its own.

## 0.4.513

- In Nodes, a note linked to a window of the other Mac stays linked through a restart of Qeepl or a dropped connection.

## 0.4.512

- Words for an agent on a Mac that is offline wait in the bot: Send again and Don't send under "Can't reach", and once that Mac is back the bot asks again with a Send button.
- The bot's chat keeps one window: an agent's answer takes the place of what was there, and the next command shows in its place. Write under an answer tells you over the chat where your words go.
- The bot's description in Telegram is in the bot's language.

## 0.4.508

- A cleanup inside, Qeepl works as before. Code it no longer used is gone: the typing guess in mirrors of another Mac, the folded task list with Show more on the board, and two dozen functions nothing called. The app builds without compiler warnings.

## 0.4.507

- A sleeping window whose ssh the network cut wakes with the failure card too: the waking animation ends with "The connection to the server broke" and ssh's last words. Your own exit from a server is no failure.

## 0.4.506

- A sleeping window whose agent cannot come back wakes with the failure card: its waking animation plays, then shows why (the conversation is gone, or the agent ended when the window fell asleep) with Close window. Before, such a window woke as a bare shell with no word.

## 0.4.505

- When a terminal cannot come up, each waking animation ends in its own way: the moon dims to a red crescent, the auroras redden and fade, the waves draw back to a red strip, the letters redden and fall, the checklist puts a red cross on its step. The reason and Close window stand under the words. Orbit stays as it was.
- The log names the window that makes a zoom out slow, so it can be fixed next.

## 0.4.504

- A toast rises from its pixels at once: it no longer shows itself for a moment and fades out before the pixels come.

## 0.4.503

- Qeepl no longer updates itself while the Mac is overloaded: it waits until the load calms down.
- On a busy Mac Qeepl waits longer for the terminals it kept through a restart, so working agents are no longer started anew.
- A terminal that is slow to start no longer shows "did not start" with Close window: the waking screen waits, and after a while the terminal itself shows.

## 0.4.502

- An agent's answer in Telegram goes away as soon as you write back to that agent; words to another agent leave it.
- Words from Telegram reach the agent with a short [Telegram] mark instead of a long line of rules.
- The toast's words stand closer to the tick and right in the middle of the capsule.

## 0.4.501

- The Telegram bot sends the agent's answer as text once it finishes the task you gave it from the phone: Got it takes the answer away, Write and Screenshot work as before.

## 0.4.500

- A terminal whose program cannot come up now says why: the loading ring turns red, the words become the reason, and one button closes the window.
- Zooming no longer waits for the canvas's own drawing: it pauses while your fingers are on the trackpad.

## 0.4.499

- Toasts are a capsule of square pixels in a pale colour with dark words: the pixels rise out of the light, close up and fall back when the toast goes.
- Docking shows a link in its toast, undocking the link pulled apart.

## 0.4.498

- Undocking says so with a short toast too, and a dock made on the other Mac's windows shows its toast where you clicked.
- Docked agents hand a task over whole and answer it in one go; files of the other Mac are read there over ssh, not copied.

## 0.4.497

- A Claude that cannot start is no longer restarted over and over: at most three times in ten minutes, never in a locked window or without its conversation.

## 0.4.496

- A new Codex opens empty after it updates itself, not with an older conversation.
- The simple view of Codex 0.180 follows the right conversation and shows its start-up choices whole.

## 0.4.495

- A note line no longer jumps while you type its first letter.
- A window title is no longer cut short when it gets longer.

## 0.4.494

- Pasting a big picture into a terminal of the other Mac no longer stalls both Macs.

## 0.4.493

- Every task is on the board: no Show more or Collapse, the board scrolls.

## 0.4.492

- A window of the other Mac no longer jumps back after a swap.
- In Default a link holds only while its windows touch: a pair apart is removed and draws no line.
- Option+Delete deletes a word with Claude's box up over the conversation too.

## 0.4.491

- Toasts are short, and no toast is wider than 460 pt.

## 0.4.490

- The note board's For the agent tab is now called Notes, on the shared page too.

## 0.4.489

- Switching the docking mode is smoother, and the seam turns into a line both ways.
- Back in Default, links between windows that do not touch are removed; Undo brings them back in Nodes.

## 0.4.488

- The toast on connecting to the other Mac is short: just its name.

## 0.4.487

- Switching the docking mode, a seam draws in to a drop and stretches into a line, and back, on a little spring.

## 0.4.486

- Windows of the other Mac no longer fly off for a moment when the docking mode changes.
- The ends of a Nodes line grow under the pointer and can be carried to another terminal; let go over nothing, the link is removed.
- The terminal a line is drawn to lights up.
- A click on a line offers a cross that removes it.
- The plus for a new line shows when zoomed much further out, and a line drawn to the edge of the screen moves the canvas.
- Lines run down the middle of the gap and under the docking buttons.
- Toasts stay 2 seconds longer, with no tooltip.

## 0.4.485

- The window gap is shared by both Macs as well.

## 0.4.484

- The docking mode is shared by both Macs: switching it on one switches the other, and both part their windows by the same cells.

## 0.4.483

- A click on a sent prompt's quote goes to the words it replied to and lights them a moment.

## 0.4.482

- Text copied from a Claude window keeps the empty line between paragraphs.
- The docking mode Adjacent is now called Default.

## 0.4.481

- Nodes stays off while the other Mac's windows are on the canvas: they could end up far away from this Mac's windows.

## 0.4.480

- New docking mode, Nodes: link any two windows wherever they stand. Settings, Canvas, Docking.
- In Nodes the windows move apart, and each link is a line through the gaps between them. Drag from the plus that appears beside a window's edge to another window.
- Linked windows move one at a time in Nodes, and their lines follow.

## 0.4.479

- When Claude asks something before it loads a conversation ("Resume this conversation?"), the question shows in the window at once. The loading screen used to cover it.
- Question cards show the whole question, not just its last line.

## 0.4.478

- Let a guest of a shared canvas type into a terminal: right-click the shared terminal and choose their name. One guest, one window, off until you allow it.
- Their name stays in the window's header while they can type; click it to stop. It also ends when they leave, when your screen locks, or after 30 minutes without a key.
- Codex limits under its box turn yellow, orange and red as they run out, like Claude's.

## 0.4.477

- A terminal that is waking up shows a loading screen with what it waits for, step 1 to 3, and it goes the moment the program is ready. Windows of your other Mac show it too. Esc takes it away.
- Settings > Terminals: turn Loading Screen on or off, and pick one of eleven under Animation.

## 0.4.476

- A plain click on one of several selected windows ends the selection. Dragging a header still moves them all.
- A file:/// address in an agent's answer opens with a click.

## 0.4.475

- Adding a window to a canvas you already share is called Add to Share now.

## 0.4.474

- Share a canvas window by window: right-click any window, notes too, and choose Share Window, then Share This Window Too on the others. They join the same link, no Select tool needed.

## 0.4.473

- Guests of a shared canvas can edit a note with you, if you let them: right-click a shared note and choose Let Guests Edit. They check off tasks, change the wording, answer and add tasks; answers and new tasks carry their name.
- It is off for every note until you turn it on. Guests never see the Done archive or the notes for the agent, and the text before each change stays in the note's history.

## 0.4.472

- Sharing a canvas is on the right click now: Share Window on a window, Share 3 Windows on selected ones, Share Canvas… on the empty canvas. While it is shared, add a window or hide it from guests there too.
- A right click on a window's header opens the same menu as inside the window.

## 0.4.471

- A comment left on a shared note's page reaches the note at once, and an edit reaches the page at once.
- Qeepl no longer asks its servers by the clock: one quiet line instead of thousands of requests a day, with a daily ceiling.

## 0.4.470

- A shared note looks in the browser as it does in Qeepl: tabs, task cards, conversations and answers, in your colours.
- Guests of a shared canvas scroll terminals and notes on their own, back through the whole history; your windows stay where they are.
- Guests are counted by browser: a reload or a second tab is no longer another person.
- The mark of a shared canvas is a small dot that tells its words under the pointer and when something changes.

## 0.4.469

- Share your canvas by link: File > Share Canvas shows the selected windows, or all of them, live in any browser. Guests look around, zoom and see everyone's pointers; they cannot type or change anything.
- While a canvas is shared, a mark at the top left says so and counts the guests; click it to copy the link or stop.

## 0.4.468

- Sharing a note copies its link and offers Open right in the toast, without the long address.

## 0.4.467

- A Claude docked to a note waits for your answer by itself again (Claude Code 2.1.348 and newer): no extra step at the end of every turn and no "1 shell still running" under an idle agent.
- A web page Claude opens shows as a plain step in the simple view, not as an agent that never finishes.

## 0.4.466

- The working dots run only while an agent works: not after the other Mac wakes up, and not for a command left running in the background.
- Claude's limits stay in the status line: every window of a subscription knows them, on both Macs.

## 0.4.465

- A file of the other Mac whose copy is already here and unchanged opens at once instead of copying again.
- Every button shows the pointer over it: white buttons turn grey under it.

## 0.4.464

- Copying a file from the other Mac or a server can be cancelled: the copying toast has a Cancel button.
- Right-clicking a path of the other Mac's file offers Show in Finder for its copy on this Mac.

## 0.4.463

- A permission request cut to a small window no longer hides under the conversation: its command and question stay in sight.

## 0.4.462

- Claude Code's own lines ("∷ Conversation compacted") keep their mark on the same column as the dots and the dotted line.

## 0.4.461

- The button in a toast is the same white pill as What's New and lights up under the pointer.

## 0.4.460

- Claude's detailed transcript (ctrl+o) no longer shows the raw terminal in the simple view: the conversation stays, with a line that Esc goes back.
- The words you reply to are lit in the theme's main hue, and the reply icon moves on hover.

## 0.4.459

- The status line names a Claude subscription by the account its profile is signed in to, as you named its preset, the same on both Macs.
- Claude over ssh keeps the same room under its mode line as a Claude on this Mac.

## 0.4.458

- Replying: the words you answer stay lit while you write, a click on the quote over Claude's box takes you back to them, and no line of text shows under the quote any more.

## 0.4.457

- The simple view comes on in a session with a long name too: a name that fills the whole upper line of Claude's box no longer hides the box.
- Windows of two Macs no longer stay on top of each other after a restart: of two sleeping windows on one spot, one gives way, so their texts no longer overlap and a drop there swaps again.
- A terminal docked to a note of the other Mac undocks again: the note is found by its Mac, whichever of the two connections it came over.

- A file Claude names on the other Mac or on a server opens with a click: the copy lands in Downloads/Qeepl and opens there, ready to send on.

- A task folds back to its row once its poll is answered.

- The notifications in the top left corner are off by default; Settings > Canvas > Notifications turns them on.

## 0.4.456

- In the simple view the first dot of "N steps" stands right over the dot of the step below it, where the dotted line starts.

## 0.4.455

- A board shows as many tasks as the window holds, new tasks included; before, the room for Show more stood empty and a seventh task left four in sight.
- When the tasks do not fit, the last one in sight fades into the paper above Show more, so you can see there is more.
- The highlight under the pointer no longer sticks: a task kept its cross long after the pointer left.

## 0.4.454

- Any task on a board can be deleted by its circle: with the pointer on the task, the circle turns into a cross, and a click on it deletes the task.
- It works on every tab, Later and Done included; Undo in the notice or ⌘Z brings the task back.

## 0.4.453

- The Solid background has wallpapers: eleven blurred pictures and ten plain shades, in Settings > Wallpaper.
- Your own picture can be the background too: press Add Picture… or drop a file on the tiles, then set Blur and Dim.
- On a light wallpaper sleeping windows get denser, and the texts and the plus on the canvas turn dark, so everything stays readable.
- A wallpaper costs the Mac nothing: it is one still picture, not a live blur of your desktop.

## 0.4.452

- A notice at the bottom is as wide as its words, and it stretches smoothly when the next one takes its place.

## 0.4.451

- ⌘X says "Cut", not "Copied", and words that could not be taken out say "Copied".
- Every other notice was checked against what really happens: docking names the agent that stands there, and "click Allow" shows only when the other Mac is really asking.
- An answer that did not reach the shared page goes again with Try Again in the notice.
- Several notes closed at once give one notice, and Undo brings back all of them.
- A picture that could not be copied says so.

## 0.4.450

- Quitting Qeepl from the Dock no longer ends your terminals and the agents in them.
- On an overloaded Mac Qeepl waits for its terminals instead of starting new ones over them.
- A terminal connected over ssh comes back by itself whatever cut it off, unless you left it yourself.
- Claude's words never fold into "N steps" any more: only what it did does.
- A message with a Reply quote goes with the quote however long Claude takes, and "Sending…" shows while it is on its way.
- Docked windows no longer run away when the Mac misses the release of the mouse button. Esc puts back the windows in your hand.
- The cross and the check in a task's circle are sharp at every zoom.
- One heavy command at a time: an agent's build waits for another agent's, so the Mac stays usable.
- A task name cut with "…" shows whole in a tooltip: rest the pointer on it.
- The time bar of a task in work keeps its colour past the estimate.
- The Telegram bot no longer says "Not connected" while Qeepl runs.

## 0.4.449

- Every copy says whether it worked: "Copied" at the bottom, or an error when the words did not reach the clipboard.
- A double click and a drag select whole words to the end, even while Claude writes, and selected words stay selected when the conversation grows.
- A right click on a link lights the whole link and offers Copy Link first, everywhere; a path to a file has Copy Path.
- A long message in a task can be selected and copied without opening it.
- The reply line of a task wraps and grows with your words, and the caret stands where you clicked. Shift+Return makes a new line. The caret, the selection and an unsent answer live through other windows, the agent's writing and an update.
- A task with a poll opens without a jump: the question stays in sight.
- The circle of a task that could not be done turns white with a black cross when the pointer is anywhere on its card.

## 0.4.448

- Qeepl no longer freezes while its windows open after a start: their conversations are read in the background, the windows on the screen first.
- A file found for a name in a conversation lays out only that conversation, not every window's: after a start there were hundreds of them.
- A sleeping window shows its conversation even when its turn comes late; some kept the plain terminal screen after a start.
- While a conversation is being read, its window says "Reading the conversation…" instead of showing the old terminal screen.
- A terminal that goes away before its shell has ended no longer keeps a processor core busy until Qeepl quits.
- A task that could not be done closes by its cross: the red circle turns white under the pointer and a click removes the task with its conversation. Undo or ⌘Z brings it back; a click elsewhere on the row still opens it.
- The weekly and the 5-hour limit under Claude's box take the same shades as "ctx": yellow from half, red from 85%.

## 0.4.447

- Qeepl no longer crashes when the pointer rests on a task's circle or on its dots in a note.
- A new terminal and a new note look alike, as the tasks of a note: a tab with the number of presets or closed notes, the main button in the theme's second color, then cards. The archive's search stands to the right of the tab.
- The chosen card brightens its edge and its words, under the pointer or the arrows, instead of a colored fill.
- Terminal is the first card, over the presets; Enter still starts the first preset at once.
- A long list scrolls smoothly with Option and fades at the bottom when there is more.

## 0.4.446

- A click on the empty part of a terminal stays in that window: after /clear the right button opened the canvas's card there instead of the terminal's, and the left one went through to the canvas.
- A terminal with Claude on a server (ssh) docks to a note and works in it, next to a Claude on this Mac: it reads the note, adds and closes tasks, asks you, and gets your answers.
- "ctx" under Claude's box shows in color how full the conversation is: yellow from half, red near the limit.
- "ctx 0%" no longer shows up after a restart or a compaction, when Claude simply has not counted yet.
- Ctrl+Enter gets a prompt past a compaction that lost its connection, and starts a stuck /compact again.
- Claude in Qeepl's terminals notices a lost request after one minute instead of three and asks again.
- The lists in a new terminal and a new note scroll only with Option, and their main row takes the theme's second color.
- The blurred spots of color in a note's corners are gone.

## 0.4.445

- Terminals no longer lose access to Downloads, Desktop and Documents after Qeepl updates.
- Terminals that already lost it repair themselves: once the agent rests and nothing is typed, the window gets a new shell and the agent its conversation back.
- Claude's working line ("Waiting for API response" and the like) can be selected and copied when Qeepl shows it as one row, with the part behind the "…".
- While Claude compacts the conversation, a queued prompt says it goes right after that: Claude takes no ctrl+enter until then.

## 0.4.444

- Claude Code 2.1.346's panels (/help, /config, /status and the rest) show under the conversation in the simple view again instead of taking over the whole window.
- A command typed while Claude works shows as Claude ran it ("/model" for "/mod" picked from its list, without the grey "[model]" hint) and with Claude's word on it ("Set effort level to high", "Kept model as Opus 5.5").
- The workflows Claude runs show in the simple view: a line when one starts, and while it works "Waiting for 1 workflow to finish" with how many of its agents are done.
- "Waiting for N agents to finish" shows only once Claude's own turn is over.

## 0.4.443

- The simple view no longer shows command output, errors and file paths under the steps; only plain-word lines stay between messages (a background command finished, the conversation was compacted, the recap).
- The agents Claude starts show in the simple view: a line when each one starts and finishes, and while they work, a list of them under the conversation with "Waiting for 2 agents to finish".

## 0.4.442

- The simple view shows what Claude Code prints in a plain terminal: what each step gave back under it ("⎿ Error: Exit code 1", the first output lines, "Wrote 12 lines"), a background command finishing, the conversation being compacted, the recap and a Stop hook's problem.
- Each of Claude's steps shows once: a copy of every request Claude Code 2.1.34x keeps in its file no longer adds a second step.
- The count of jobs in a window's header no longer counts the git watchers Claude Code leaves behind; an idle window showed "13".

## 0.4.441

- Commands typed with "!" show in the simple view as in a plain terminal: while one waits in Claude's queue and while it runs.

## 0.4.440

- A Reply in a window with Claude on a server shows your words under the quote right away, not only the quote.
- Text copied from the conversation pastes as Claude wrote it: one space after a list number and an empty line before the next paragraph, no wide gaps in Telegram.

## 0.4.439

- The star of the recommended poll option is in the theme's color again; the option itself stays gray. More and Less only brighten their edge under the pointer.

## 0.4.438

- Terminal in the new terminal's preset picker and New note in the note picker go a shade darker under the pointer.
- The option the agent recommends in a note's poll is gray like the others, with a star in place of the circle. More and Less have no fill, so they don't blend in with the options.

## 0.4.437

- Reply's quote and Claude's "✻" line over it go down with the conversation when you scroll back, instead of staying on the window's bottom with the words scrolling under them.
- The star of "✻ Working…" and "✻ Starting Claude…" in the simple view turns like Claude's own.
- A window keeps its Claude when Claude is not running at a save (it did not come up, quit by itself, or the window fell asleep at the shell's prompt), so it comes back on wake and restart. Only a Claude you end yourself is forgotten.
- The window you drag is above everything on the canvas, dock seams and knobs included.
- Dropping a window on a docked or tall window swaps them like single windows; every window that will move lights up, pink where it stands and blue where it goes.

## 0.4.436

- Reply's quote stands right over Claude's box, with Claude's "✻" line over the quote while it works.
- The minimap follows a zoom in as it happens, not once the pinch rests.

## 0.4.435

- Reply in the simple view puts its quote over Claude's box again after a Qeepl update, instead of typing "> " lines into the box: a Claude idle since the restart is known to take the quote through Qeepl's prompt hook by its settings.

## 0.4.434

- Any work of an agent shows in its window's jobs chip, each pill named: "Waiting for <neighbour>", "Waiting for the note", "On <Mac>: <command>", background commands, Claude's agents. With nothing else, a working window's chip says why ("Claude runs Bash"): no working dots without a chip. The other Mac gets the same pills.
- Every agent of a Claude session shows: an agent's own agents, and the agents of a Claude on a server over ssh (read from Claude's `subagents/*.meta.json`).
- An agent in a Qeepl terminal reads and writes only the notes docked to its terminal; any other note, one the person undocked included, is refused. A note it makes from its terminal is docked to it at once.

## 0.4.433

- In the simple view any path or file name opens on a click, not only a full path: a bare name or a relative path is looked for in Claude's folder, in Downloads, Desktop, Documents, Movies and Pictures, then by Spotlight. Paths in tables and code blocks are links too.
- `qeeplctl note-set <id> --file <path>` reads the text from a file; another flag in place of the text, or an empty text, is refused.

## 0.4.432

- The note for the agent on a server no longer goes missing after Qeepl restarts or a window is docked anew.

## 0.4.431

- A server window docked to two terminals can write to either: a first line "to: NAME" picks one, and the note on the server names them all.

## 0.4.430

- An agent on a server over ssh can write to the terminal docked to its window: it leaves the text as a file in `~/.qeepl/outbox/<tmux session>/`, and Qeepl types it there as "[from …]" and presses Enter. A note Qeepl keeps on the server tells the agent so before each prompt (`scripts/remote-hooks/install.sh <host>` installs its hook).
- A picture from the pasteboard or files copied in Finder can be pasted to an agent on a server: ⌘V or Ctrl+V puts them on the server and pastes their paths there.
- The words of a card in the For the agent tab no longer squeeze or move under the pointer; their end fades under Copy and Open.

## 0.4.429

- The simple view of Claude on a server over ssh comes back by itself after Qeepl restarts, before Claude's next turn.

## 0.4.428

- Claude's list after "/" (skills, commands) shows while the conversation is read back too. The box came up over the conversation without the list under it, so there was nothing to pick from; now the list comes up with the box.
- In the simple view of Claude in tmux over ssh, the "auto mode on" line no longer sits on the window's edge.

## 0.4.427

- The simple view comes to Claude on a server over ssh. Qeepl copies Claude's conversation from the server through a second quiet ssh as Claude writes it; after /clear or a new conversation the copy follows, and when Claude quits the simple view goes. Reply puts its quote into Claude's box there.
- New note in the note picker and Terminal in the preset picker are always filled with the theme's colour, chosen or not. Terminal has no icon and is as tall and bold as New note.
- A path to a file with spaces in its name is one link in the simple view and opens on a click; the link used to stop at the first space.

## 0.4.426

- ⌘⇧C on a new terminal that still shows the preset picker copies the picker, not the empty shell under it.
- The Terminal row of the preset picker is a plain row of the list: a terminal icon where the presets have their dot, the regular font, no outline or dark fill, a little apart from the presets; chosen, it is filled like a preset.
- The board of a note no longer stays dark with unreadable words when notes are light on a Mac in dark mode. The soft lights of the theme's colours on the board's ground, meant since 0.4.410, now show too.
- Dragging a selection no longer tears a dock. A selected window used to move while the note docked to it stayed behind; now everything docked to the selection goes with it.

## 0.4.425

- A right click on a path to a file in the simple view has Show in Finder: its folder opens with the file selected.
- The new note picker and the new terminal's preset picker look like the board: the system font, New note and Terminal outlined in the theme's colour, the chosen row filled with it like a chosen answer in a poll.
- A chosen option without a number (and your own answer to a poll) no longer stands after an empty place on the left.
- An answer you type on the board is never wiped. When the board was rebuilt under your hands (the agent wrote, Show more came) the reply line selected all its text and the next key replaced the whole answer; a click on the line did the same. The caret now stays where it was.
- The reply line no longer hides under Show more: while you type, the board lifts it above the button.
- A picture goes into an answer: ⌘V with a screenshot saves it as a file and puts `[Image: <path>]` in the line, and the agent reads that file.
- Two kinds of notes. Your own note stays text in the editor, even with "[ ]" lines; an agent docked to it only reads it, and Qeepl refuses its writes there. A note an agent made, or an empty note an agent started writing in, is a board.

## 0.4.424

- A right click in a message on the board opens Qeepl's card (Cut, Copy, Paste, the note's colour, Lock Window), not macOS's menu. Edit as Text is gone: an agent's note is only a board.
- A task on the board opens and closes without overlaps: cards that come or go under Show more ride with the moving edge and fade instead of standing over others.
- The board scrolls only up and down: a sideways swipe no longer moves it.
- The button for earlier messages has no clock icon.
- The option the agent recommends is marked with a filled star in the theme's primary instead of the word Recommended.
- A Claude command (/effort, /model …) sent while Claude works shows in the simple view at once, after the turn it was typed in; once Claude writes it down, its own record takes the place.
- The window in focus shows by its title: bright, the other windows' titles grey. Its shadow no longer grows: it was not seen and only added noise.
- A note with tasks is a board at once, without the old text view flashing first: after a restart, for a note of the other Mac and for an agent's text the board stands from the first frame. The `noteBoards` setting that turned every note back to text is gone.
- The chosen option of a poll on the board is filled with the theme's primary, with no white check; your own answer looks the same. Options no longer show a tooltip with their whole text: it is all on the row already.

## 0.4.423

- The board's send button is a circle filled with the theme's primary once there is something to send (it was a white rounded square). While the line is empty the circle stays quiet.
- Cards on the For the agent tab have no icons any more: just the name and the path or address under it. Copy and Finder/Open still show under the pointer.
- Backspace brings Claude's box up too when the conversation is scrolled back. Before, only a typed letter or a paste did, and rubbing out went into a box out of sight. Option+Backspace, Ctrl+W, Ctrl+U, Delete and rubbing out a selection in the box do the same.
- After "send now" (Ctrl+Enter) the conversation stays where it was. Commands like /color typed while Claude worked reach Claude's file only when that work is cut, even an hour later, with their old time; the simple view put them at the very bottom, and the tall blocks of old commands pushed the recent conversation out of the window. Now such a command stands after the turn it was typed in, as in Claude itself.

## 0.4.422

- Claude's working line ("✻ … (18s · ↓ 1.2k tokens · thought for 2s)") no longer jumps. In a narrow window Claude wrapped it onto a second row, above all at every step while its hooks ran, and the line hopped a row up and back. Qeepl now draws a wrapped line as one row in its usual place, in Claude's own letters and colours, and ends what does not fit with "…".
- The jobs chip in the title bar names the agent's command itself. Claude Code runs every command through a shell of its own, so a test run in the background read "zsh running" and the agent looked idle. The chip now says "swift-test running", and the column under it shows the command the agent asked for, without Claude's wrapper.

## 0.4.421

- Your own answer to a poll on the board looks like one more option. Answer in your own words instead of picking one, and it stands under the options as a row of the same kind: the same inset, height and gap, a checked circle on its left, and the other options go faint. It used to be a strip of its own with another inset and height. There is nothing to press on it, so there is no hand over it.

## 0.4.420

- A path to a file in Claude's answer is a link now: underlined, with the hand over it, and a click opens the file (a PDF in Preview, a folder in Finder). This works for a full path from "/" or "~/" to a file that is on this Mac; a sentence's full stop is left out, and Copy Link on a right click copies the path itself. A path to a file that is not on this Mac (a window of the other Mac) stays plain coloured words.

## 0.4.419

- Show more on the board always stands at the window's bottom, with as many tasks above it as the window holds. Make the window taller and more tasks show and the number on the button drops; when all fit, there is no button. Collapse stands in the same place. Opening is smooth: the new tasks rise from below one after another, collapsing sends them down and out, and the button's words cross over. The button has the same font as More and "N earlier messages".
- The For the agent tab is cards, like tasks. Every line with a path or an address is a card: a Lucide icon (file, folder, log, site), the name and the path or address under it, and on hover Copy and Finder (Open for a link), pills as tall as on a task's row. A click on the card opens the folder in Finder or the page. Paths with spaces ("Application Support") are taken whole; lines without a path stay words.
- On the Done tab every task shows the day and time it was finished on its left, in the normal colour, not faded.
- Reply in the simple view works as in Telegram. The quote is no longer typed into Claude's box as "> …" lines: it waits above the box, a line in the theme's colour and the words, two lines at most, with a cross. Enter sends it with your message, Esc or the cross takes it away, and the sent message starts with the same line and words.

## 0.4.418

- More and Less in a board task open smoothly: the card's edge moves, the button rides down with it and turns into Less, and the words show as it goes. The earlier messages open the same way, and an answer you choose or send settles in without a jump.
- Notes no longer have a scroll bar. Notes and the board scroll with the wheel as before; with a mouse plugged in, macOS kept a bar along the board's edge for good.
- Typing "!" in Claude's box no longer turns the window into the raw terminal. In shell mode Claude draws "!" before the command instead of "❯", and Qeepl did not recognise the box; now the simple view stays while you type the command.
- An open board task has one spinner. Above the time bar there is only "In work" and the minutes; the second spinner beside them is gone.

## 0.4.417

- A Claude window you wake no longer shows the raw terminal while Claude starts. The simple view stays over it with the conversation and a "Starting Claude…" line while Claude prints the old conversation again; Qeepl finds the conversation file from the `claude --resume` command before Claude runs. The window used to scroll through the old conversation and then jump back to the simple view.
- The "Claude ended before it started" chip no longer shows for nothing. While the shell was slow to start, Qeepl took its helper processes for Claude and thought it had quit. Only Claude itself counts now, and a chip left over goes as soon as Claude speaks.
- The board's tabs switch smoothly: the line slides under the new tab, the old tab's tasks move aside and fade, the new ones come in from the tab's side.
- The board no longer repeats the note's title: it is only in the window's header, the tabs sit right at the top.
- An update no longer puts "Not connected: Qeepl closed" in the bot's chat. Installing an update is a restart of a few seconds: the status stays Ready, and a spare bot on the other Mac answers right after its restart instead of a minute later.
- The bot no longer pins its status message. The pin let both Macs find one message, but the other Mac's status goes anyway when a Mac takes over. The old pin is removed by itself.

## 0.4.416

- An open task on the note board reads like a document. The agent's words have no frame, yours sit in a strip like a prompt in Claude's simple view. Earlier messages hide behind one "N earlier messages" row with Lucide's history icon, which winds back on hover. A long message shows four fading lines and a More row; "N earlier messages" and More are now the same full-width button, one font, size and colour. A poll's options are rows too, with a circle, the agent's pick outlined and marked Recommended; an answered poll has the choice checked right under its question, the rest quiet and still clickable. Numbered options show their number, two to a line when there are more than four. Links and paths stay in the words, links open, the text can be selected. Send is always there and fills once there is something to send. While the agent works, the task opens on "In work" with its time and a bar.
- The time bar on a task's row no longer looks taller than the dots next to it: both pills were 28 pt, but the fill took the whole height. Now a bar as tall as a dot sits inside the pill.
- The note board's tabs (Tasks, For the agent, Later, Done) no longer look like tasks: they are words without plates, the chosen one bold with a line under it, and a thin line across the note parts the tabs from the tasks. Before, the tabs were plates like the tasks under them.

## 0.4.415

- Pasting into Claude while you read the conversation further up brings its box up over the bottom of the window, as typing does. Before, only a typed key did: a paste reaches the terminal bracketed, starting with Esc, and Qeepl did not count it as typing. A picture pasted with Ctrl+V brings it up too.
- Esc with Claude's box brought up puts the box away and no longer stops Claude. The canvas takes Esc by its key, before the queue and the terminal, and Esc in the kitty keys form counts too.
- The For the agent tab on a note's board reads like its threads: the same 17 pt with 1.22 line height, each line a paragraph, the block's title a quiet label. Paths take the code colour, links are blue and open on a click. The room above and below is now equal, measured on the letters of the first and last lines; the line height used to add air on top.

## 0.4.414

- Copy Link on an email address copies just the address, without "mailto:" in front; on a phone number, the number. Both in the simple view and on a question card. Open Link still opens Mail.

## 0.4.413

- Claude's agents show in the terminal's header. The chip counts the agents Claude started with its Agent tool along with its commands, and a click on it lists each agent by its description and how long it has run. Claude keeps its agents inside its own process, so the window looked finished ("Done in 14s") while they still worked. Qeepl reads them from Claude's conversation file.
- The simple view no longer says "No response requested" after every report of an agent. Claude Code writes those words itself, from a model "<synthetic>", when a report wakes it and it has nothing to say; Claude's own screen never shows them. Such an empty turn now leaves no line and no Done.

## 0.4.412

- A window that fell asleep right after Qeepl started or updated no longer shows the raw terminal until you come to it. A sleeping window (the canvas zoomed out, or the window locked) drew its picture before it found its conversation, and its simple view froze until the window woke. Now the view, once found, goes into the window's picture at once.

## 0.4.411

- A note's text no longer shows through its board while the canvas moves. The board made after Qeepl started left the text under it visible: at rest the board's background covered it, but the window's picture for the motion drew it over that background. A test compares the board's picture with one without the text.

## 0.4.410

- The panels of Claude's commands show whole in the simple view. Under "/effort" the conversation covered the panel's top: the "──▲──" slider inside it was taken for its upper rule. "/export", "/theme" and "/memory" gave the whole window to the raw terminal. Checked on 30 recorded panels of a real Claude 2.1.340: idle, at work and in a named session.
- A note's board sits on glass, as in the design. A soft light of the theme's primary from the top left and of its second colour from the bottom right, with the task cards see-through over it.
- A task on the board opens and closes smoothly. The card grows to its thread and the cards under it slide along; closing, the thread stays in sight until the card is down to its row.
- The board's threads read like the simple view of a terminal. Messages are as big as the task, with the line height of Claude's answers; "More" is a pill with a chevron, like a poll's options.
- An empty tab of the board says so in the middle of the note, with a dash-dot line on each side. The title and the tabs scroll with the tasks, and the reply line lights up under the pointer and takes the keyboard on a click anywhere on it.
- A section the agent makes in a note (`::: Ideas`) becomes a tab of its own on the board. "Later" is still the Later tab, and the person makes no tabs. When the tabs are tight, they share the room by their words.
- Functions nothing called any more and old comments about the browser left the code, and old icon candidates left the repository. The README and docs describe Qeepl as it is now: the note board, the Settings panel, Free and Pro, the terminal keeper.

## 0.4.409

- Qeepl no longer freezes over a note's board. A reply line scrolled out of sight gave AppKit a null cursor area, and after the exception the canvas stopped drawing and responding.
- A Claude that died as Qeepl quit comes back by itself. Its shell lived on, but the news of its end reached the new Qeepl before the window was back, so nothing typed the resume; now the window checks its shell 2 seconds after the launch.
- The thread dots on the board show from two messages on, or when a question waits for you. One message nearly every task has said nothing; the dots have a tooltip now.

## 0.4.408

- A note's board no longer shows the note's text over itself while the canvas moves: the window's picture drew the clear text again.
- The circles take the theme's colour, the tabs go Tasks, Done, Later, For the agent in the tasks' font, the time bar is filled with the theme's colour. The "Failed" and "Half done" chips are gone: the circle's tooltip names the state.

## 0.4.407

- Notes with tasks show as a board. Tabs under the title (Tasks, For the agent, Later, Done), seven tasks in sight and "Show N more" for the rest. A click opens a task in place with its thread, the poll as pills and a "❯ Reply" line; Return sends. The circle tells the state: empty, the agent's spinner, filled in the theme's colour when it waits for you, done, failed, half done. The note's text stays as it was and agents write it as before: "Edit as Text" on the right-click card shows it, "Show as Board" brings the board back.

## 0.4.406

- Read back, only Claude's box comes up over the conversation: its "✻ Spinning…" line and the status line under it stay out of sight until you scroll to the end.
- The Working dots in the menu bar take the theme's colour instead of always green.

## 0.4.405

- Finished terminals docked to a note are red on the minimap too; before, only terminals standing alone were.

## 0.4.404

- Typing while reading back no longer takes you to the end: Claude's box comes up over the bottom of the window and the conversation stays where you were. Enter sends, Esc puts the box away.
- Reply on the right-click card of selected words puts them into Claude's box as a quote.

## 0.4.403

- A right click on a link in a question card copies or opens it.

## 0.4.402

- The simple view comes back after a restart even when Claude started a new conversation in the same process.
- Finished terminals are red on the minimap.

## 0.4.401

- The bot takes pictures with a caption: the picture is saved on the Mac and the agent gets the caption and the file's path.
- Screenshot answers faster: the sheet of windows is smaller, and the log says how long each button took.

## 0.4.400

- The bot no longer leaves dots in the chat. It sent a "·" on every start to learn the newest message id and did not always delete it; now the id comes from the status it has just written, and the sweep starts from the newest messages, so old dots go on the next start.
- A right click on a link in the simple view offers Copy Link and Open Link.

## 0.4.399

- A Claude ended by a signal, not by you, comes back in its window. Claude's SessionEnd hook gives the reason: `prompt_input_exit` for /exit and Ctrl+C twice, `other` for a killed process; on `other` the window waits for the shell prompt and resumes the same conversation, unless you start typing first.

## 0.4.398
- Terminals no longer end with an old Qeepl: a leftover "Qeepl" in the Dock could close every agent it had started, and now no Qeepl owns a terminal.
- Codex's menu after "/" shows again: the simple view covered it.

## 0.4.397
- Qeepl starts again after an update: 0.4.396 did not come back after installing itself.

## 0.4.396
- The bot's status is shorter: "✅ Ready to work".

## 0.4.395
- A second Qeepl no longer starts next to the first: a stray copy of the app hands the launch over to /Applications/Qeepl.app.
- An agent whose shell was lost comes back with its conversation after a restart, not as an empty terminal.
- The bot's status no longer piles up: each change writes it anew and deletes the one before.

## 0.4.393
- The Telegram bot keeps one pinned status message instead of a greeting per Mac and per start: "Ready" while it answers, "Not connected" with the reason when it cannot.

## 0.4.392
- The Telegram bot can live on two Macs: the second keeps it as a spare and answers by itself when the first has been out of reach for a minute.

## 0.4.391
- When you ask Claude a question, its first words before any step show at once as the answer instead of folding into "N steps".

## 0.4.390
- The minimap paints windows in the theme's colors: a working window in the primary, like its title, a docked one in the secondary; a new theme repaints it at once.

## 0.4.389
- A Claude conversation in a window on the canvas is no longer lost however long the window stays locked: Claude deleted its file after 30 days without writes, and thawing showed "No conversation found".
- When Claude in a window quits, the simple view steps aside and shows the shell, instead of staying over it with the old conversation while every key went into an unseen shell.

## 0.4.388
- The Qeepl Pro page with a license shows again what Pro opens, with Remove License right under the list.

## 0.4.387
- Windows of the other Mac no longer have an amber frame: they look like your own, the battery in the titlebar says whose they are.

## 0.4.386
- Claude's box in the simple view no longer jumps a row and back at every tool call.
- Prompt ticks no longer light up white while you move the canvas, only when you move the mouse over them.

## 0.4.385
- Light Terminals lights the other Mac's windows too.
- Claude's theme color follows each terminal's own look: no dark pink in a dark window.
- Pluses beside windows no longer come up from zooming or panning, only when you move the mouse.
- The Qeepl Pro page in Settings says whose license it is and until when updates come.

## 0.4.384
- A window of the other Mac knows its agent is working even if your Mac restarted in the middle of the turn: the title lights up at once.

## 0.4.383
- Claude thinking long ("thinking some more") is no longer yellow but the theme color, "auto mode on" too.

## 0.4.382
- A terminal whose agent finished or waits for you has a red title, like its frame, until you click the window.

## 0.4.381
- Links in the simple view are underlined: in the pale Mono theme they were lost in the text.
- Changing the theme recolors Claude in every terminal at once, the other Mac's windows too.
- "auto mode on" and Claude's warnings are yellow again, not the theme color.

## 0.4.380
- A terminal with the simple view no longer jumps when Claude calls a tool: Qeepl waits for Claude to finish drawing the frame.
- Claude's spinner keeps the theme color while it thinks long, instead of turning orange.

## 0.4.379
- "Interrupted" after Esc is red again in every theme, its star too: it is an error, not a theme accent.

## 0.4.378
- ⌘A then Backspace (or ⌘X) erases even a long dictated message from Claude's box: before, nothing was erased.
- The whole wave of Claude's orange spinner and the word "Interrupted" in the simple view follow the theme.

## 0.4.377
- Nine new themes: Mono, Coral + Teal, Lavender + Mint, Lemon + Violet, Sakura + Matcha, Graphite + Lime, Silver + Ice, Frost + Aurora, Electric Blue + Tangerine.
- Claude's own orange in a terminal (its working line, the profile name in the status line) follows the theme too.
- Settings opens at full height over the tools and the update banner, not as a short panel under it.
- ⌘X in Claude's box cuts what is selected (after ⌘A, Shift with the arrows or the mouse).

## 0.4.376
- The title of a window whose agent is working lights up in the theme color, with three blinking dots. Settings > Theme > Highlight Working turns it off.
- Color themes: Settings > Theme > Color Theme offers Default, Pink, Pink + Mint and Lavender. A theme changes every accent of Qeepl at once: the simple view, notes, polls, seams, toasts, the minimap, selection.

## 0.4.375
- Qeepl no longer beeps: the system beep is gone everywhere.

## 0.4.374
- /permissions and other Claude panels taller than the window show whole: after adding a rule the input no longer seems dead.

## 0.4.373
- agy's simple view stays after a model error or a used-up quota: the conversation is found by the folder agy keeps open.

## 0.4.372
- A note docks to a terminal running agy (Google's Antigravity CLI, the Gemini preset), and agy works with it as Claude does: it gets the note's rules and your answers, and does not end a turn while your answer waits for a reply.
- Details: Qeepl puts its hook into `~/.gemini/config/hooks.json` (named `qeepl`, PreInvocation and Stop; your own hooks stay) and adds the qeepl MCP to agy. The window shows agy working and Done by the same hooks.
- The simple view reads agy: the conversation comes from its file, its input box, working line and hints stay the terminal.

## 0.4.371
- A window you looked at on one Mac stops waiting on the other too: the red frame and Done go on both at once.
- Details: a click or typing in a window already told the other Mac, but only its bot heard it, so every window had to be opened on both Macs. A poll in a note still keeps the note's frame.
- A prompt you took back with Esc right after sending leaves the simple view, as in plain Claude, even after you changed it in the box or sent another one.
- Claude's line with tokens and thinking shows under the conversation for the whole turn again, not a bare "Working…".

## 0.4.370
- The simple view no longer jerks while Claude works: the terminal under the conversation stays in place.
- Details: while its hooks run at every step, Claude's line wraps onto a second row and its whole bottom moves a row for a moment. Qeepl moved the terminal after it a little late, so the window's bottom jumped. Now a one-row move stays inside the terminal, as in a plain one, and the conversation's end stays put.

## 0.4.369
- When Codex updates itself at launch and quits ("Please restart Codex"), Qeepl starts it again with the same command, so the window no longer stays a bare shell.
- Claude's question whether to trust the folder after a restart is answered in about a second and a half instead of seven.
- Details: Claude drops keys for 0.7 s after the question opens; Qeepl waited 2 s before the first key and 1.5 s between keys. Claude never remembers trust for the home folder, so the question itself cannot be avoided.
- Claude in Qeepl's terminals no longer offers its fullscreen mode or switches to it: the simple view reads Claude's classic screen.

## 0.4.368
- Pressing Esc twice in Claude no longer turns the window into a plain terminal: the conversation stays, and Claude's rewind panel stands at the bottom in place of the box.
- Details: Claude's Rewind panel and its other panels in place of the box are a menu under the simple view now. Menus opened by the person while Claude is idle (/model and the like) no longer hide the conversation either.
- Rewinding Claude to a message shows in the simple view at once: the answers from that prompt on are gone.
- Details: Claude writes nothing to its file when it rewinds. The simple view remembers the prompt from the rewind's confirmation and cuts the turns from it once that text is back in the box; after the next prompt, Claude's file says the same. "Nothing to rewind to yet" means Claude already compacted the conversation while idle.
- Every step of an agent stays in the turn's steps instead of being replaced by the next one, so every tool call can be looked back at.
- Details: the line with what the agent does now used to be one line that changed with every call. Now each call is a quiet step; the latest one and the agent's latest words stay in sight, the rest fold into "N steps" and open, also while the agent works.
- The Gemini preset runs Antigravity CLI (agy), and its row in the terminal picker is violet like Gemini's.

## 0.4.367
- While an agent works, its screenshot in Telegram refreshes itself every 10 seconds; once the agent is done, the last picture comes as a new message with a notification.
- Details: from the phone there was no telling whether the agent had answered without pressing Refresh again and again. Now the bot takes a working agent's window again every 10 seconds in the same message, silently. When the agent has not worked for two looks in a row (done, waiting for an answer or free), the last picture comes as a separate message, so the phone shows a notification. The refresh stops when something else is opened in the bot, when the picture is read back, or after 30 minutes without a press; Refresh starts it again.
- A long answer reads in Telegram with ▲ ▼ under the screenshot: they scroll the window's history a screen at a time and take it again in the same message.
- Details: ▲ takes the window as it would look scrolled a screen back (the simple view scrolls the conversation, a plain terminal its history) and puts the window straight back; the caption says "2 screens up". At the start of the conversation there is no ▲; ▼ goes back down and Refresh to the end.

## 0.4.366
- A window's screenshot in Telegram has a Refresh button, and its caption says whether the agent works or is free and when the picture was taken.
- Details: the caption used to be just the name and the Mac, so there was no telling whether the agent was done. Now it reads "◐ SPV works · Air · 14:07:32" with the task it spins, and Refresh takes the window again in the same message. The picture of all windows has Refresh too, and the names on its buttons carry the state sign.

## 0.4.365
- A terminal of the other Mac comes back with its output after a Qeepl update: its mirror no longer goes blank while the program in it carries on.
- Details: restoring a terminal after a restart, Qeepl announced the window to the other Mac before putting the saved output back into it, so the mirror started empty. Now a window with history is announced after it.
- With a license the Pro page is short: only Remove License. The year of updates shows in the Plan row.
- Under folded steps the first step shown has a short dotted tail up: it is not the first one. The turn's very first step has none.
- The simple view stays while you type a numbered answer in Claude's box ("1. Yes, …").

## 0.4.364
- The minimap is live: the window in focus, moved, new and closed windows show on it at once, without moving the canvas, and the screen frame glides during a pan.
- Details: while the minimap was on screen only the camera and agents repainted it, so a click on another window showed there with the next pan, and during a pan it painted 30 times a second. Now focus, lock, dock, window moves, new and closed windows repaint it while it is shown, and it follows every frame of the camera.

## 0.4.363
- The dock knob shows the pointing hand again, not the window's resize arrows.
- Details: the knob sits right on two windows' resize edges, and the canvas asks the view under the pointer for its cursor before the edges; the dock layer did not answer, so the edge won. Now it answers with the hand over a knob.

## 0.4.362
- An agent hears your answers in every task of its note again: after an update, an answer in a task it had worked on before woke no one.
- Details: Qeepl remembers which tasks each agent wrote in, so two agents on one note do not get each other's answers. That memory lasts until Qeepl restarts, and the rule was "only its own tasks and their sections", so after an update an agent that touched one new task stopped hearing the rest. Now an agent gets answers in every task except those another agent docked to the same note wrote in, and their sections. One agent on a note hears everything.

## 0.4.361
- An answer in a note reaches the agent only when you press Return: clicking elsewhere, switching windows or a pause no longer sends half a sentence.
- Details: before, leaving the field confirmed the answer, and after 30 seconds the agent got even an unconfirmed one, so a click in the middle of a phrase handed half of it to Claude. Now the agent gets only what you pressed Return on (or picked as an option, or a comment from the shared page), and `qeepl_note_get` marks the rest `draft: true` with the rule not to answer it. Leaving the field still sends the draft to the note's copy on your other Mac, not to the agent.
- Sent answers are gray and read only: Claude already has them, a change would reach no one. Typing into a sent answer goes on in a new line under it, in the input box.
- Details: the sent part of a turn is a gray bubble with a tick, lines written under it stay the input box, and Return sends the whole turn. Deleting a whole task with its cross and Undo work as before.

## 0.4.360
- Qeepl now has Free and Pro. While Qeepl is in beta, Pro is open to everyone, so nothing changes for anyone using it today.
- Details: Free is Qeepl as it comes: the canvas, windows, notes, gestures, sleeping windows, Folder Access, Controls. Pro opens your own terminal presets, light and simple terminals, other Macs, Dmitry Manager Bot, Note Sharing and profiles. On Free they stay in their places, quiet and locked; a click opens the Qeepl Pro page: what Pro opens, the price ($49 once with a year of updates, your version stays Pro), Buy Pro and a field for a key. Your choices stay: light terminals, the bot, sharing, other Macs and presets come back as they were once Pro is open again. Agents meet the same locks: IPC and MCP answer "part of Qeepl Pro", and `settings` reports `access`. After the beta a new install gets 14 days of Pro.
- Details: a license is the license server's Ed25519 signature over the key, the plan, the end of updates and this Mac's install id, so a copied or edited file opens nothing. Pro opens in versions built before the key's date; newer ones run as Free until renewal. A key works on three Macs, Remove License frees a place. Buying goes through Paddle: Qeepl opens the checkout and picks the license up by itself when the payment is through. Until Qeepl's Paddle account is ready, that page says sales have not started.
- An admin Mac has an Admin page in Settings: see Qeepl as Free, Trial, Pro or Admin, start the trial over or end it. Admin keys come only from the server.

## 0.4.359
- Note Sharing in Settings looks and works like Dmitry Manager Bot: Connected with a green dot and Disconnect; when off, Off and Connect.
- Details: Disconnect forgets nothing: the key, the address and the links of shared notes stay; nothing leaves the Mac (edits, comments, viewers) and the pages stay as they were. Connect sends the notes edited meanwhile at once (`NoteShare.setEnabled`, `notes.shareEnabled`, `isSetUp` and `isEnabled`). A Share Note waiting on the Note Sharing page goes on after Connect. On the bot's and sharing's own pages the row no longer opens the same page a second time. Tests `testNoteSharingConnectsAndDisconnectsLikeTheBot`, `testDisconnectedSharingSendsNothingAndConnectCatchesUp`.

## 0.4.358
- The Terminal / Note card a plus opens stays by its plus: it rides with the canvas instead of standing still on the screen.
- Details: the card lay over the canvas in screen coordinates and closed only on a clear gesture, so on a slow pan the plus went away and the card stayed. A canvas card now has its spot in the world (`CardMenu.anchor`); on every move of the camera, AppKit's and the lens's (`cameraMovesNow`), it goes back beside it (`follow`, via `seenWindowPoint(fromWorld:)`), leaves the screen with it and closes then; a pan or a pinch no longer closes it. The plus that opened the card shows while the card is open (`cellPlusCardSlot`). Test `CellPlusTests.testThePlusCardRidesWithItsPlus`.

## 0.4.357
- Agents' tables in the simple view are even: when an agent left out the head cell over the column of row names, Qeepl puts an empty one there, and every heading stands over its own column.
- Details: agents often write a table's head row a cell shorter than its rows, and every heading slid one column to the left. Before the Markdown is parsed the simple view evens each table (`MarkdownTables.evened`): a short head gets empty cells on its left, a short row on its right; code and escaped `\|` are left alone. An empty cell holds a no-break space: the parser drops a cell with no text, and AppKit lays out the row without it, so even an honest empty corner cell slid. The rule "the head has as many cells as the rows, the column of names gets its own cell, empty if need be" is in the instructions every agent gets from Qeepl when it connects (`mcpInstructions`). Test `MarkdownTablesTests`, picture `qa.noindex/simple-table-evened.png`.

## 0.4.356
- The input box at the bottom of a terminal is the size of the conversation above it again when zoomed: in 0.4.355 it sometimes came out huge and cut off at the right.
- Details: Metal draws a terminal at the screen's scale (the window's scale × zoom), but when the view's backing properties changed (`viewDidChangeBackingProperties`), SwiftTerm put the window's scale back on the layer. The picture was sized at the window's scale while the glyphs were drawn at the zoom's, so they came out larger and did not fit. In our SwiftTerm the layer keeps the scale the terminal set (`preferredContentsScale`), and a frame is drawn at the layer's own scale (`metalFrameScaleFactor`), so glyphs always fit the picture, whoever changed the layer last. Checked on the test copy at 1.14, 1.5 and 2. Test `GPUTerminalTests`.
- The simple view shows what Claude is doing right now: its current step stands under its latest words as a quiet line («Run the full test suite», «Edit SimpleView.swift») until the turn ends. Claude could call tools silently for minutes, and only the prompt and the «✻ …» line were in sight.
- Details: Claude writes a tool call into its conversation file the moment it makes it; Qeepl names it (`ClaudeToolLabel`: a Bash command's description, the file of Read/Edit/Write, what Grep/Glob look for, WebFetch's host, «server · tool» for MCP; Claude's own ToolSearch, TodoWrite and questions are left out). A Write of hundreds of KB is not parsed, the name is picked out of its bytes. The step travels to the other Mac's copy too (field `w`). Checked with a real Claude in the test copy. Test `SimpleStepsNowTests`.
- Claude's «✻ …» line no longer goes under the conversation and no longer jerks the terminal: not when it wraps onto a second row while hooks run, and not when a tip comes under it.
- Details: while a turn is open, the conversation leaves as many rows as Claude's longest line needs at this width (`room(open:cols:)`); rows Claude puts under it (a tip, its todo list) grow that room till the turn ends (`grownRoom`), so the conversation moves once instead of up and back. The 1.5 s hold (`rowsHold`) is gone: it was what covered the line. A change at Claude's bottom is seen by the shape of the last rows (`bottomShape`) and looked at right away. Measured with a real Claude in the test copy at 57 and 100 columns: no frame with the line under the conversation (up to 10 a turn before). Tests `SimpleDriverTests`.

## 0.4.355
- The breve over «й» and other thin strokes in a terminal are crisp at any zoom of the canvas, closer too: letters look as in a plain terminal.
- Details: 0.4.354 drew Metal at the screen's scale only when zoomed out; at 1.14 the picture stayed full size and was stretched by a filter. Scale alone is not enough either: SwiftTerm puts each glyph at a fraction of a pixel, and at any non-integer scale a one-pixel stroke smears over two pixels at half strength. Qeepl now builds with its own SwiftTerm (halinskiy/SwiftTerm, branch `qeepl`) that puts glyphs on whole pixels, and puts the Metal picture on whole screen pixels at every zoom but 1 and after every move of the window (`PaneTerminalView.matchCanvasZoom`, `metalScale`, `pixelAligned`). Measured at 1.14: the breve at 196–205 of 255, as AppKit's text on the CPU (192–212), was 151–160. Test `GPUTerminalTests`.

## 0.4.354
- The plus at the edges of windows can be held and dragged: the canvas follows the hand like the Hand tool. A new window comes only from a short click.
- Details: a press on a plus is a click only when it lets go where it began (a tremble up to 4 pt is fine) within 0.5 s. Further than 4 pt the canvas follows the pointer with the closed hand while the button is down, and the pluses hide meanwhile. A press held longer does nothing: the plus lets go of its highlight, so you see the release will open nothing. An empty canvas still keeps its camera. Test `CellPlusTests`.
- Letters with small marks above them («й», «ё») stay whole in a terminal on a zoomed-out canvas: the breve over «й» no longer breaks into pale dots.
- Details: terminals are drawn on the GPU (Metal) since 0.4.303, and SwiftTerm drew the window's picture at full screen size, which the canvas at 0.6 shrank with a linear filter: four picture pixels for each screen pixel, so the thin stroke over «й» fell between them while the thick strokes held. Now, when the camera rests, Metal draws the terminal at the scale it is seen at (`PaneTerminalView.matchCanvasZoom`, `metalScaleFactorOverride`), as AppKit draws text on the CPU; closer and at full size as before. The picture's height is in whole pixels, so the marks above the first row are not cut. Test `GPUTerminalTests`.

## 0.4.353
- The delay to the other Mac is measured honestly: a measurement taken while the canvas loads no longer makes the Wi-Fi look slow.
- Details: pings start after the first snapshot, and a lower measurement is taken at once.

## 0.4.352
- Typing into the other Mac's windows is quick again: when the link takes a slow way and that Mac is on the same network, Qeepl moves to the local network by itself.
- Details: the client measures the round trip every 20 s; from 150 ms, with the same Mac seen over Bonjour, it knocks on the local address and moves only if it answers twice as fast. Quietly, never mid-typing, a failed move waits 10 minutes. After any reconnect the window you were in is active again with the keyboard. Typed letters wait for the host about two round trips. `remote-status` shows `route` and `roundTripMs`.

## 0.4.351
- ctrl+enter in Claude's box sends the prompt at once again, stopping the current work, instead of queueing it.
- Details: Claude says "ctrl+enter to send now", but Qeepl's terminal (SwiftTerm) sends ctrl+enter as a plain Return unless the program asks for the kitty keys, and Claude does not. Now in a window with Claude's box Qeepl sends it itself: with words in the box in the form Claude reads as ctrl+enter (`ESC [13;5u`), with an empty box and a queue its ctrl+x ctrl+s (`InputSelection.sendNowKeys`). In a shell ctrl+enter stays Return. Checked with a real key press in a test copy with a live Claude 2.1.336. Test `ClaudeQueueTests`.
- Esc while a prompt waits in Claude's queue puts it back into the box instead of sending it: a prompt sent by mistake can be taken back again.
- Details: Claude Code 2.1.336 stops its turn on Esc and sends the queue at once. Now Esc with a queue (the "⎿ Queued" rows above the box, or "Press up to edit queued messages" in it) first sends Claude its own ↑, which takes the queue into the box, and 0.2 s later Esc, which stops the turn (`InputSelection.takeBackQueued`, `queueUps`). It works with the simple view off too. Checked with a live Claude in a test copy. Test `ClaudeQueueTests`.
- A queued prompt has two buttons under it: "ctrl+enter to send now" sends it at once, "↑ to edit" puts it back into the box while Claude goes on working.
- Details: the "⎿ Queued" line of the simple view was only a hint. Its halves are now buttons, with the hand and a highlight like the steps line: "send now" sends Claude ctrl+x ctrl+s (its "send now" on any terminal), "edit" its ↑. So one prompt can leave the queue without stopping the rest of the work: take it into the box, delete what is not wanted, send the rest.
- A prompt Claude put back into the box on Esc no longer hangs in the conversation as if sent.
- Details: Esc right after sending, before Claude begins, puts the prompt back into the box and writes nothing more to the conversation's file. The simple view showed that prompt unanswered above the same words in the box. Now it is not shown while it lies in the box (`SimpleTurn.untouched`); the same words sent again are one prompt, and another prompt after it marks it "Interrupted". So is a prompt cut by "send now".

## 0.4.350
- A Claude the other Mac started comes back into its window after the window slept: it used to wake as an empty shell.
- Details: a command from the other Mac (`remote-run`) runs in a subshell, `(. file)`, so its Claude is the shell's grandchild. Qeepl only looked at the shell's child, saw "zsh", and a window frozen with it saved an empty resume command. The terminal's program (`TerminalPane.program`) is now found through subshells, up to three levels, only through real shells by program name. The jobs chip, the agent's work for updates and the simple view of such windows are fixed with it. Test `FirstChildTests`.
- Claude's panels (`/usage`, `/status`, `/model`, `/config`) opened while it works show whole: the simple view no longer covers them.
- Details: while Claude works such a panel stands between its "✻ …" line and its box. Taller than the window, it pushed the "✻" line over the edge, and the simple view took everything above the box for the conversation and drew it over the limits. Now a panel's last line with "Esc to close" (or cancel, exit, go back) right over the box leaves all from the panel's upper rule as the terminal, the whole terminal when that rule is off the screen (`ClaudeScreen.panelTop`). Checked with a live Claude 2.1.336 in a test copy. Test `ClaudePanelTests`.
- `/context`, `/effort`, `/rename`, `! ls` and the like show in the simple view with what they printed.
- Details: Claude writes such commands into its file as `local_command` records (`<command-name>`, `<local-command-stdout>`), `!` commands as `<bash-input>` and `<bash-stdout>`. Qeepl dropped everything starting with "<", and the simple view covered the printed output with nothing in its place. Now the command stands as a prompt and its output as a block in the terminal's font, without the terminal's colours and without "Done in". A command typed while Claude works goes after its turn and does not split it. A command that hands Claude a prompt (`/loop`, a skill) is an ordinary prompt. Test `LocalCommandTurnTests`.

## 0.4.349
- ⌘A no longer selects the canvas's windows, and in Claude's box it selects the text on the Russian layout too; Shift+Option+arrows select by words.
- Details: the box knew ⌘A by the letter "a", and the Russian layout sends "ф", so the key went on to the canvas, which selected every window. The box now knows ⌘A, ⌘C and ⌘V by the key on any layout, and the canvas leaves ⌘A alone: the M tool selects a group of windows. In the box Shift+arrows select a letter, Shift+Option a word, Shift+⌘ to the edge of the row, over wrapped rows; Backspace takes out exactly what is selected. Shift+Option used to only move Claude's cursor. Test `BoxSelectionTests`.

## 0.4.348
- ⌘A in Claude's box selects what is typed there, and Backspace takes out words selected with the mouse over several rows.
- Details: the canvas took ⌘A first and selected every window (a white frame round the terminal); the box never got it. Now, with the keys in a terminal showing Claude's box, ⌘A selects the box. A mouse selection used to go only when it lay on one row; now Qeepl finds which rows of the box the words came from, puts Claude's cursor at their end and takes out exactly as many letters, a wrap counted. A selection of the whole box goes the way ⌘A takes it. Test `BoxSelectionTests`.

## 0.4.347
- On the minimap the other Mac's windows are grey like your own, and the window in focus has a white edge instead of a lighter fill.
- Details: the amber blocks of mirrors and the amber dashes of the other Mac's notes told nothing and distracted. The active window used to turn a lighter grey and read as one more kind of window; now its fill stays and a white edge runs inside its block (`MinimapView.drawActiveEdge`); a note in focus gets the same solid edge in place of its dashes. A note waiting for an answer stays red. Test `MinimapLookTests`.

## 0.4.346
- In the simple view a numbered item has one space after its number, and quotes in a row look alike: each one's edge starts at its words.
- Details: the number stood on a 20 pt step, so "1." was followed by almost two spaces (7 pt against a 3.8 pt space). Numbers are now right-aligned in a column as wide as the list's widest number, then a space; wrapped lines hang under the words, and "9." and "10." keep their words in one column. In a second and later quote in a row the spacing above the paragraph fell inside the block, and its edge started an empty line above the words; the distance between quotes is now only a paragraph of its own. Tests `SimpleQuoteListLayoutTests` measure the real TextKit layout; checked on a real conversation rendered.

## 0.4.345
- The limits line under Claude's and Codex's input reads in English like the rest of Qeepl: "5h" and "wk", not "5ч" and "нед".
- Details: Qeepl draws the line under Codex itself (`CodexLimits.line`), and `qeeplctl statusline` prints the one under Claude for anyone without a command of their own (`claudeStatusText`); both wrote Russian on a Mac set to Russian, though the interface is English only since 0.4.284. Test `CodexSimpleViewTests`.

## 0.4.344
- Links in the question cards at the bottom left are blue and open on a click.
- Details: links an agent gave with a poll were grey text you could only open from the note. Each one is now its own line (`AskURLLink`): blue like links in the simple view, underlined with the hand under the pointer, and a click opens it in the Mac's browser. Tests `AskDeckTests/testAPollCard` (colour, order, a click on the line) and the hand audit over a question card.
- A new person gets Edge Glow from the first launch: a red light at the screen edge shows where a window waits for an answer.
- Details: `Onboarding.prepareAtLaunch` turns on `canvas.edgeGlow` on a fresh Mac (no `profiles.json`), as it does the Blur background; a Mac that had Qeepl before keeps its setting, and Settings turns it off. Test `OnboardingTests`.

## 0.4.343
- The header of a note that starts with a block for the agent shows the note's real title, not "%% For the agent".
- Details: a window's title is its first ordinary line (`NotePane.titleFrom`); `%% … %%` blocks and folded `::: … :::` sections are now skipped whole (a block without its closing line ends at the first task, as the note reads it), and a note of only a block is called Note. A title saved in the session as such markup is taken from the text again on restore (`isMarkupTitle`). Tests `NoteTitleTests`.

## 0.4.342
- A test copy of Qeepl no longer touches the working one's settings: everything it remembers lives in its own folder.
- Details: a copy with `QEEPL_SUPPORT_DIR` wrote into the shared `com.empq.qeepl` domain, and on 03.12 the copy recording the landing video gave the working Qeepl on the Air an old `whatsNew.lastVersion` (a needless "Updated" banner) and `onboarding.pending` (a new person's first launch). Now with `QEEPL_SUPPORT_DIR` `main.swift` first swaps `UserDefaults.standard` for the settings in `<folder>/Defaults.plist` (`CopyDefaults`), so AppKit's own writes go there too, and the copy does not see the working settings. Checked with a live copy: no key of the Air's working domain changed. Tests `CopyDefaultsTests`. The daily simple view check turns the simple view on in its copy itself (`QEEPL_SIMPLE=1`); it used to take it from the working Qeepl's settings.

## 0.4.341
- New toasts at the bottom of the canvas: a glass bar in the middle and light of the message's colour rising from the bottom edge of the screen. Green is done, orange waits for you, red is an error, blue is news, a white ring is work in progress.
- Details: variant 5, "Light from below", of the toasts page. `Toast.show` takes a kind (`ToastKind`), a progress share and a button (`ToastButton`); every call site got its kind. The words float up one by one, the bar comes in on a spring and slides down when it goes, under Reduce Motion it only fades. The words before the first ": " or ". " are the title, the rest is quieter (a colon inside quotes does not count). A long text is cut to the bar, the whole of it shows under the pointer. The bar keeps clear of the question deck, the minimap and the side panels (`toastChrome`) and stays while the pointer is on it. The light is drawn as a picture (`ToastGlowView`), like the edge glow.
- Three toasts got a button: Undo on "Note archived" puts the note back where it was, Unlock on "Unlock this terminal before dropping files" unlocks the terminal, Open on "New poll in …" flies to the note with the poll.
- Details: Undo goes through the same canvas history as ⌘Z (`reopenClosed(id:)`), and the note leaves the archive. Test `testUndoOnTheToastBringsTheClosedNoteBack`; `HandCursorAuditTests` checks the hand over the button.
- Sending files to the other Mac shows real progress: the bar fills from left to right, the ring of the icon grows, the percent is on the right; done turns the ring into a tick.
- Details: a progress with the same words moves only its fill, no new words (`setProgress`), test `testAProgressMovesOnWithoutNewWords`. Bench without a pointer: a test copy with `QEEPL_DEV_BENCH=1`, IPC `bench-toast {text, kind, progress, button, seconds, hide}`.

## 0.4.340
- Qeepl no longer quits when a switch or a close of Settings is scrolled out of the panel.
- Details: 0.4.339 gave the Settings switches (`AccentSwitch`) and icon buttons (`IconButton`) a hand rect of their own, the seen part of the view. A view scrolled wholly out of sight has none (a null rect with an infinite origin), AppKit throws on it (`isfinite(aRect.origin.x)`) and Qeepl quit. Now the hand covers only a seen part (`cursorArea`, `addHandCursorRect`); `testAButtonScrolledOutOfSightAddsNoCursorRect` reproduces the crash.

## 0.4.339
- Over every button of Qeepl the hand stays for as long as the pointer is on it and no longer turns into the arrow: the What's New close, Settings, the update banner, window headers, menu cards.
- Details: a pass with the real pointer on the Air showed AppKit itself sets the arrow (`_clearOverrideCursorAndSetArrow`) while it routes the entering and leaving of tracking areas, after every event monitor. That happens whenever views under a resting pointer change: a window falls asleep or wakes, a picture stands in for it while the camera moves. Zoomed out there are more windows, so the arrow came more often. Now after AppKit handled a mouse event the canvas sets its cursor last (`CanvasViewController.settleCursor` from `QeeplApplication.sendEvent`), from one decision for every case (`canvasCursor`: a window edge, the hand over what can be clicked, a view's own cursor).
- Settings switches (`AccentSwitch`) got the hand, close and icon buttons (`IconButton`) their own cursor rect.
- Details: `HandCursorAuditTests` walks every view of the canvas with What's New, the update banner, each Settings page, windows and a right-click card open and checks the middle of every visible clickable thing; a new button without the hand fails it. It is what found the switches and the plus of an empty cell.
- Windows under a panel no longer change the cursor over it: no terminal I-beam over the empty part of What's New, no resize cursor from a window edge under a button.
- Details: a window edge counts only where no panel lies (`overCanvasChrome`), a cursor update from a view covered by another window or a panel is muted (`coveredCursorUpdate`), and a button covered by a panel no longer sets the hand (`HandCursorTracker` checks the button is on top). The plus of an empty cell beside a window shows the hand, not the resize cursor: a button of the canvas beats the grip strip outside a window.

## 0.4.338
- While a woken or restored terminal brings up Claude or Codex, a spinner turns at the right of its header. A question mark shows while Claude asks whether to trust the folder, a mark when the program is not up after 3 minutes or ended first, and the pointer over it says what happened.
- Details: `RestoreTrustWatch` watches the start until the program draws its screen (`ProgramStart`: starting, asking, stuck, exited), `TerminalPane.watchStart` hands the phase to the header (`TitlebarView.start`, `startChip` with `ChipSpinnerView`). A mark stays until the person types in the terminal. Tests `RestoreTrustTests`.
- Qeepl answers Claude's folder trust question again even when Claude shows it later than two minutes after the start (03.12 a window on a loaded Pro just stood there).
- Details: the two minutes count from when the question shows, not from the start; no answer goes once the person typed in that terminal. Test `testADialogThatShowsLateIsStillAnswered`.
- After an update installs, the working Qeepl comes back even with a test copy of the same app running beside it.
- Details: on 03.12 Sparkle's relaunch went to a copy with its own `QEEPL_SUPPORT_DIR` running from /Applications, and the Air was left without its canvas. Before quitting for the install Qeepl leaves a `RelaunchGuard` process: it waits up to 90 s for the working copy (this executable without `QEEPL_SUPPORT_DIR`) and starts one with `open -n -g` if none came. The daily simple view check runs Qeepl from its own copy. The unused `AppDelegate.relaunch` is gone. Tests `RelaunchGuardTests`.
- The hand over a window's header no longer turns into the arrow, at any zoom.
- Details: AppKit sets the cursor from the cursor rects each time it builds them again, which it does whenever a view that has some moves; a canvas zoomed out shows many, and a header without a rect of its own got the arrow until the next move. The header now has a hand rect (`TitlebarView.handArea`, without the resize grips and within its bounds: on the canvas `visibleRect` is wider than the view), its buttons a pointing one, and leaving a button sets the canvas's cursor rather than the arrow (`HandCursorTracker.cursorAt`). Test `HeaderCursorTests` at zoom 0.25, 0.5, 1 and 2.

## 0.4.337
- "[Image #N]" in Claude's box opens the picture you just pasted again, not the one before it.
- Details: Claude keeps every picture pasted into its box as `images/<N>.png` of its session under /tmp/claude-<uid>, right at ⌘V; the tag now opens that file (`ClaudePictures`, the session from the hooks or `sessions/<pid>.json`), and the file wins over an earlier guess. Qeepl's own queue of pastes is the fallback while the file is not there yet: a paste that never got its tag no longer stays first for good and hands its picture to the next tag, entries older than 15 s are dropped (`pasteForgottenAfter`). Tests `testAPasteThatNeverGotItsTagDoesNotShiftTheNextOne`, `testATagOpensClaudesOwnFileOfItsNumber`.
- A selection in Claude's simple view is blue as soon as the mouse moves, and copies everywhere, in a quote, code, a table or a list, with ⌘C and with right click, Copy: exactly the words selected.
- "[Image #N]" that Claude wrapped onto the next row opens from either half, and a right click on it gives Copy Image.
- A page of Settings slides in from the right on a click on its row, as it slides out on the way back.
- The chat in the simple view no longer jumps when Claude's "✻" line comes and goes: the room for it above the box always stays.
- A picture copies the way it does in Telegram: a picture from Claude opened full screen copies with ⌘C, and a right click on its tile under the prompt, on the open picture or on "[Image #N]" in Claude's box gives Copy Image. Paste it into another terminal with Claude (Ctrl+V), into Telegram or into Preview.

## 0.4.336
- The "What's New" banner after an update no longer covers the header of Settings: while it shows, the Settings panel starts under it, as the tools do, and moves back up when it goes.

## 0.4.335
- Every field in Settings looks the same: a preset's name and command, the bot's token, the Cloudflare token and a profile's name share one colour, edge and text inset, with the focus ring inside the edge.

## 0.4.334
- A preset's command in Settings wraps only at a space or a slash, never inside a word: "claude" no longer breaks into "claud" and "e".
- Under the top card of Settings only the empty edges of the pages before show, without their text.
- Every button in Settings looks the same, grey, in rows and on pages.
- Hints on the Settings pages are short, one line each.

## 0.4.333
- Settings opens as a panel at the right edge of the canvas instead of a window: ⌘, opens and closes it, a click on the canvas or Esc closes it, the canvas and its windows stay in sight.
- What were separate windows and dialogs of settings are now pages of that panel: terminal presets and each preset, the Dmitry Manager bot, note sharing (Cloudflare), folder access, profiles (new, rename, delete) and the gestures and keys. A deeper page lies as a card over the one before, whose edge shows on the left; a click on that edge or the arrow in the header goes back.
- A preset opens as its own page with its name and command; rows in the presets list still drag to a new place.

## 0.4.332
- A picture of a terminal in the simple view (⌘⇧C) is now what the window shows: the conversation, Claude's box and the line under it, not Claude's raw screen under the simple view. The same for a window off the screen, a sleeping one and at any zoom, always at the same sharp size.
- The Screenshot button and the map in Telegram, and window pictures for agents, give the same as the screen.

## 0.4.331
- A dock in the way turns a softer red: a muted coral as bright and as rich as its usual blue, band, both lines and knob. The knob's jolt and the clip's shake stay.
- Task circles in a note sit right in the middle of the line, on the middle of the capitals: before they sat about 2 pt low. The folded thread badge and the poll's option circles line up the same way.
- ADE Office is gone from Qeepl: no row in Settings > Integrations and no way into the game from the minimap. The minimap still comes a little closer under the pointer, and a click on it takes the camera there.

## 0.4.330
- Entering ADE Office feels like a game: Qeepl's windows go dark as if the light went off, and in the dark house the rooms light up one by one, some lamps blinking first. On the way out the house goes dark and Qeepl's windows light up in place. Needs ADE Office 0.1.4; with an older one the game fades in as before.
- A dock in the way is plain to see: when a window refuses to shrink, the whole dock turns bright red, band, both lines and knob, the knob gives a jolt and the clip shakes. A second later it is blue again; every new try shows it anew.
- Dmitry Manager Bot in Settings looks like ADE Office: Connected with a green dot and a Disconnect button. Disconnect turns the bot off, it stops listening to Telegram and sending notifications, but keeps its token and owner; Connect turns it back on. A click on the row opens the bot's window.
- Switches in Settings are blue when on, like in macOS System Settings, even after a click on the canvas leaves Settings in the background. The green status dot sits right in the middle of the words beside it.

## 0.4.329
- The minimap shows your windows again: since 0.4.327 it drew the map once at launch and never updated, so a canvas of dozens of windows showed only the camera frame and one window.
- Docking holds a size by one rule on every side: a window refuses to shrink only when the new size would pull a dock apart. A note docked under a terminal now shrinks from the bottom (0.4.328 refused it); the edge with the dock stays, the others move freely.

## 0.4.328
- Docking holds a window's size: a window no longer shrinks so that one of its docks comes apart; undock first. Beside its neighbours it keeps covering what they dock to (a note beside two stacked terminals stays two cells tall), and docked above or below one it does not shrink at all. Growing works as before.
- On a try the window keeps its size, and the knob in the way turns red for a moment and shakes; only the docks in the way do.
- Agents resize windows in grid cells with `resize` (MCP `qeepl_resize`); a refusal names the docked windows in the way.

## 0.4.327
- The minimap no longer slides sideways when you hover it to enter ADE Office. The panel, its border and corners stay put; the map inside comes 6% closer from its middle in 150 ms, clipped by the rounded edges.
- The map is its own layer inside the panel, so the hover animates without redrawing it; the click, the hand cursor and the minimap's fade work as before.

## 0.4.326
- Quoted lists keep normal spacing after numbers and bullets. Wrapped lines align with each item’s text, and nested lists keep their depth.
- Connect the local ADE Office beta in Settings > Integrations. The minimap opens the game over the canvas; Escape or its minimap returns with the camera preserved, and a room double-click returns to its window. The beta requires the separate ADE Office.app in Applications.
- A subscription streams window geometry, agent activity and docking changes to the game. Without subscribers the new world channel does no snapshot work; a game failure restores the canvas while terminals keep running.

## 0.4.325
- Panning no longer shows old note estimates or progress colors. Animated notes stay live; static notes still use cached pictures.
- Text, formatting and scrolling invalidate cached content. An already displayed stale picture disappears immediately while the camera keeps its visible position.

## 0.4.324
- Updates no longer wait for agents to finish. Terminals survive relaunch, so staged updates install after a three-second typing pause; update-status and the installer share that rule.
- Notes keep equal left and right margins. Layout cannot shift the wrapping text document sideways; vertical scrolling and the caret are preserved.
- Zooming keeps Claude’s input in place. A conversation hidden only for a cached picture remains logically shown during layout, preserving its input position and viewport.
- Waiting for a partner survives changing status marks. Say, read and wait normalize both names; hook suggestions and reply tracking use the window ID.
- Connection status stays readable. Its opaque badge remains bright above a dimmed mirror, including while the canvas moves. Offline mirrors show the connection state instead of Asleep.
- Reconnecting also tries saved routes. A stale Bonjour service no longer excludes the fallback address; a missing canvas snapshot times out after 30 seconds and reconnects.
- Pinching stops residual canvas scrolling. Momentum from the previous pan no longer fights zoom; the diagnostic log records rejected or delayed zoom events.

## 0.4.323
- Sleeping Claude windows no longer lose the top of the conversation and the cursor. Below 50% zoom windows sleep and show a still; Claude's terminal stands lower by the empty rows under its box while the conversation covers the window to its top, but the still was taken of the terminal's frame only, and everything above it stayed empty (228 points, a third of the window, in one report). The still now covers all the conversation covers, and the terminal's cursor, drawn apart, goes into it.

## 0.4.322
- Scrolling a window right after the canvas moved goes as one strip. While the canvas moves and a quarter of a second after, a window shows its picture; a scroll then moved Claude's live box under it while the conversation in the picture stood still until the picture went. The window's picture now goes the moment the wheel reaches the window.

## 0.4.321
- Pictures of the conversation no longer stand over the window's title bar while zooming or panning: in the window's picture shown while the camera moves, tiles were drawn whole, even when scrolled past the conversation's top. Only the part of a tile that shows goes into the picture now.

## 0.4.320
- The dotted line between steps is thicker and runs right through the middle of the dots: its middle was taken from the width of the "●" character, which has room on its right, so the line stood right of the dots. It is taken from the drawn circle now (dot and line meet to the pixel), twice as thick. And the line joins not only opened steps but the steps shown while Claude works: any blue steps in a row.

## 0.4.319
- Claude's opened steps are joined by a dotted line: a thin vertical dotted line in the same blue runs from each step's dot to the next, so the steps read as a sequence. It grows in and fades with the steps.

## 0.4.318
- Every "[Image #N]" in Claude's box opens its own picture. Qeepl kept a number's picture after the prompt went; a new session of Claude counts from 1 again, so a new "#2" opened the long-gone old one (nothing) and "#3" opened the picture of #2. A number no longer in the box is forgotten now.

## 0.4.317
- Window title bars look exactly as at rest while the canvas moves. Titles, the "Asleep" chip and the memory were macOS's own labels, which the screen draws thinner and dimmer than any picture of them comes out: titles got brighter on the move. Qeepl draws them itself now, the same on the screen and in the picture. And a dimmed (sleeping) window's picture lay over its live frame and was faded a second time, darkening the title bar; it now lies inside the frame, which stays live with its fading. Checked by measuring the same pixels at rest and on the move: the difference is at the level of the letters' antialiasing.
- Claude's question is always shown whole. A question too tall for the window Claude cuts to its last line itself ("│ … ?", "↑ 6 more lines" under the options), and the simple view never showed Claude's questions, only the answer once picked. The question and its header now come from the conversation's file and stand in the conversation with Claude's words before it, and a window with such a question opens on it: the question on top, Claude's options under it. The wheel or a key brings the whole menu back, as before.

## 0.4.316
- A window's title bar looks the same while the canvas moves as at rest. Its picture was faded twice, once as drawn like the window and once more on top: a sleeping window's title bar all but vanished and its "Asleep" chip, bright at rest, went dim. The picture is now exactly as faded as the window.

## 0.4.315
- Sleeping windows really stay whole while the canvas moves, right after a restart too. In 0.4.314 the terminal's still went into the window's picture once: right after a restart, before the terminals had their text back, the still was empty, and so were sleeping windows on the move. The still now stays live under the picture (as a GPU terminal does) and shows the moment it is retaken.

## 0.4.314
- ⌘Z brings back a window of the other Mac closed from here, too. It closed on its own Mac and went into that Mac's history only, so ⌘Z here brought back an older window of this Mac. Closing a window of the other Mac now leaves a step here, and ⌘Z (and ⌘⇧T) asks that Mac for exactly that window back, terminal or note; ⌘⇧Z closes it again. Both ways, with 0.4.314 on both Macs.
- Sleeping windows no longer go empty while the canvas moves: their picture was drawn without the terminal's still (shown straight on a layer, which ordinary drawing does not see). The still is drawn into it now; the window looks as at rest, as dim.
- "[Image #N]" in Claude's box opens in a window of the other Mac too: a picture pasted there was sent to that Mac but not kept here, and only the newest opened (it was still on the pasteboard).

## 0.4.313
- The keyboard no longer leaves the window you type in. To draw a window's picture, 0.4.312 hid its terminal for a moment; hidden, the terminal lost the keyboard, and every second keys went nowhere with the system's beep. Nothing is hidden for drawing now, and the window you type in is never a picture.
- Sleeping windows stay dim while the camera moves: their picture showed them at full brightness, text and all.
- Windows fall asleep and wake around 50% zoom only once the camera rests, two a frame; all at once in the middle of a pinch, each drew its terminal and a far zoom stalled. A picture drawn sharper serves smaller zooms too instead of being drawn again.

## 0.4.312
- Panning and zooming no longer draw the windows again. While the canvas rests, each window near the screen is drawn into a picture beforehand: its title bar, simple view, ticks, note, all but its live terminal (which the GPU draws itself). While the camera moves, the picture stands in for those parts and the GPU moves and scales the canvas: AppKit draws nothing meanwhile. Nothing can come in black: the picture and the terminal exist whole, even past the screen's edge; a window with no fresh picture stays live and AppKit leads the camera as before. When the camera rests, the live windows come back two a frame, the nearest first. On a stand of six Claude windows in the simple view and six terminals: panning 1.07 → 0.28 s of main thread, a pinch 1.15–1.4 → 0.29 s, and the frame with pictures matches the live one pixel for pixel.

## 0.4.311
- No more black patches of windows while scrolling and zooming out. 0.4.310's lens also showed what AppKit had not drawn yet: zooming out and panning, windows coming in from past the edge were black for half a second, and drawing them by force only added lag. The lens now works only while you zoom in, within what is already drawn; zooming out past it and panning are drawn by AppKit at every step again, as in 0.4.309. A pinch in and back within the frame still barely loads Qeepl: 0.27 s of main thread against 1.44 s on the stand.
- Panning loads Qeepl less. The prompt ticks no longer refresh while the camera moves (5% of the Pro's main thread) nor ask the window server what lies under the pointer on every mouse move, only over a tick (3%); the simple view reads Claude's file on only when macOS says it was written, without asking its size at every look (3%).

## 0.4.310
- Pinch and wheel zoom no longer draw the windows again at every step. macOS drew the text of every window in sight anew at each step of a pinch: two thirds of the Pro's main thread, and a second or two of stall with dozens of windows in view. While the fingers move, the GPU now scales the windows' finished picture (a "lens"), and AppKit takes the real camera and draws the windows once when the pinch rests for 0.15 s; zooming out it fills the edges every fifth of a zoom, zooming in it sharpens past 2.4×. On a stand of six Claude windows and six full terminals a pinch 0.6–1.0 and back three times went from 1.43 s to 0.41 s of main thread. Pans and fly-tos stay as they were: through the lens they would bring windows in from the edge undrawn.

## 0.4.309
- The simple view costs Qeepl less. Every window had its own clock that looked at its screen four times a second and asked the disk for the size of Claude's file: 3–9% of the main thread on a Pro with 46 windows while the camera moved. One clock now serves every window and stays quiet while the camera moves, and macOS tells Qeepl when Claude writes its file instead of being asked.

## 0.4.308
- Claude's answer no longer hides in the steps. Steps are only the words Claude went on from with a tool ("Found the invoice, looking at it…"). Whatever it wrote before it stopped is said to you and stands whole with an orange dot, even when a hook woke Claude and it added one more message. Only the very last message used to count as the answer.
- Claude at work always shows. "✻ Compacting conversation… (3s)" was not taken for its working line (two words before the "…"), the simple view covered it and the window looked idle. Such lines are known now, and when Claude works (its "esc to interrupt" under the box, or its state) with no line of its own in sight, the simple view writes "✻ Working… · since 9:18" itself.

## 0.4.307
- Claude's words between steps have blue dots too, in opened steps and while it works. Only its answer keeps the orange dot, so the answer stands out among the steps.

## 0.4.306
- The dots of folded steps ("2 steps · 4 min") are blue, the colour of the times under a turn. They were Claude's orange and ran together with the dot before its words.

## 0.4.305
- A question of Claude's that fills the window scrolls with the wheel: the menu moves down and what Claude wrote before it comes in above, as under the input box. The simple view used to step aside and the terminal jumped back to the end on every output, so what the question was about could not be read.
- A terminal you scrolled back stays where you left it while the simple view is away.
- A question taller than the window, with even its first options scrolled away by Claude, is still found by its "Enter to select · ↑/↓ to navigate" line.

## 0.4.304
- Claude's questions in the simple view are Claude's own menu again, as in a plain terminal. The bubble with buttons is gone: it showed only the end of the question (Claude cuts it at the top, "↑ 3 more lines"), no descriptions of the options, and words typed through "Type something" went in unseen under it. The conversation stays above; from the rule over the question down it is the real terminal: the whole question, the descriptions, the field for words, the arrows. When the menu fills the window, the simple view steps aside. The deck of questions in the corner of the canvas stays.
- Your answer to Claude's question shows in the history as a prompt. It was nowhere before, and Claude seemed to ask the same thing twice. Claude's words before the question (what it did and what it asks about) stand as the turn's answer instead of hiding in folded steps, with an "Asked you" line under them.

- Terminals are drawn by the GPU. Every terminal on screen used to draw its text again on the CPU on each frame of a pan or zoom, and macOS 26 rasterises it anew at each scale. SwiftTerm now draws it with Metal: on a stand of six Claude windows and six terminals full of text the main thread is 17–30% less busy panning and 38% less zooming, as sharp at any zoom. A sleeping window's terminal goes back to the CPU for its picture and to the GPU when it wakes; window snapshots are drawn on the CPU too. Off: `defaults write com.empq.qeepl terminals.gpu -bool false`, then restart.

## 0.4.302
- Zooming no longer freezes: since 0.4.299 every window falling asleep below 50% drew its simple view into its sleeping picture at once. Windows now fall asleep at once and the simple view joins the picture later, one window at a time, only while the canvas rests.
- Scrolling the simple view no longer draws the whole conversation again on every step of the wheel.

## 0.4.301
- A terminal with the simple view scrolls again while the simple view is hidden: the wheel stayed with the hidden view and did nothing. Now it stays with the view only for two seconds after it hides, then the terminal itself scrolls.
- Claude's question with options shows as a card even when Qeepl did not know Claude was working (after a restart the window looked idle and the question stayed a bare menu). Claude's question is recognised by its "Type something" and "Chat about this" options.

## 0.4.300
- Windows of different sizes trade places on a drop. A one-cell window dropped on a two-cell one (and the other way) used to go aside; now whole blocks trade places: the small window's neighbour goes along with it and the tall one takes both cells. Along one column windows shift like a list, and the dropped window lands right after the one it was dropped on. The blue cells show where each window goes; docked pairs are never torn apart.
- The simple view setting is called Simple Terminals.

## 0.4.299
- Agents live through a restart of the Mac. On a restart macOS killed Claude and Codex before Qeepl wrote its session, and their windows came back as bare shells. Qeepl now remembers which agent each window ran at its last save and goes on with its conversation after the Mac restarts; an agent you closed yourself stays closed.
- Sleeping windows sleep whole: the conversation of the simple view is part of the sleeping picture instead of staying live over it and being drawn again on every frame of a pan. Sleeping pictures are taken again after Qeepl restarts, so sleeping windows no longer come up empty.
- With Option a sleeping window can be closed by its red dot and resized by its edges, not only moved.
- An agent in a terminal with no docked note answers and asks right in the terminal and does not start a note on its own.

## 0.4.298
- Notes draw straight again: lines no longer run into each other, the agent block's frame holds all its lines, and "Done" and the other folded rows sit on their buttons. 0.4.296 took the glyphs away from the archive's hidden lines for speed, and layout and drawing went apart; that is gone, the other speedups of note edits stay.

## 0.4.297
- Windows appear whole again while the canvas moves, with no black boxes filling in by chunks. That was a patch from 0.4.295 that put off exactly the redraw a window coming onto the screen needs; panning is as before it. The real fix (a camera of our own that moves finished pictures of windows on the GPU, as Maestri and Grand Central Terminal do) is being built on a test copy and ships only when a measure on a canvas of dozens of terminals confirms it.

## 0.4.296
- Agents' writes to big notes no longer make the canvas stutter. Each agent write to a 300 KB note (a Done archive of 336 tasks, 99% of its text) cost about half a second of the owner Mac's main thread: the note was replaced whole, restyled and typeset again, and the task order was worked out three or four times over. The Pro's profile during a pan: 41% of the time on taking note edits from the Air. Now only the changed part is replaced, a folded archive is not restyled, typeset or scanned for links, and the same text is not laid out twice. Measured on that very note: an edit 490 → 130 ms, the order pass 117 → 40 ms, the same text again 2 ms.
- Codex's simple view no longer drops a long turn. Codex worked an hour with screenshots and its prompt ended up 72 MB from the end of its conversation file, beyond the 48 MB Qeepl reads, so the turn was thrown away and the bare Codex terminal showed. Such a turn now shows without a prompt band, with its steps and answer.
- Esc in Claude or Codex ends the turn in the simple view with "✻ Interrupted · time · day" under its folded steps, where "Done in" stands otherwise. The steps used to just vanish, and it was unclear whether the agent stopped or was still working.
- Claude's status line names the effort beside the model, "Opus 5.5 high", as Codex writes "GPT-6.1-Sol medium".

## 0.4.295
- The canvas pans smoothly near windows too. The real cause of the lag: on every frame of a pan macOS 26 drew all the text of each window crossing the screen edge again on the CPU, because its visible part changed; among a dozen windows of text a frame cost more than a frame, a slideshow that slowed the whole Mac. While the canvas moves such windows now catch up on their new edge three a frame, and all of them the moment it stops. On a test copy at zoom 0.6 the main thread while panning: eight notes 74% → 13%, eight terminals 71% → 16%, four of them printing 78% → 21%; at zoom 1.0 70% → 16%. Terminal output stays live, no pictures. A window coming in from the edge can be half drawn for a fraction of a second.

## 0.4.294
- Pictures of windows while the canvas moves (0.4.292) are off: among a dozen working windows they made it worse, down to a slideshow that held up the whole Mac. Every new stroke drew each window again into a picture, and the pictures went to the screen with a colour conversion; on the Pro the main thread was 87–92% busy during a pan, up to a third of it on those pictures. Panning is as in 0.4.291 again, and the camera still stops on whole pixels.

## 0.4.293
- A poll card in the bottom left corner shows the links the agent gave with its options. A poll is often about a page ("eight worlds on ?v=4"), and without the link the card lost its sense. The links stand as plain text under the question, three at most, only from the agent's words since your last answer. The note's name sits closer to the question, with one even step from the question to the links and from the links to the answers.

## 0.4.292
- Panning and zooming over windows full of text is smooth: while the canvas moves the windows in sight show pictures of themselves and come back live a quarter second after it stops, as in Figma. macOS rasterized the text of every visible terminal and note again on every frame of a pan: with eight terminals of text the main thread was 89% busy at zoom 0.6 and 57% at 1.0, now 24% and 21%. Windows turn into pictures two a frame so the first frame does not stall; the one you type in, the one in your hand and windows with pictures in their conversation stay live. The camera moves on whole screen pixels, so the pictures stay sharp.
- Codex's limits line reads Codex's conversation file at most every 20 seconds and from its end (128 KB, not a megabyte): it read a megabyte on every look of the simple view and was Qeepl's biggest work on an idle Pro.

## 0.4.291
- The canvas moves lighter still while agents work: on 0.4.289 the Pro's main thread was still busy 94%, now mostly redrawing terminals. Claude's spinner and Codex's shimmering line redraw a terminal ten times a second and more, and nearly all of it lies under the simple view: a terminal now asks to redraw only the rows in sight under the view. Windows off the screen and sleeping ones are looked at once a second.

## 0.4.290
- A poll you are writing in stays where it is and open, even once the agent answered the first part of your answer: it used to fold into a badge and go down under the open tasks while you added the rest, hard to find. It holds while the caret is in it and the note is in your hands, or for a minute after you last typed there; then it folds as before and opens with a click on the badge in its row.
- The line under Codex's box and the cover over Claude's hints are laid out again only when something changed, not on every look of the simple view.

## 0.4.289
- The canvas moves without stutters or stalls while agents work: during a pan the Pro's main thread was busy 97% of the time. The simple view looked at every window with output up to 33 times a second, the prompt ticks asked the system where the pointer was and hit-tested the whole canvas on every new line, and Codex's turning bullet was drawn on the main thread. A window you are not typing in is now looked at four times a second, the ticks refresh at most ten times a second and leave the pointer alone unless it is over them, the other Mac's conversations are rebuilt only when new words come, Core Animation turns Codex's bullet, and views get a frame only when it changed.

## 0.4.288
- The canvas moves smoothly again while agents work: the simple view rebuilt the whole conversation, thousands of messages, on every output of a working agent, a third of the Pro's main thread. It is built again only when the file has something new, windows off the screen are looked at once a second, and the view is not laid out again when its size did not change.
- Claude's windows no longer jump while it works: the rows under its spinner come and go (a tip, the spinner's line wrapping as its numbers grow), and the simple view moved the whole conversation a row up and back several times a second. It follows such a row once it holds for 1.5 s.
- An agent's report (a table, a heading, a list, a long text) no longer hides in the folded steps when more steps came after it: it stays open where it was said, the steps before and after fold each into a line of their own.
- Folded steps open and fold in place: their line stays where it was clicked. They used to open upwards and fold downwards, and the line had to be found again.
- A queued prompt stays in sight while Claude waits on the API ("Waiting for API response · will retry in…"): the simple view did not know that line and covered it with the queued prompt, which showed only when Claude took it.
- A turn that ended without a word (an agent told no answer was needed) gets its "Done in …" line; nothing under the prompt looked as if it was never taken.
- The line under Codex's box stands halfway between the box and the window's edge, with air over and under it as under Claude's, and Codex's own pink line no longer comes back while a long prompt is typed in its box.
- A working Codex shows its "• Working (… • esc to interrupt)" line, its bullet turning like Claude's spinner in Codex's blue; the view covered it when Codex's tip stood under it.
- Claude's hints on the window's last row ("Image in clipboard · ctrl+v to paste" and others) are covered: only air stays under the mode line.
- The picture viewer's caption is white on a see-through dark plate, as in Telegram; dark letters on orange read badly.
- An idle Claude window no longer turns red again seconds after it is clicked: Claude clears its state when its window is looked at, Qeepl took that for Claude's end and its old burst-then-quiet guess painted the window "Done" on the next status line redraw.
- A second Return on an empty task in a note makes the line plain and takes its field along: no "Comment" box is left under it.
- Docked agents keep their useful links in their "%% For the agent" block: while a note has none, Qeepl asks for it in the answer to every task write and before each of Claude's prompts, and a link or path given in a task's reply but missing from it is asked for there; Claude and Codex alike, fresh ones too.
- A poll answered in chat gets marked in the note: before each prompt Claude is given the note's open polls with their options and told to mark the person's choice first (`choose`); Codex is told the same when it reads the note or starts a task.

## 0.4.287
- Claude's hints under its lines ("ctrl+y to paste deleted text", tips, "/rc") no longer move the terminal: they go under the window's bottom edge. Under Claude's box only the status line and the mode show; the list Claude opens for "/" and "@" still shows whole.
- A finished agent (a red window) is in the notification list at the top left until its window is opened. "Finished" still goes neither to Telegram nor to macOS notifications.
- The line under Codex's box has a row of air above it, as Claude's has, and it selects and copies just what it shows; Codex's hidden rows used to be copied instead.

## 0.4.286
- `qeeplctl partner say --to "Qeepl"` reaches the window named exactly "Qeepl", not any window with the word in it: the other Mac's "Qeepl Helper | user" used to catch a message meant for the Claude "Qeepl". An agent's spinner in front of the name ("✳", "⠙") does not count.

## 0.4.285
- Under Codex's box there is one line, as under Claude's: "GPT-6.1-Sol medium · 5ч 37% · нед 12% (4) · Codex", "Codex" in blue, an empty row under it. Codex's hints, warnings, folder, conversation name and profile are covered: Codex cannot turn them off, so Qeepl lays its own line over them. The limits come from Codex's conversation file and reach the other Mac's copy.
- Sleeping Codex windows get a quiet "Codex" chip beside "Asleep", so Codex stands out among similar titles; Claude's windows get none.
- "[Image #N]" in a sent prompt is always lit orange, as in Claude's box under the pointer, and opens nothing: the tiles under the prompt do. The picture viewer signs each picture with its number, like a photo caption in Telegram.
- "⎿ Queued · ctrl+enter to send now" under a waiting prompt is a line of its own at full size, as Claude has it; Claude's "… +8 lines" fold is left out.

## 0.4.284
- Qeepl's interface is English only: the language choice is gone from Settings and the language of macOS no longer counts. The Telegram bot still speaks the language of macOS.
- ⌘Z and ⌘⇧Z after typing in a terminal undo and redo the text in Claude's box again, instead of moving windows: the canvas's own shortcuts took ⌘Z before the terminal was asked.
- A right click on a note opens its card again (Lock Window, color, light note): the click went on to the canvas, whose Terminal/Note card took its place.
- A note docks to Codex as it does to Claude, on one Mac and across Macs; Codex follows it through the qeepl MCP.
- The simple view's "Done in …" line shows the day too: "Done in 4m 57s · 1:33 am · Nov 30".
- A click outside the window search closes it: a search left open kept its found window almost opaque, even asleep.
- Option and a click move the cursor in Claude's box, as in Terminal; with Option down the pointer over the box is a crosshair. A plain click no longer moves it: a click to come back to the window moved the cursor unnoticed. Option and a click elsewhere on a window still add it to the selection.

## 0.4.283
- A click on the words in Claude's box puts the cursor there; only the arrows did before. Claude has no mouse of its own, so Qeepl moves the cursor with arrows: up or down to the row first, then left or right. A click past the end of a row goes to its end. Windows of the other Mac too.
- A turn Claude starts by itself, without a prompt (a background task finished, a hook woke it), gets an orange line of its own in the simple view and its own "Done in". The line shows as soon as Claude works again. Its words used to stick to the turn before and take the place of its answer.

## 0.4.282
- A prompt that starts with pasted text shows in the simple view again. Claude Code wraps a paste in `<pasted_content>`, and Qeepl took everything starting with "<" for Claude's own lines and left it out. Prompts one Claude hands another (`partner say`) were missing the same way: they always come in as a paste.

## 0.4.281
- Terminal presets drag properly: the rows around part to show where the dragged one lands, and no text lies on other text. Each row has a six-dot handle with the hand over it; the words under the table are gone. The table is made of views now, not old cells: with cells AppKit did not move the rows.
- The choices in Settings (language, background) are drawn anew: light dividers instead of near-black ones, the same room around every word, the hand over them.
- ⌘V over words selected in Claude's box, with the mouse or the keys, replaces them, as typing and Backspace do; Ctrl+V with a picture too. The paste used to go in beside them.
- The Settings section "Telegram" is "Integrations". What stayed English in the Russian interface is translated: the preset table's headers, the simple view's "Done in" line, the window gap's unit, the notices "Waiting for your answer" and "Poll: …", the note's undo names, the picture viewer's arrows, the Cloudflare messages. The Settings row is now "Simple View for Claude and Codex".

## 0.4.280
- Codex gets the simple view too: its prompts as bands, its words between steps, the answer with Markdown and tables, and at the bottom its real "›" box and model line. While Codex works its "• Working … esc to interrupt" line stays the terminal.
  - Qeepl reads the conversation from Codex's file (`~/.codex/sessions/…/rollout-*.jsonl`). Codex keeps these files in one background server for all its windows, so Qeepl picks a window's file by the folder Codex was started in and by its prompts or the conversation's name on that window's screen.
  - When Qeepl cannot read Codex's screen or file (Codex updated and changed something), the plain terminal stays and an error with Codex's version goes to the log and telemetry. The same for Claude's file.
  - GLM, Kimi and other models run inside Claude Code get the simple view as Claude.

## 0.4.279
- Presets in the Terminal Presets window can be reordered: drag a row up or down. A new terminal offers them in that order, so Codex can come second. Several selected rows move together.

## 0.4.278
- Selecting with the mouse in another window's simple view makes that window the active one, as a click does. The keyboard went to the new window while the frame and the scrolling stayed with the old one. A press that reaches a window past the canvas's own handler (the simple view takes even the first press while Qeepl is behind another app) now activates the window itself; terminals and notes do the same.

## 0.4.277
- The seam's knob undocks again, a pair with one window asleep too. The neighbouring window's edge took the press and started a resize instead.
- Words selected with the mouse in the simple view stay in the selection blue, and ⌘C copies just them. The keyboard went to the terminal, the selection turned grey and the wrong words were copied.
- A selection on a working Claude's "✻ …" line no longer vanishes. Claude redraws that line several times a second and the terminal dropped the selection; Qeepl now keeps the highlight and the words until the next press or key, and ⌘C copies them.
- With the Blur or Solid background the plus in a free cell beside a window shows without Option: such a canvas takes clicks as with Option anyway.

## 0.4.276
- Qeepl's icons now come from Lucide, each with a motion on what it means. The cross grows a little and settles instead of spinning. The lock lifts its shackle and clicks shut. Scissors snip twice, Copy's sheets part, the Done check is written again, the dock link's halves part and snap.
  - The motions play as the pointer comes onto a button, a menu row or a tile, and as a header chip opens. Each starts and ends at rest. With Reduce Motion on in macOS the icons stay still.
  - Lucide is everywhere now: buttons, the right-click card, the Terminal and Note tiles, header chips, the dock seam, search, presets and notifications. The tool icons at the top right stay as they were.

## 0.4.275
- The terminal's right click starts with the usual: Cut (for words selected in Claude's box), Copy (when something is selected), Paste and Select All. Paste hands a picture on the pasteboard to Claude, as ⌘V does.
- Light or dark terminals now live in Settings > Terminals. The row left the right-click card: it was there on this Mac's windows and missing on the other Mac's.
- The window title slides left smoothly when a chip in the header opens, and slides back the same way.
- In the pinned prompt the line sits right in the middle of its bar: a little less room above, the same below, no letters cut.

## 0.4.274
- The simple view of Claude is off by default: for everyone who did not turn it on, Claude is back in the plain terminal. It is turned on in Settings.
- A turn's steps open and fold smoothly: the lines grow in under "N steps" and fade in, the chevron turns down.
- A click on "[Image #N]" in Claude's box before the prompt is sent opens all the box's pictures: ← → on the keyboard and at the sides go between them, as in the conversation.

## 0.4.273
- Claude's words between the steps of a finished turn fold into one quiet line, "9 steps · 27 min", with an orange dot per step. The answer stands right under it and no longer gets lost among the interim lines.
  - A click on the line opens the steps and folds them back; under the pointer it lightens. While Claude works its latest words stay in sight, so you see what it is on. A single line is not folded.

## 0.4.272
- /model, /resume and the other menus you open yourself show as Claude's own list. The cloud with buttons now comes only for Claude's own question while it works.
- While you type "/…", Claude's box with your words stays in sight above the list of commands. The simple view took the list's first row "❯ /model" for the box and covered the real one.
- The pinned prompt sits right under the window's title bar, with no empty strip and no words above it. Under the pointer it lightens and the pointer turns into a hand at once: the text under it no longer switches it to the I-beam.
- In a note the reply line under a task is labelled in the interface's language (Reply on a Mac set to English).

## 0.4.271
- The other Mac's windows no longer vanish and come back every three seconds.
  - The snapshot of all terminals for the other Mac grew to 8.2 MB, over the 8 MB queue limit. The Mac took the other one as behind at once, waited for its queue to empty and sent the snapshot again, which rebuilt every window. The snapshot just sent no longer counts toward the limit.

## 0.4.270
- ⌘Z in Claude's box undoes typing, erasing and pasting, ⌘⇧Z brings back what was undone. A picture erased with Backspace comes back with its number and the picture itself.
  - ⌘Z is Claude's own undo (Ctrl+_), which keeps pasted pictures too. Claude has no redo: Qeepl remembers what the box held before ⌘Z and types it back, pasting pictures again from its own files.
  - ⌘Z goes to the terminal only when you typed in it after the last move of windows; otherwise it puts windows back on the canvas, as before. In a plain shell at its prompt ⌘Z undoes typing too (zsh and bash), with no redo there.
- The ✻ of "Done in …" and the dots before Claude's messages in the simple view are orange, the colour of "Claude Boss".
- Over a picture's thumbnail the pointer turns into a hand at once; the text under it no longer switches it to the I-beam.

## 0.4.269
- A prompt's pictures stand as a grid of square thumbnails, five a row across the window (one cell's width in a stretched window), with even gaps; under the pointer the picture in a tile comes a little closer.
- A click on a thumbnail or on "[Image #N]" opens all the prompt's pictures over the screen: ← → on the keyboard and at the sides go between them, the next slides in while the last drifts slower (parallax), with a counter below.

## 0.4.268
- Reading back, Claude's whole bottom slides away again, as before: no rule left on the window's edge.
- Words selected with the mouse in Claude's box go with Backspace or Delete, and a letter typed over the selection takes its place.
- "[Image #N]" in a sent prompt's words opens its picture too: an orange ground under the pointer, as in Claude's box, and a click grows the picture out of the tag and back.

## 0.4.267
- Reading back, the box's rule with its chip stands right at the window's edge, 3 pt above it, as McPlay's: it used to stop at the terminal's edge, 4 pt higher.
- A picture opened over the screen takes the whole click: it only closes it and no longer opens the same picture under the pointer again.

## 0.4.266
- The box's rule with its chip at the bottom while reading back stands the same in every window, at any font size.
  - The simple view counted a terminal row to half a point while the terminal rounds it to a whole point: at 13 and 14 pt a whole row piled up by the bottom of the window.
- "[Image #N]" in Claude's box gets an orange ground right under the bracketed text under the pointer, the colour of "Claude Boss", and no longer sits a row above it; a click opens the picture.
  - A picture pasted into the box goes only to a new number, not to a tag that was in the box before.

## 0.4.265
- Pictures pasted into a prompt show in the simple view under the prompt: as wide as the window, no wider than one cell in a stretched window, with a thin edge.
  - A click opens a picture over the whole screen; a click anywhere, Esc or the wheel sends it back.
  - A window of the other Mac gets the pictures from its host one by one, only those it does not have yet.
- "[Image #N]" in Claude's box turns orange under the pointer, and a click opens the picture pasted on this Mac.

## 0.4.264
- Reading back while Claude works, only the box's rule with its chip stays at the bottom, as with Claude at rest: the "✻ …" line goes under the conversation.

## 0.4.263
- Ticks always show the hand now: the text cursor no longer comes back while Claude writes an answer or the ticks are still fading in.

## 0.4.262
- Claude's box has a selection: ⌘A selects all that is typed, Shift+Left and Shift+Right select letters from the cursor; Backspace or Delete removes the selection, a new letter replaces it, ⌘C copies it.
  - The whole box is cleared with keys Claude knows (Ctrl+K, Ctrl+U, Backspace, Delete), never Ctrl+C: a second one would quit Claude.

## 0.4.261
- "✻ Done in" no longer blinks while Claude works: a turn counts as finished only by Claude's own end-of-turn record.
- Reading back, the prompt being read is pinned on top; a click glides to its start. Ticks glide too.
- Ticks always show the hand, not the text cursor; the terminal's scroller under the simple view no longer reacts.
- Reading back, the upper rule of Claude's box stays as a thin line on the window's edge, in every window.
- Tasks an agent added from the other Mac show the reply row on hover again.
- A terminal no longer turns red after every Qeepl restart: the history and Claude's redraw on restore do not count as a finished turn.

## 0.4.260
- The plus next to a window shows only while the pointer with Option rests on a free neighbouring cell, not on the window itself.

## 0.4.259
- Claude's "✻ …" line stays in sight while it works, even above a long todo list or a long queued prompt: the simple view looked for it only 14 rows above the box and covered it.
- The simple view's text selects from the first click, even when Qeepl is not in front.

## 0.4.258
- The rule between turns in the simple view is orange, like the profile name under Claude's box.

## 0.4.257
- Typing into the other Mac's window is as before: the letter guesses landed on the wrong row with a second cursor, they are off.
- There is room under Claude's last line ("auto mode on") again.
- A prompt in Claude's queue shows whole, not cut to "… +3 lines", with Claude's hint "ctrl+enter to send now".

## 0.4.256
- In the "✻ Done in …" line only the time taken and the finish time are blue; the words are grey again.

## 0.4.255
- The "✻ Done in …" line in the simple view is blue, like the dock knob.

## 0.4.254
- The other Mac's windows show the simple view even when they sleep there with the screen off: the host finds and sends Claude's conversation without waiting for the window to be in sight.

## 0.4.253
- Typing into the other Mac's window has no lag: letters show at once, as in mosh, not after the other Mac answers; Claude's / and @ menus work as before.
  - The guess is drawn at the cursor in the terminal's font and goes as soon as the other Mac shows the same letters, or after a second; pastes, arrows and Enter are never guessed.
- The simple view's edge no longer drifts on Retina screens: a row's height is counted as the terminal counts it, to half a point, and no slices of the terminal's own rows peek out under the last prompt.

## 0.4.252
- Prompts sent while Claude works no longer vanish from the simple view: Claude writes them to the conversation file as a separate record, and Qeepl now reads it.
  - A thin rule with room around it between turns, so one answer visibly ends before the next prompt.
- The simple Claude view scrolls like a plain terminal: scrolling back moves Claude's box down with the conversation, typing brings the end back.
  - A sent prompt shows at once instead of a second later: Qeepl reads it off Claude's screen without waiting for the conversation file.
  - Prompts waiting in Claude's queue show as the same band as sent ones, marked "Queued".
  - Commands and paths are coloured as Claude colours them, in the words' own font; code blocks have no grey box.
  - More air around "✻ Done in".
  - A tick's tip is larger, narrower and cut with an ellipsis; the knob sits right on the ticks.
  - Qeepl logs why the simple view is hidden and gives it to agents in `terminal-read`; `terminal-scroll` scrolls a window without the mouse.

## 0.4.251
- The simple Claude view is reworked after the remarks and checked on a real Claude in a test copy.
  - Commands and code sit in a block with its own background again: a block without a width was dropped whole, and a command stood as plain text at the very edge.
  - Plain text is lighter and a step quieter, bold is clearly bold; headings brighter.
  - No empty space above a prompt's words in its grey band; the spacing around prompts, "Done in" and between messages is even and smaller.
  - "✻ Done in …" is in the terminal's font, like Claude's own line, with no stray rule under it.
  - Claude's box always sits at the bottom of the window: after Option+Enter lines are taken back it comes back down.
  - Claude's raw output no longer flashes above its box while it answers.
  - ⌘C copies what is selected in the simple view even when the keyboard went back to the terminal; the selection stays while Claude writes.
  - The scroller shows only while you scroll, not at every new message.
  - This terminal's window on the other Mac gets the conversation right after a restart, not at Claude's next output.

## 0.4.250
- Qeepl no longer crashes at launch when a terminal printed more than a megabyte while it was closed: that output is taken in at once instead of waiting for the main thread from the main thread.

## 0.4.249
- A test copy of Qeepl with its own folder (`QEEPL_SUPPORT_DIR`) no longer installs updates: Sparkle put the release over it and relaunched it on the real folder, and the working Qeepl lost its control socket.

## 0.4.248
- The simple Claude view is drawn by a real macOS text view now: bigger, bolder headings with air above; bold you can see; each message of Claude's on its own with a ● as in its terminal; lists indented; code blocks on their own background; tables as tables; code and paths in colour.
- After each finished turn, "✻ Done in 53s · 5:10", as Claude writes it.
- Text can be selected and copied (⌘C). A plain click and typing go straight to Claude's input box.
- Scrolling in a window with the simple view scrolls the conversation and no longer takes the terminal into its history, so the text does not change at the slightest scroll.
- The simple view follows the input box on every output: the line you type never hides under it.
- The right-click menu no longer closes by itself: a two-finger click on the trackpad sends an empty scroll start, and the menu closed on it.
- Prompt ticks are see-through, white only while scrolling.
- The subscription's name under the input box ("Claude Boss") is orange, like the word by "✻".
- In a note, the answer row's hover is rounded at the bottom like the field's frame.

## 0.4.247
- The simple Claude view shows in long conversations full of screenshots too: Qeepl read only the last 3 MB of Claude's file, and those can hold nothing but images and tool output.
- Messages you send while Claude works ("Queued · ctrl+enter to send now") are visible again: the simple view no longer covers them.
- A right click on the simple view opens the terminal's menu as before; it no longer closes at once.
- Tables in Claude's answers are drawn as tables, not lines of bars. More air between lines of text and above the "✻ …" line.
- Text no longer jumps or gets cut: when the input box grows or Claude redraws, the simple view keeps its last words in sight.
- The simple view shows when zoomed out and on sleeping windows too.
- No Show Terminal in the right-click menu any more: the view is chosen in Settings.
- Terminals have no frame: neither white when active nor blue when docked. Only the red one stays, when the window waits for you.
- The answer row in a note: its rule starts as close to the frame on the left as on the right, ❯ at its start, the words right after it. A sent answer stays in this row with a tick until the agent replies.

## 0.4.246
- The simple Claude view comes back right after Qeepl restarts, not after Claude's first step: Qeepl finds the conversation's file by its session.

## 0.4.245
- The simple Claude view is in the other Mac's windows too: a Claude on the Air looks the same on the Pro as on the Air, and the other way round.
- The buttons of Claude's question in such a window answer the Claude on the Mac where it runs.

## 0.4.244
- The answer row in a note is easier to use: ❯ stands right before the words, no bottom rule, more air above, a taller row that is easier to hit.
- The answer row tints under the pointer, so it reads as something to click into.
- The Reply field under a task opens twice as fast: after 1.25 seconds.

## 0.4.243
- The simple Claude view shows answers whole, without Show more.
- Your message looks as in Claude's terminal again: a band the whole width in the terminal's font, only without the arrow and darker.
- Prompt ticks are back: on the right, level with each of your messages in the conversation; hover shows the words and time, a click scrolls there.

## 0.4.242
- The answer row under an agent's reply in a note looks like Claude's input box: a rule above and below, ❯ instead of the avatar. A sent answer is a blue bubble as before.
- The rules take the colour chosen for the docked Claude's input box (/color); without docking they are grey.

## 0.4.241
- A Claude window shows the conversation plainly: your prompts in grey bubbles, Claude's short words between steps in grey, its answer as text with headings and lists. Commands, code and tool output stay out of sight.
- A long answer is folded; Show more opens it in place. Earlier answers fold to three lines.
- A question of Claude's with choices (a permission, a pick) shows in an outlined bubble with buttons; a click answers.
- The bottom stays Claude's real terminal: "✻ Doodling…", the input box in the session's color, the model and limits. You type as before.
- Turn it off in Settings > Terminals > Simple View for Claude, or for one window in its right-click card: Show Terminal. What Claude remembers does not change.

## 0.4.240
- Edge Glow is red now, like the frame of a window that waits, instead of blue.

## 0.4.239
- A restart of Qeepl on one Mac no longer stops the agents on the other. While a note of the other Mac is away or just came back, Qeepl lets the agent's steps through: it does not know yet what spins there.

## 0.4.238
- Edge Glow also leads to windows that finished (their red frame), not only to ones that ask. Everything that waits for a look shows at the screen edge.

## 0.4.237
- Qeepl speaks your Mac's language: English, or Russian when macOS is in Russian. Qeepl > Settings > Language picks another and restarts Qeepl; terminals keep running and come back.
- What's New and the Telegram bot follow the same language. Agents keep talking to you in whatever language you set up for them.

## 0.4.236
- Settings, Terminal Presets and the bot's window stay above the canvas: a click on the canvas only takes the focus, the window stays in sight. Answer a chat and go on in Settings.
- Clicks go through the canvas to the app below only with the Empty background. With Blur and Solid a click on the empty canvas stays in Qeepl, as with Option.
- An empty task goes by itself once you leave it: to another place in the note, another window or another app. A task with words or an answer in its field stays.
- Folder Access in Settings shows a check when Full Disk Access is given. The check used to look at a database macOS 26 keeps shut even with Full Disk Access.
- The canvas card on a right click has only Terminal and Note now, without the Overview and Actual Size row.

## 0.4.235
- ⌘Z in a note brings back a task deleted with its cross, and ⌘⇧Z deletes it again. Before, the keys did not reach the note after a click on the cross.

## 0.4.234
- The reply field under a task opens a second sooner: after 2.5 seconds of hovering instead of 3.5.

## 0.4.233
- The plus in an empty cell answers the whole cell, not only the plus itself: on hover the dashed line and the button turn blue together, as on the first-run page. A click works anywhere in the cell.
- Settings has no search any more: there are few settings, all in sight at once.
- Folder Access in Settings shows a green check once Qeepl has Full Disk Access; a click opens that list in System Settings. Without it, the row still says Request…
- A click on Dmitry Manager Bot's green check opens the bot's window with only what a connected bot needs: what it does, Connected and Turn Off. The token steps show only while no bot is connected.

## 0.4.232
- From Settings and Terminal Presets a click on the canvas brings you back to Qeepl instead of the app below.
- Settings is tidier: a roomy header, the same 20 pt margins everywhere, Empty, Blur and Solid not squeezed. No explanations under the rows, except for other Macs: a connected one has a green dot and Connected.
- The bot is called Dmitry Manager Bot in Settings. When it already works on this Mac, a green check stands in place of Set Up…
- Terminal Presets has the same look: the same header and margins, the list in a rounded group, text in the middle of each row.
- Docked agents' windows fall asleep again. The waiter for your answer in the note counted as work, so those windows never fell asleep and sleeping ones kept their Claude running.
- In the bot, a "→ Agent: …" message with its Screenshot button goes by itself once you looked at the agent, or 10 minutes after it finished.

## 0.4.231
- The pluses beside windows that show with Option light up under the pointer like the dock knob: a blue circle that grows.

## 0.4.230
- A new person's first Qeepl: a frosted canvas with a single plus and its "New terminal" caption, the camera holding still on it until the first window. A click makes a terminal at once.
- A new terminal offers only the subscriptions found on the person's own Mac: Claude and each of its profiles, Codex, Gemini, Kimi, each row in its subscription's color.
- Above the first terminal: "There was supposed to be a manual here. But your Claude already knows all about Qeepl. Just ask it." The first Claude is asked what Qeepl is by itself and offers a tour of every feature.
- Claude knows Qeepl by itself: Qeepl puts its `qeepl` skill into every Claude profile and connects its MCP where it is missing.

## 0.4.229
- The menu bar keeps only Qeepl, File, Edit, View and Help; everything you set once in a while is in Qeepl > Settings… (⌘,), one page.
- Note color, light or dark notes and sharing are in the note's right-click card; notes are dark by default.
- A right click in a terminal opens a card too: larger and smaller text, light or dark terminals, Lock Window.
- Agents can do what you can: the same settings, reopening a closed window, undo and redo, note colors, renaming profiles.
