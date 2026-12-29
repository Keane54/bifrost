# Frames and the window layout: behaviour

Bifrost's interface is one main window, with a side bar on the left and a canvas for everything
else. On the canvas, frames can overlap or snap together, and each frame shows a panel, such as a
chat or the session list, or several panels stacked as tabs. This page covers the rules of the
frames and the layout, how dragging, snapping and stacking work, the sessions that are open in an
Overview, how the main window is shown, and the side bar.

The layout rules are in `BifrostLayout`, which covers the layout itself, its geometry, hit tests,
drags and the UI state. `BifrostWindows/Model` holds the display mode, the window state and the
typed views of the UI state, and `BifrostWindows/UI` holds the canvas, the side bar and the
window. The file formats are in `docs/behaviour/stores.md`.

## Frames and panels

The layout is the list of frames on the canvas, plus a memory of where each panel was last, so
that a panel opens again where the user left it.

- A frame holds one panel, or a stack of panels as tabs. The layout keeps the frames in z-order,
  with the last one on top, and remembers the last rect of each panel.
- All sizes are in layout units, and every result is a whole number. One unit is
  `interfaceScale / 100` points, so the Interface scale setting zooms the whole canvas. A value
  rounds with `rounded()`, so a half goes away from zero.
- There are 15 kinds of panel, each with a default size, for example 720 x 480 for a chat, 760 x
  360 for the Overview and 720 x 540 for Settings. A panel ID is the name of its kind, or for some
  kinds the name with a part after it: `overview:<1 to 99>`,
  `chat:<session ID>`, `show-info:<session ID>` or `module:<module ID>:<panel ID>`. The case of the
  letters in a session ID doesn't matter, because the app keeps the ID in lower case and both
  forms name the same panel. A frame ID is `f<number>`.
- Opening a panel that's already in a frame makes it the active tab, restores the frame and
  brings it to the top. A new panel gets its remembered rect (clamped to the canvas), or else its
  default size in the centre. If a frame that's showing already has that default rect, the new one
  moves 24 units down and to the right until it finds a free place, and the steps stop at the edge
  of the canvas.
- Closing the active tab makes the tab to its left active, or else the first tab. Closing the last
  panel closes the frame, and its rect goes into the memory. `replace` puts one panel in another's
  place and keeps the frame, its rect and its place in the z-order.
- A frame is at least 200 x 120 and stays inside the canvas. The saved rect doesn't change when the
  canvas shrinks: the screen shows a clamped rect, and the frame goes back to its saved rect when
  the canvas grows again.
- The clamp rounds the size first and then the place, so a rect with half units (from a file)
  never passes the edge of the canvas.
- A locked frame can't move, be resized or give its tabs away. A minimised frame doesn't show and
  isn't a target for anything. Focusing a frame moves it to the top of the z-order.
- The frame on top has the focus, which it shows with a darker fill, a stronger border and the
  cyan glow, and only a chat in that frame counts as focused. A click on the empty background of
  the canvas, with any mouse button, takes the focus away from every panel. The window
  itself gets the keyboard focus, so no chat terminal or field keeps it, and the top frame loses
  its focus look but keeps its place. Esc and the other keys then act as they do with no panel
  focused (`docs/behaviour/keys.md`), so Esc opens Settings rather than interrupting a chat. The
  keys that work on the top frame, such as Close Panel and the previous and next tab, still act
  on it, even without its focus look.
- A panel that opens by itself while you type leaves the focus where it is (`WindowAction.show`): a
  chat gets a tab behind the one in front in an Overview, or without one a frame just below the one
  you're in, and any other panel lies on top of it. Until you click
  that panel, Close Panel and the tab keys act on the frame you're typing in
  (`docs/behaviour/keys.md`, "Who may move the keyboard").
- This also works on the click that brings Bifrost back from another app, but only on the
  background: a first click on a frame just makes the window active, as everywhere in macOS.
- Clicking a frame, even the one on top, gives the focus back, and so does anything else that
  brings a frame to the front: opening a panel, restoring a minimised frame, or stacking or
  tearing out a tab. While a dialog is showing, a click on the background changes nothing. A
  click outside the Panel menu closes the menu and then counts as a click on the background,
  while a click outside a right-click menu only closes that menu (`WindowLayout.focusedFrame`,
  `CanvasView`).
