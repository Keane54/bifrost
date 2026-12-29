# The Overview: behaviour

The Overview is the list of your sessions, with what needs you at the top. Every session is in it
once, under a heading that says what it needs, so there's nothing to filter, sort or set up. The
rules are in `BifrostWindows/Model/Overview/` and the views in `BifrostWindows/UI/Overview/`. A
window can hold several Overviews. They show the same sessions and share the selection, and each
remembers its own folds and whether its details are open.

## The groups

| Heading | What's under it |
| --- | --- |
| Needs attention | A question, something to approve, a folder to trust, and pull requests |
| Errors | A session that stopped with an error or ended unexpectedly |
| New responses | A response you haven't seen yet |
| Working | A session at work, or one whose agents still are |
| Idle | A session that waits for you to go on, with nothing new to read |
| Dismissed | What you've dismissed |
| Parked | A session that isn't running |

`SessionGroup` decides which of them a session is in, and `OverviewList` makes the list.

- A heading only shows while there's something under it, with how many there are. The first three
  are yellow, red and cyan, and the others are grey.
- A click on a heading folds its group, and another opens it again. Parked and Dismissed are folded
  at first, and each Overview remembers its folds.
- The heading of the group you're in stays at the top while you scroll.
- Under Needs attention, a New session start that waits for you to trust its folder comes first, as
  you've only just made it. Then come the sessions with the longest wait first, so a new one never
  pushes the others down, and the pull requests come last. They have one row for the ones to review
  and yours with failed checks, which opens the review window.
- Under New responses the newest comes first, by the time its row shows.
- Every other group is sorted by name, in English order with numbers: case and accents don't count,
  and `s2` comes before `s10`. A New session that's starting leads Working until the session list
  has its session.
