# The Overview: behaviour

The Overview shows all of your sessions at once, in tiles. There's a tile for each thing a session
can need, always in the same place, and it's as large as the sessions in it need it to be, so you
can read what matters without opening or setting up anything. If you'd rather have the room for the
sessions themselves, it can be a strip of folder tabs instead. The rules are in
`BifrostWindows/Model/Overview/` and the views in `BifrostWindows/UI/Overview/`. A window can hold
several Overviews. They show the same sessions and share the selection, and each remembers whether
its details are open. The sessions you open get their place next to the tiles, in the same panel
([windows](windows.md#sessions-in-the-overview)).

## The tiles

| Tile | What's in it | Where |
| --- | --- | --- |
| Needs attention | A question, something to approve, a folder to trust, or a session that stopped with an error or ended unexpectedly | At the top |
| New responses | A response you haven't seen yet | Under it |
| Working | A session at work, or one whose agents still are | Beside New responses |
| Pull requests | The ones to review, and yours with failed checks | At the bottom |
| Idle | A session that waits for you to go on, with nothing new to read | Beside them |
| Parked | A session that isn't running | Beside them |
| Dismissed | What you've dismissed | Beside them |

`SessionGroup` decides what a session needs, and `OverviewTiles` puts it in its tile. A tile without
anything in it isn't there, and the others take its room. Each heading has the number of what's in
its tile, and for the pull requests that's how many there are.

- In Needs attention the longest wait comes first, so a new one never pushes the others down. A New
  session start that waits for you to trust its folder is above those, as you've only just made it.
- In New responses the newest comes first, by the time its row shows.
- The others are sorted by name, in English order with numbers: case and accents don't count, and
  `s2` comes before `s10`. A New session that's starting leads Working until the session list has
  its session.
- The pull requests have a row for each thing they need, which opens the PR Workspace.
- With no sessions there's just a New session button, and until the session list has loaded the
  Overview says "Looking for your sessions…". With a slow login shell that can take 20 s ("Finding
  claude when the app starts" in [process](process.md)).

### How large they are

One calculation decides the size of every tile and how much each session says (`TileLayout`, with
`TilePlan` for the steps). It starts with everything: the whole question with its answers, three
lines of each response, and the tool of each session at work. If that's higher than the panel, it
tries again with a little less, first in more columns and then with less text, down to a name and a
time for each session. The first that fits is the one you see, so a large panel or a few sessions
get you all of the text.

- The tiles in a row share its width so that the row gets as low as it can, and a row that's too
  narrow for its tiles splits in two. What's left at the bottom is spread over all of them.
- No name of 26 characters or fewer is ever cut off. When a narrow panel has no room beside the
  names, the times go first.
- When even a name each is too much, the tallest tile ends with "3 more", and so on until it fits.
  Needs attention is the last to lose any, and after that every other tile is only its heading.
- The tiles only change place when their contents or the size of the panel do. The pointer, a
  selection, a minute that passes or what a tool does never lay them out again.

### One large tile

A click on a heading gives that tile the whole panel, with all of its text, and the others become a
heading each below it. Another click on it, or Esc, puts them all back, and a click on one of the
other headings makes that one large instead. "3 more" does the same as the heading of its tile. What
doesn't fit even then scrolls inside the tile.

A large New responses has "Mark all as read" above its sessions, and a large Pull requests has
"Dismiss all". A response that came in while the tiles stayed still for the pointer isn't in the
list yet, so that one stays new.

### Their colours

Needs attention is yellow, and gets a little stronger with the longest wait in it: after 2, 5, 15,
30 and 60 minutes. New responses is cyan. Working and Pull requests are grey, and the rest are
darker still, so what's quiet stays in the background. A name in Needs attention is white and
semibold.

## Folder tabs

Settings, Appearance has the choice between live tiles and folder tabs (`OverviewLook`), and for the
tabs whether they're along the top or at the right side of the panel, and how large they are. It's
the same for every Overview, and changes nothing about the sessions in it, the panel or a saved
layout. [A small Bifrost](settings.md#the-small-bifrost) above the choice shows what each one looks
like. The strip takes its room from the sessions, so nothing is ever under it: 33 units along the
top, 210 at the side, or 38 with the compact size.

`FolderTabs` decides where each tab goes, and `TabsCanvas` draws them.

- What needs attention has a tab each at the one end, in yellow, or in red after an error. They're
  in the same order as in the tiles, so a new one comes last and pushes nothing aside. It lights up
  twice.
- Every other category has one tab with its number at the other end: New responses, Pull requests,
  Working, Idle, Parked and Dismissed. One without a session isn't there.
- When the sessions don't all fit, the last ones are behind one tab with their number, such as
  "+3 more". Along the top of a narrow panel the categories lose their names first, so there's still
  room for the name of a session.
- The compact size shows only the signs, and the numbers of the categories. The tooltip has the
  name.
- A click on a session shows its card, which hangs from the tab, and a click on a category shows its
  sessions in the same way. In that list a click shows the card of a session, a double-click opens
  it, and a right-click and a drag do what they do in the tiles. Another click on the tab closes the
  card.
- Left and Right go through all of the sessions, also the ones behind a number, and the card goes
  along.
- An error or a notice is a tab too, as a strip has no room for a line of text. The note with Undo
  is next to the strip.
- There's no title bar. What's between the tabs moves the panel, and a right-click there opens the
  Panel menu, with Minimise and Close in it as well. In a stack the title bar stays, for the tabs of
  the stack.
- There are no details in the panel, so Shift+I shows the card instead.

## A row

`OverviewLine` decides what a row says, and `TileRowView` draws it.

- It has the sign, the name and the time, and below them as much of the text as the tile has room
  for. From 330 units wide it has the project beside the name.
- The text is the question with its answers, what wants approval, the reason of an error, the start
  of a new response, or the tool that's running. An idle, parked or dismissed session has none.
- The project is the last part of the folder, or of the repository for a folder in a Claude worktree
  (`<repo>/.claude/worktrees/<name>`).
- How full the context is only shows from 70%, in red, and only where there's room. It's in Selected
  Item for every session.
- The time says how long a question has waited, how long a tool has run or how old a response is, in
  one unit (`now`, `34 min`, `4 h`, `3 d`). One timer for each Overview changes the times when the
  next one is due. It rests while nobody can see the panel, and the times are right again straight
  away once somebody can.
- A session you're watching has a small eye in its watch colour after its name.
- The words are the same as in Selected Item (`ActivityWords`), so the two never say different
  things. The signs stand still in the tiles, as so many turning ones would ask for attention.

## Nothing moves under the pointer

While the pointer is over the tiles or a card is open, the tiles and rows stay where they are and
only what they say changes. A new session, or one that belongs in another tile by now, waits until
the pointer leaves, until you press a key, or until you go to another app or window. So you never
click a row that has just taken the place of the one you wanted. A session that ends in the meantime
stays as its last row, and the numbers in the headings are always the ones of now. Whatever you do
yourself, such as dismissing, shows at once.

What needs attention never waits. There's no notification while Bifrost is in front, so you could
miss a question, an approval or an error that waits for your pointer or behind a card. It goes to
Needs attention straight away, under the ones that are there, and the rest makes room for it
(`OverviewTiles.taking`). Only a click you're in the middle of comes first, so that it ends on the
row it began on.

The rest is only held for a click you may be about to do, so a pointer you've left on the tiles
doesn't keep it from you while you work somewhere else:

- Any key ends it, also when you're typing in a chat or a field. The tiles then show what's new as
  it comes, until the pointer moves over them again or another card opens. A hold key is the
  exception, as the click on a row still comes.
- The pointer has to be on a part of the tiles that you could click. Under another panel, a card, a
  dialog or an open menu it doesn't count, and neither does it when another app or window is in
  front.

When things do move, they slide to their new places ([look](look.md#movement)), so you can see where
a session went.

## Selecting and opening

- A click selects a row and shows its card, both at once, and an open card goes along. Another click
  on the row closes the card again. The first click of a double-click shows the card too, and
  opening the session closes it.
- A double-click, Return or O opens it: the chat of a session in a tab next to the tiles, the
  terminal of one that runs outside Bifrost, the trust panel or the PR Workspace. Option+Return puts
  the chat beside the ones that are open, and you can drag a session there or out to a panel of its
  own. A click while a hold key is down runs the hold command on that row and leaves the selection
  alone.
- Up and Down go through all of the rows, tile by tile, and Left and Right to the nearest row beside
  the selected one. When they get to one that's behind "3 more", its tile becomes large.
- Space shows the card of the selected row, or closes it. Page Up, Page Down, Home and End scroll a
  large tile when no Bifrost shortcut uses them.
- A right-click, or a Control-click, opens the menu of the row without selecting it
  ([actions](actions.md)).
- Selecting something that isn't a session, such as the pull requests, leaves Selected Item empty,
  so the session keys never act on a session you don't see selected.

## The card

The card shows what a session asks or what it said last, right under its row, with the buttons to
deal with it. It comes with every click, also while the Selected Item panel or the details of the
Overview are open.

It works like a menu, so it doesn't move: all of it is there in the frame after the click or the
key, and it goes in one as well. Nothing slides, fades or grows, also not when you go from one
session to the next, and the list behind a folder tab is the same. What you do yourself is drawn
straight away for that (`OverviewModel.onChoice`), where everything else in an Overview comes
through Observations.

- A question has its answers, and one you can answer in your own words has a field to do that, with
  the response that led up to it below. A question with set answers is answered in the session
  itself, which Open brings up. An approval shows the whole command, with
  the agent that asked when it isn't the session itself. Bifrost never approves or answers a prompt
  by itself. When more than one waits, or nothing says what it's about, there's only the state.
- A response is all there, up to the 4,000 characters that Bifrost keeps ("What a row says about its
  session" in [registry](registry.md)), with a link to the session for the rest of a longer one.
- Both are Markdown, drawn by the same view that draws descriptions and comments in the PR Workspace
  ("What's been written" in [review-window](review-window.md)), and the same rules hold: HTML has a
  few looks and never does anything, no picture or address is loaded by showing it, and only http
  and https links can be clicked. A wide table or a long line of code scrolls sideways by itself. A
  response is drawn once, however often the session list changes (`ResponseView`).
- A response that comes in while you're reading the last one, so once you've scrolled or selected
  some of it, waits behind a New response button at the top of the card (`ResponseReader`).
- A session at work has what it's doing now, and below that the response of the turn before in grey
  with its age.
- The buttons are Open and Open beside, and then Dismiss, Restore or Mark as read. With more than
  one thing under Needs attention there's Next as well. A parked session has Resume instead of the
  first two, and one outside Bifrost has Open in terminal. When they don't fit next to each other
  Open beside loses its key first, and then the others do.
- When you dismiss something that needs attention the card goes on to the next one, so you can go
  through all of them in the same place. It closes after the last one, and once its question is
  answered.
- While you're in its field, or have something in there that you haven't sent, it stays where it is,
  also when the session goes on by itself. It then has the state the session is in by now, and you
  can still send what you've written.
- Esc, × or a click anywhere else closes it. From its field, the first Esc gives the keyboard back
  to the tiles. If it goes by itself while you're typing, as when its session ends, the rest of what
  you type does nothing until you click somewhere or press Esc.
- It never opens over its row or its tab. It's above it when there's no room underneath, and where
  neither side has enough it takes the larger one and scrolls. It's always whole inside the window.
- After that it stays where it is, also when something that comes in moves the rows behind it. It
  only goes along when you select another session, scroll the tiles or change the size of the panel.
- It closes when the keyboard goes to Selected Item or the details, as with Send message and E, and
  when you open the details, so it isn't in the way there.

## Dismissing and marking as read

What you can dismiss and what brings it back is in [alerts](alerts.md#dismissing). In the Overview:

- D dismisses what's selected, or marks a new response as read, and on a dismissed row it takes it
  back. The card and the menu of the row do the same. A folder to trust can't be dismissed.
- What's next in the tile is selected after it, so you can press D again. After the last one nothing
  is selected.
- For a few seconds a note at the bottom says what happened, with Undo. Cmd+Z does the same, several
  times over, and skips what has moved on since: it never dismisses a newer question.
- "Mark as unread" in the menu of an idle session puts its response back in New responses with its
  old age, without a sound or a notification. D doesn't do that, so pressing it twice never undoes
  the first.
- "Restore dismissed" in the Panel menu brings everything back. Dismissed pull requests come back by
  themselves when there's a new one, or a check fails that hadn't before.

## Next alert

N shows the card of the next thing in Needs attention, New responses and Pull requests, and starts
again after the last one. Cmd+Shift+N goes through the same from anywhere in the main window and
opens each session, without the pull requests ([keys](keys.md#which-shortcuts-work-today)). Both go
on from what's selected. If you've dealt with that in the meantime, they go on from where it was, so
you never start again from the top halfway through.

## Errors and notices

An error of the session list has a line of its own below the tiles: "Couldn't refresh sessions,
retrying." with the time of the last good update, or the reason when Claude Code can't be found. A
notice and a failed action or message show there too, the last with a close button, while no frame
shows Selected Item and no details show ("Notices and errors" in [actions](actions.md)). With folder
tabs it's all behind a tab.

## Details

The details show the selected session in the Overview itself, with the same view as the Selected
Item panel ("The Selected Item panel" in [actions](actions.md)), so you can move through the rows
and see what each one is doing. Shift+I and Details in the Panel menu open and close them. I alone
is Show Info.

- They're closed at first, and each Overview remembers whether they're open.
- They're 300 units wide at the right of the tiles. When the Overview is 860 units wide or less,
  they go under the tiles and take 46 % of the height.
- Closing them while the keyboard is in their send box or their list gives it back to the tiles.
  When they go by themselves, because you've picked folder tabs in Settings, what you still type
  does nothing until you click somewhere or press Esc.
- The Selected Item panel stays a panel of its own, and the drafts and the open lines are the same
  in both.

## What an Overview remembers

Each Overview saves whether its details are open in ui-state.json, under its panel ID
(`OverviewConfig`). That's only there once you've changed it. A value that can't be read gives an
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