- Each frame has a Panel menu, which opens below the menu button of its title bar. It's a Bifrost
  menu with the check box Lock, and for an Overview also Details and "Restore dismissed".
  `docs/behaviour/menu.md` covers the menu and its rows.
- Loading a layout replaces the frames. A panel that an earlier frame already has is dropped, a
  frame with no panel or no finite rect is dropped, and each frame gets a new ID. An open trust
  panel and Heimdall's panel stay, on top of a layout that doesn't have them, as closing one would
  answer No to what it asks.
- A panel that closes leaves its place behind for the next time. Of the chats and Show Info panels
  only the newest 200 places are kept, as every session adds one.
- A value that isn't finite stops where it comes in: the layout refuses such a rect or canvas
  size, and a pointer movement that isn't finite counts as 0, so the rules after it only ever see
  finite values.

## Dragging, snapping and stacking

These rules decide how a frame follows the pointer and where it lands when the user lets go.

- A move starts once the pointer is 3 units from the press, so a slip in a click moves nothing. A
  panel that only shows smaller because the window is small keeps its own size when you move it, and
  a resize of one side leaves the size of the other.
- A move or a resize follows the pointer with no snapping. On release, each axis snaps to a line
  within the snap distance (the Snap distance setting, 8 units by default): first the edges of the
  canvas, then the edges of the other frames that overlap on the other axis. The closest line
  wins, and the first edge wins a tie.
- A mark with an arrow shows each snap. When two marks are less than 8 units apart on both axes,
  they'd cover each other at the corner, so each moves to the middle of its own frame edge.
- Dropping a frame by its title bar onto another title bar stacks the two, but only after the
  pointer has moved 4 units from where the drag started. If the body of a higher frame covers that
  point, nothing stacks.
- A tab leaves its stack (a tear-out) when the pointer goes more than 12 units from the title bar.
  The new frame's top-left corner is 60 units left of the pointer and 14 units above it, and the
  frame has the panel's saved size. Pressing the only tab of a frame moves the frame.
- Each panel of a frame keeps its view while another tab is in front, because a chat would lose its
  terminal otherwise. So a panel's scroll position and its controls are as you left them when you
  go back to its tab.
- The pointer keeps the shape it had at the press until a move or resize ends. Each step moves the
  frame's view, and AppKit would otherwise work out every cursor area of the window again at each
  one, which made some drags miss frames (`CanvasView`, `disableCursorRects`).
- A frame keeps its backdrop blur only while it overlaps a lower frame that's showing. Rects that
  only touch don't overlap, and during a drag the live rect of the dragged frame counts.

## Sessions in the Overview

A session you open gets its place in the Overview, next to the tiles, so the list and the chats are
one panel and you don't have to arrange anything. It has a tab there, and up to two others can be
beside the tabs. You can also give a session a frame of its own, which is an ordinary panel you can
snap and stack. A session is in one of these places at a time (`OverviewSessions`, and
`WindowLayout` for what an action does).

| | Not open yet | A tab, or beside the tabs | In a panel of its own |
| --- | --- | --- | --- |
| Open (Return or a double-click) | A new tab | Goes to it | Goes to it, and it stays outside |
| Open beside (Option+Return) | Beside the tabs | Beside the tabs | Beside the tabs, and its panel closes |
| Open in own panel (the menu of its row) | A panel | A panel | Goes to it |

- Opening one session never closes another or takes its place. A third one beside the tabs puts the
  first of them back with the tabs.
- There's always a tab. In an Overview with no other session open there's nothing to be beside, so
  Open beside gives a tab too, and when the last tab goes, one from beside becomes the tab. The size
  of the Overview has nothing to do with it: in a small one they share the little room there is.
- Going to a session brings it to the front, and its edge lights up for a moment so you see where it
  was.
- A session opens in the Overview that was on top last, and with no Overview on the screen it gets a
  panel of its own. New session, a notification and the menu bar follow the same rules. The Fixed
  layout has its own column for the chat, so nothing here is about that.