- "Mark all as read" shows on the heading of New responses while the pointer is on it.
- With no sessions there's just a New session button, and until the session list has loaded the
  Overview says "Looking for your sessions…". With a slow login shell that can take 20 s ("Finding
  claude when the app starts" in [process](process.md)).

## A row

`OverviewLine` decides what a row says, and `OverviewLineView` draws it.

- From left to right it has the sign, the name, what it's about, the project, how full the context
  is and the time. An Overview less than 560 units wide leaves out the project where it has no room
  for it. The rows of the first three groups have a second line there, so you can still read the
  question or how the response starts. With nothing to say, as without Live details, the project is
  on that line and the name has the whole first one.
- The name has the room it needs, and what it's about has the rest. Only when both are too long do
  they share it. What it's about keeps two fifths at most then, and a state such as "Requires
  approval" is never cut off (`NameLayout`).
- The project, the context and the time are in line down the list. The column of the projects is as
  wide as the longest one that shows, up to a third of the room that the names, the words and the
  projects have together (`OverviewShape`).
- What it's about is the question or what wants approval, the reason of an error, the start of a new
  response, or the tool that's running. An idle session has the start of its last response, or its
  project in a narrow Overview.
- The project is the last part of the folder, or of the repository for a folder in a Claude worktree
  (`<repo>/.claude/worktrees/<name>`).
- The context is a whole percent, with a half rounding up. Its bar is green, orange from 40 and red
  from 70, judged on the rounded number, so 39.6 shows 40% in orange.
- The time says how long a question has waited, how long a tool has run or how old a response is, in
  one unit (`now`, `34 min`, `4 h`, `3 d`). One timer for each list changes the times when the next
  one is due. It rests while nobody can see the list, and the times are right again straight away
  once somebody can.
- A session you're watching has a small eye in its watch colour.
- Red is only for what needs you. A dismissed row has the outline of its sign and its state in grey.
- The words are the same as in Selected Item (`ActivityWords`), so the two never say different
  things.

## Nothing moves under the pointer

While the pointer is over the list, the rows and headings stay where they are and only what they say
changes. A new session, or one that belongs in another group by now, waits until the pointer leaves
the list, until you use a key, or until you go to another app. So you never click a row that has
just taken the place of the one you wanted. A session that ends in the meantime stays as its last
row, and the numbers in the headings are always the ones of now. Whatever you do yourself, such as
dismissing or folding, shows at once.

Scrolling works the same way: when something arrives above the rows you're reading, they stay at the
same height. At the very top the list stays at the top, so you see what's new.

## Selecting and opening

- A click selects a row, and a double-click, Return or O opens it: the chat of a session, the
  terminal of one that runs outside Bifrost, the trust panel or the review window. A click while a
  hold key is down runs the hold command on that row and leaves the selection alone.
- The arrow keys go through the rows, and through the headings of the folded groups. On such a
  heading, Return or Right opens the group. Left folds the group you're in.
- Page Up, Page Down, Home, End, Space and Shift+Space scroll the list when no Bifrost shortcut uses
  them.
- A right-click, or a Control-click, opens the menu of the row without selecting it
  ([actions](actions.md)).
- The row under the pointer has its buttons where the words end: Answer or Open for what needs you,
  and × or ✓ to dismiss it or mark it as read. That's before the project. In a narrow Overview it's
  at the right of the second line, or before the context when there's only one line. The pull
  requests have no project, context or time, so theirs are at the end of the row. The words fade out
  beneath the buttons, nothing in the row moves, and nothing at the right of the words is covered.
- Selecting something that isn't a session, such as a heading or the pull requests, leaves Selected
  Item empty, so the session keys never act on a session you don't see selected.

## Dismissing and marking as read

What you can dismiss and what brings it back is in [alerts](alerts.md#dismissing). In the Overview:

- D dismisses what's selected, or marks a new response as read, and on a dismissed row it takes it
  back. The × or ✓ on a row and the menu of the row do the same. A folder to trust can't be
  dismissed.
- What's next in the group is selected after it, so you can press D again. In a group with nothing
  left, a response that you marked as read stays selected in its new place, and otherwise nothing
  is selected.
- For a few seconds the line at the bottom says what happened, with Undo. Cmd+Z does the same,
  several times over, and skips what has moved on since: it never dismisses a newer question.
- "Mark as unread" in the menu of an idle session puts its response back under New responses with
  its old age, without a sound or a notification. D doesn't do that, so pressing it twice never
  undoes the first.
- "Restore dismissed" in the Panel menu brings everything back. Dismissed pull requests come back by
  themselves when there's a new one, or a check fails that hadn't before.

## Next alert

N selects the next thing under Needs attention, Errors and New responses, opens its group when
that's folded, and starts again after the last one. Cmd+Shift+N goes through the same from anywhere
in the main window and opens each session, without the pull requests
([keys](keys.md#which-shortcuts-work-today)). Both go on from what's selected. If you've dealt with
that in the meantime, they go on from where it was, so you never start again from the top halfway
through.

## The keys at the bottom

One line at the bottom of each Overview shows the keys that do something with what's selected
(`KeyHints`, drawn by `KeyHintLine`). They're the keys of your settings, and each one is a button
too, which runs the same command as its key and leaves the keyboard where it is unless the command
itself moves it. A key that's Off isn't shown, but Open, Dismiss and Next alert stay as buttons
without a key when they have none. When the panel is too narrow, the ones that have another button
somewhere go first. While the keyboard is somewhere else, such as in a chat, only the way back to
the Overview shows.

An error of the session list has a line of its own above the keys: "Couldn't refresh sessions,
retrying." with the time of the last good update, or the reason when Claude Code can't be found. A
notice and a failed action or message show there too, the last with a close button, while no frame
shows Selected Item and no details show ("Notices and errors" in [actions](actions.md)).

## Details

Details at the right end of the line at the bottom shows the selected session in the Overview
itself, with the same view as the Selected Item panel ("The Selected Item panel" in
[actions](actions.md)), so you can move through the rows and read what each one is doing. Shift+I
and Details in the Panel menu do the same. I alone is Show Info.

- They're closed at first, and each Overview remembers whether they're open.
- They're 300 units wide at the right of the rows. When the Overview is 860 units wide or less, they
  go under the rows and take 46 % of the height.
- A click on the button leaves the keyboard on the rows, and so does closing them while the keyboard
  is in their send box or their Activity tab.
- The Selected Item panel stays a panel of its own, and the drafts and the chosen tab are the same
  in both.

## What an Overview remembers

Each Overview saves its folds and whether its details are open in ui-state.json, under its panel ID
(`OverviewConfig`). Each is only there once you've changed it. A value that can't be read gives an
Overview as it is at first, and leaves the others alone ([windows](windows.md)).

Up to version 2.2 an Overview had tabs with filters and columns of their own. What they saved is
ignored and stays in the file, so an older Bifrost still finds it.

## Which app the icon shows

The icon of a session in the Watchlist shows where you have it open, such as a Bifrost chat window
or a Warp tab. `SessionIconRules.holder` makes the choice and `SessionAppIcons` supplies the
images. The Overview and Selected Item have no icon, only the sign for what the session is doing.

- A session that one of Bifrost's chat windows is attached to shows the icon of the running app,
  so the development build shows its own icon, and the tooltip says Bifrost. The chats know their
  own attaches (see [chat](chat.md)), so this needs no process read, and it changes the moment a
  chat attaches or closes.
- Otherwise a session that a terminal app is showing gets that app's icon, with the app's name as
  the tooltip. For an external session that's the app its process runs in. A background session
  runs inside Claude Code's background service, so Bifrost uses the app of its newest
  `claude attach` client instead, which the [registry](registry.md) finds.
- When a chat window and a terminal are both showing the session, the chat wins. Bifrost is
  certain about its own attach, and the chat sits in the same window as the Overview, one click
  away. Close the chat and the terminal's icon comes back.
- An owned session that no chat and no terminal app is showing still runs in the background
  service that Bifrost drives, so it shows the Bifrost icon too.
- A parked session always shows the mark in the parked grey, and an external session with no
  known app keeps the terminal glyph.
- Bifrost looks up each terminal app's icon once, from the path of its app bundle, off the main
  thread. Until the lookup finishes the row shows its glyph.