- The sessions belong to the Overview and not to its frame, so they go along when it's stacked,
  minimised or torn out of a stack. Closing the Overview only takes them off the screen: they keep
  running, and they're back when it opens again.

### Where everything goes

`OverviewRoom` shares out the panel. With no session open, the tiles have all of it.

- The tiles are at the right, 640 units wide, and the sessions have the rest. When the panel is less
  than 680 wide the tiles are above the sessions instead, with 48 % of the height.
- You can drag the line between them, and each Overview remembers where it was, for beside and for
  above. A session always keeps 300 units of width or 200 of height, and the tiles 360 or 220. In a
  panel too small for that, each has half.
- The tab in front and the sessions beside it share their room equally. They're next to each other
  when that's wide enough, and otherwise below each other.
- The tabs are level with the title bar of the Overview. Each is as wide as its name needs, up to
  230 units, and when they don't all fit each gives up the same share, so all of them stay in view.
  The × under the pointer closes one.
- A session beside the tabs has its name above it, with the project and two buttons: the folder
  moves it to the tabs, and the × closes it. In a panel of its own, the folder in the title bar puts
  it back in the Overview.
- The previous and next tab keys go through the tabs of the Overview when it's the top panel, and
  Close Panel closes the session in it that has the keyboard, or else the Overview.
- The keyboard is in one of the sessions or somewhere else in the Overview, never in both. A click
  next to the sessions, so on the tiles, the details, a card, a bar or the line between them, takes
  it from the session that had it, and so does going to a field there with Tab or a shortcut. What
  you type then can't end up in the session, and Close Panel closes the Overview. If another panel
  was in front, the Overview comes to the front with the field you're in (`CanvasView.went`).

### Dragging a session

You can drag a session from its row in the list, its tab or the title above it, and a panel of its
own by its title bar (`SessionDrop`). It starts 7 units from the press, and the name goes along with
the pointer. An outline shows where the session lands, with "Tab", "Beside" or "Own panel" in it:

- on the tabs of an Overview, or anywhere in one with no session open, it gets a tab;
- on an open session it goes beside the tabs;
- outside the Overview it gets a panel of its own, near the pointer;
- anywhere else, such as on the tiles, nothing changes, and the same goes for Esc.

Only a session that Bifrost runs and that isn't parked can be dragged, as the others have no chat to
show.

## The main window

The main window remembers where it was and how it was shown, and it can be a normal window, a
borderless window that covers the screen, or a native full-screen window.

- The window is at least 800 x 500. It opens at its saved place, or at 1440 x 900 in the centre
  (see `docs/behaviour/stores.md` for when the saved place is used). macOS doesn't restore it.
- The window's position is saved 500 ms after the last move or resize, at once when a live resize
  ends, and at once when the window closes. Full screen, the borderless mode and a zoomed window
  give no new normal bounds.
- The display mode is Window, Borderless or Fullscreen. Borderless changes at once. A native full
  screen change follows the full-screen callbacks of AppKit, so it ends when AppKit reports the
  new state or a failure. A failed enter leaves the window in Window, and a failed exit keeps it
  in Fullscreen. During a change, the menu and the file keep the mode from before the change.
- Borderless hides the menu bar and the Dock until the pointer goes to the edge. They come back for
  the other windows while the main window is closed. A borderless window has no title bar to move it
  by, so it takes the frame of its screen again when the screens change or it goes to another one.
- One change runs at a time, and a request that comes during a change waits. A newer request
  replaces the waiting one, and a second toggle cancels a waiting toggle.
- The Fullscreen toggle goes back to the mode before the full screen, or else to Window, and it
  reads the mode when it starts rather than while it waits. The green button and Esc change the
  mode without any request. AppKit only changes the full screen of a window that's showing, so a
  full-screen request for a hidden or minimised window does nothing.
- Each new mode is saved. The View menu shows the mode, because AppKit checks the View items
  every time the menu opens.
- With a test home, the window shows without taking the focus, and it never takes it. A headless
  test home (`BIFROST_TEST_HEADLESS=1`) shows no window and no Dock icon, and counts as visible
  and focused. A test home never applies a saved full screen.

## The side bar and layouts

The side bar on the left gives quick access to the Overviews, the Selected Item, the other
panels, the two session actions that need no row, the minimised frames and the layouts the user
has saved.

- The Overview button focuses the top Overview that's showing, or else a minimised one, or else
  opens a new `overview:1`. It has a small red dot while a session can't go on without you: it has a
  question, needs an approval, or is a start whose folder you haven't trusted yet. Those are the
  sessions under Needs attention, so a new response, an error, a pull request and what you've
  dismissed give no dot.
- The New Overview button below it opens another Overview, with the lowest number from 1 to 99
  that isn't in a frame yet. A minimised frame or a back tab of a stack still counts as in a
  frame, and closing an Overview frees its number. With all 99 open, the button is greyed out at
  40 % and does nothing.
- The Selected Item button opens the Selected Item panel, or brings it to the front.
- Next come the panel buttons, in this order: the Watchlist, the Event log, the Usage HUD, Service
  status, Reviews, the Daily update and Performance. Each opens its panel, or brings it to the front
  and restores it if it's minimised. The Usage HUD, Reviews, the Daily update and Performance also
  show a small dot on their button while something there needs you. Reviews opens the PR Workspace
  instead of its panel unless Settings says otherwise, and has a right-click for the other one.
  Their own pages (`usage.md`, `reviews.md`, `daily-update.md` and `health.md`) say when.
- After a separator come the module buttons, one for each panel of each module Bifrost can run:
  the installed modules first, then the dev modules while Developer mode is on, with a small gap
  between the two, and each module's panels in its manifest's order. A button shows the panel's
  icon from the manifest, or a puzzle piece when it names none, and its tip is the panel's title,
  or "\<module\>: \<panel\>" when the two differ. It opens the panel, or brings it to the front and
  restores it if it's minimised, and a module that leaves the list takes its buttons with it. When
  the bar runs out of room, the module group scrolls rather than push the layouts and Settings out
  of the window. With no module to show, neither the group nor its separator shows.
- After a separator come New session and Resume all, the session actions that don't need a row
  (`docs/behaviour/actions.md`). Each button shows the state the action model gives it: Resume
  all is greyed out while it runs or when no parked session was running at the last close, and
  its tooltip then gives the reason on a second line. A click on a greyed-out button does
  nothing. While a dialog is open, both buttons are greyed out with no reason, because the
  dialog's backdrop covers only the canvas and not the side bar.
- Below those come the minimised frames in z-order, after a second separator that only shows
  while a frame is minimised. A minimised module panel's button has the panel's own icon.
- Named layouts save the current layout, up to 20 of them, with names of 1 to 40 characters. Two
  names are the same when they're equal Swift strings, so two forms of one accented letter are
  one name. Loading a name that doesn't exist does nothing.
- Saving under a name that's already there asks first, with Replace and Cancel in the place of
  Save, and a layout's Delete asks with Delete and Cancel. After a load the list ends with
  Previous, which brings back the panels as they were before it, and it's there until you quit.
- A chat or Show Info panel takes the name of its session's row as its title.
- A module panel takes its title from its module's manifest, and its tier, "Standard", follows it
  as a small badge. A module loaded from a folder in Developer mode adds a "Dev" badge, or "Sample
  data" while it uses sample data (`docs/behaviour/modules.md`). A module panel whose module is on
  neither list is just called "Module", with no badge.
- Heimdall's panel is called "Heimdall" and has the shield icon. While it's the active tab of its
  frame, the frame has a look no module can draw: a purple top line and a purple border at 55 %,
  whether the frame is on top or not. A purple glow takes the place of the cyan one only while the
  frame is on top, so the glow shows where you're working and the line and the border always say
  whose panel it is.

A panel can also put actions in its title bar, after its badges. A module panel has Refresh, which
reads "Refresh · 2 waiting" in the strong text colour while module jobs wait for it, and while an
update waits, Update before it with the strong edge and text. An action shows only when it fits
whole beside the badges that show, and on a narrow bar the actions give way from the front, so
Update goes first. Each one that doesn't fit is a row at the top of the Panel menu instead, in the
same order (`docs/behaviour/menu.md`), so the actions never take room from the badges. A click runs
the action with that label as the panel gives it at that moment (`PanelBodiesPart`'s
`titleActions(for:)`).

Any panel can have badges like that one. The title bar shows the active panel's badges right after
its title, or after the last tab of a stack, and before the lock glyph, so they change as you switch
tabs. A badge is small text, size 10, in the text colour on the hover fill, with rounded corners and
a height of 16 units. On a narrow frame the title or the tabs give way first, then the badges give
way from the end, so the "Dev" badge of a module hides before its tier does, and the first badge
always shows whole and stays clear of the lock and the buttons, even at the 200-unit minimum. Each
panel part can name its panels and give them badges (`PanelBodiesPart`'s `title(for:)` and
`titleBadges(for:)`). The first part that names a panel wins, and `PanelTitle` names every panel
that no part does.

## The fixed layout

The window has a second view mode beside Panels. Fixed arranges everything in three set columns, for
people who find a canvas of free frames too much at once. You pick it in Settings > Appearance >
Layout, and the choice is saved in ui-state.json, so Bifrost starts straight into it with no flash
of the panels first. The columns use the same square look as the panels, with the same borders,
title bars, fonts and transparency.

- The left column lists the sessions. New session sits at the top and a Settings button at the
  bottom, with the same warning dot as the side bar's. The sessions come in groups, so the ones that
  need you are always first. They're the ones of an [Overview](overview.md#the-tiles), without the
  pull requests, and nothing folds here. Each header shows the group's name in capitals and a count,
  and a group with nothing in it doesn't show. The rows in a group have the order they have in the
  Overview. Under Needs attention, Working and Dismissed, the line under a name says what the
  session asks or does, such as "Requires approval" or "Working, npm test, 2 min". In the other
  groups it's the project. The dot has the colour of the session's state: cyan for a new response,
  and white for one that waits for its agents.
  With no sessions the column says "No sessions yet.", but only once the list has loaded, so it
  doesn't flash up at the start. A problem with the list, or a missing claude, shows the same line
  the Overview does.
- The middle column shows the chat of the picked session. Its header has the context bar and
  percent, Open in terminal, Hand over, a ••• menu with the other row actions, and the toggle for
  the right column. The header always shows, with only the toggle when nothing's picked or a tab is
  in front, so the right column can always come back. While the column is hidden and extra credits
  were used recently, the toggle has the amber dot and the tooltip that the Usage HUD's button has
  in the side bar. A parked or external session shows its note in place of a terminal, as it does in
  a panel. With nothing picked it says "No session selected." Only the picked chat is attached at a
  time, so picking a session, even the one already picked, moves the keyboard focus to it. In the
  ••• menu the picked chat counts as the open one. Anything that closes the picked chat, such as
  Close window, Stop or a failed Take control, clears the pick, so the middle goes back to "No
  session selected."
- Show Info, the Event log, Trust, the Daily update, Performance, Heimdall's approval panel and
  every module panel open as tabs in the middle, after the Chat tab. Close Panel (Cmd+W) closes the
  front one. Esc and the Settings key open the Settings window, as they do in Panels. The Overview,
  its settings and the Watchlist don't open in Fixed, and Send message and Run slash command just
  show the session's chat.
- The right column holds Reviews, the usage bars and the service status. Opening one of those
  panels from anywhere shows the column.
- A module panel's tab is labelled "\<module\>: \<panel\>" and has the panel's icon, or the puzzle
  piece, and the Chat tab has the chat icon. A tab is at most 220 units wide and its title is cut
  at the end, clipped to the tab, so module text can't hang over the next tab or the chat header.
  The side bar is hidden in Fixed, so a module's panels open from Open in Settings > Modules, or
  from a click on one of its notifications. While a module tab is in front, the right end
  of the strip shows its badges and title bar actions, such as Update and Refresh, which a module
  tab would otherwise have nowhere to show (user decision, 2026-12-07). They never move into a
  menu, as Fixed has no Panel menu, so on a narrow middle the tabs shrink first. A press runs the
  action of the module drawn there, and nothing when another tab has come to the front since. With
  another panel or the Chat tab in front the end of the strip is empty. A module tab behind another
  leaves the window, so its module stops sending its screen, and it draws again from Heimdall's
  copy of its tree when its tab comes back. When the hub closes a module's panel, after Developer
  mode goes off, a Remove or a manifest that drops the panel, its tab closes too.
- A dialog, such as New session, shows over the columns, and over the canvas if you switch back
  while it's open.

The columns need 1052 units of width (240 for the sessions, at least 480 for the chat, 300 for the
right column and four gaps of 8), and all of them follow the Interface scale, so the right
column folds sooner at 150%. Below that width it folds by itself, and the toggle in the chat
header brings it back, with the chat narrowing to make room, until you next toggle it. The sessions
column never folds. A fold you make yourself is saved and holds at any width, so a hidden column
stays hidden when you widen the window. The window's minimum stays 800 x 500.

Switching leaves the panel layout as it was. Panel positions, saved layouts and modules stay as they
were, and Panels brings everything back, with the open chats attached again. A few session actions
in Fixed still reach the hidden panels, as they would in Panels: Stop and Delete close a chat's
frame, and Hand over moves the frame to the new session. Leaving Fixed brings each tab in the middle
back as a panel, with whatever it held, such as a review draft that isn't sent yet or a module
that's running, and the tab that was in front ends up on top. Settings has a window of its own, so
it stays as it is in both directions. The Overview, the Selected Item and the panel keys for stacks
and the Overview do nothing in Fixed. Of the row keys, only Select row 1 to 9 work there: they pick
a session of the sessions column, counted from the top. Cmd+Shift+N works too, and picks the next
session that needs you.

## The Overviews and the dialog history in the UI state

Besides the layouts, ui-state.json keeps the config of each Overview and the history of the New
session dialog. `UIState` in `BifrostLayout` holds both as plain JSON, because the types that know
their rules live in modules that come after it: `OverviewConfig` in `BifrostWindows` and `History`
in `BifrostSessions`. `overviewConfig`, `updateOverview` and `dialogHistory`
(`BifrostWindows/Model/UIStateValues.swift`) read and write them through those types.

- Each config sits under the panel ID of its Overview. Loading drops a key that isn't an
  `overview:<n>` ID, and an `overviews` value that isn't an object gives no configs at all. A save
  writes the keys in sorted order, and leaves out `overviews` when there are no configs.
- An Overview with no saved config, or with one that the Overview rules can't read, is as it is at
  first, and its first change starts from there. The other configs, the layouts and the history all
  survive a config that can't be read.
- A config from version 2.2 or before has tabs in it. They're ignored and written back as they were,
  so an older Bifrost still finds them. A frame that only had an Overview Settings panel goes, and
  the other panels of the layout stay where they were.
- A change saves only the config of its own Overview, and a change that has no effect saves
  nothing. So a config that can't be read stays in the file as it came until its own Overview
  saves over it. `docs/behaviour/overview.md` covers what a config holds.

The dialog history remembers what you used last, so the next new session starts from it:

- It keeps up to 10 recent folders, newest first, and the model and permission mode of the last
  session you started. The model is Default, Fable, Opus, Sonnet or Haiku, and the mode is
  acceptEdits, auto, manual, dontAsk or plan, or none for Claude Code's own default.
- It also keeps up to 8 recent slash commands, newest first. Running a command puts its trimmed
  text at the top, and text that Settings wouldn't accept as a slash command isn't remembered.
- On load, each list keeps its first good entries, without repeats, up to its limit. A folder has
  to start with `/`, and a command has to pass the slash command check of Settings with no spaces
  at its ends. An unknown model or mode falls back to the default, a value that isn't an object
  gives an empty history, and fields this app doesn't know are kept.
- The dialog offers the recent folders first and then each session's project folder (the
  repository, for a folder in a Claude worktree), up to 10 in all and without repeats.
- Two folders or commands match when they're equal strings, so two forms of one accented letter
  count as one entry. The 200-character limit of a command counts an emoji or an accented letter
  as one character, as Settings does.

The layout model sends each change to one receiver, which passes it on in a fixed order: the canvas,
then the chats, then the UI store.
