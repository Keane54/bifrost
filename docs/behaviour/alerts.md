# Alerts: behaviour

When a session needs you, Bifrost tells you, even while you're working in another app. A session row
can carry an alert box: a yellow box once Claude has finished its turn, and a red box when it needs
you, which happens at a permission prompt, after an error, or when a yellow box has waited long
enough to escalate. The boxes are what these rules count with and nothing draws them: a yellow box,
and the red one it escalates to, show as "New response" everywhere in Bifrost. Bifrost watches for
boxes as they appear, shows a macOS notification for each new one, and plays a short sound when a
box turns red. A finished turn only tells you about itself when you're actually waiting on it, which
means after you've sent the session a prompt, and that goes for its yellow box and for the red box
it escalates to, while a permission prompt, a question or an error tells you the first time one
comes up while the session needs you. This page covers the rules behind those alerts. The rules live
in `BifrostSessions/Model/Alerts/AlertRules.swift`, the alert service that applies them in
`BifrostSessions/Services/Alerts/`, and the two parts that talk to macOS, the system notifier and
the alert sound, in `BifrostSessions/UI/Alerts/`. A notification itself, and the notifier that every
part of Bifrost gives one to, are in `BifrostFoundation/Services/Notifier.swift`.

## The rule

**One sound each time a session needs you.** A session needs you from the moment it stops and can't
go on without you until it works again, however many pages, polls, boxes or background agents come
in between. A notification follows the same rule, and says it a little earlier for a finished turn.

| It counts, once each time | It doesn't count |
| --- | --- |
| A permission prompt, a question (also one in ordinary words) or an error, whoever started the turn | The next page of the same prompt, or the same error told twice |
| A turn you asked for that ended, once nobody has answered it for as long as Settings says | A turn that a background agent, a schedule, another session or Claude Code itself started |
| The first prompt or error after a finished turn that already told you | A box that clears and comes back, turns red or gets another cause with no work in between |
| The same session again, after it has worked | The session list saying "busy" while background agents run, or a subagent's tools |
| | A turn that ended while its agents work on, for as long as they do |
| | A turn you stopped yourself, a session that ended, and what already waited when Bifrost started |

Two sessions that need you within 2 seconds share a sound. The sections below have the details, and
`AlertDayTests` holds all of it to a made-up working day of events in
`BifrostLiveTests/Fixtures/alert-day.jsonl`, where any sound the day doesn't ask for fails. When an
alert comes at the wrong time in real use, add what happened to that day first.

## New boxes

The shell gives the session rows to the alert service each time they change, starting from the
first active poll of the session list. The service remembers the box of every row, which means its
colour and the time it appeared, and compares each update with the one before.

- A box is new when it starts a requirement. A requirement starts when a session stops and needs
  you, which means a yellow or red box appears, and it ends only when the session works again.
- Within one requirement a session gives one notification and one sound for its box, however many
  pages, causes or box times come, plus one alert for its first permission prompt, question or
  error if that comes later, say from a background agent after the turn has ended. A prompt with
  three pages gives one alert, not three.
- A box that clears and comes back with no work between is the same requirement. A yellow box
  that turns red is the same requirement, and so is a red box whose cause or time changes.
- While the row is live, work means the row is in the working state. The Live details mod gives
  that at the start of every turn, whoever started it, and after each tool the main agent runs,
  and so does a busy sample from the session list once the list has confirmed the box, unless the
  box is a prompt, which only the mod ends (see "States and alert boxes" in
  `docs/behaviour/registry.md`). The list's busy status doesn't count
  by itself, because the list keeps showing a session busy while its background agents or tasks
  run, long after its turn has ended, and every update would end the requirement. A subagent's
  tools don't count either. A very quick turn may not start a new alert, as its start and end can
  reach Bifrost together.
- A row that isn't live works when it's in the working state, or when the session list starts
  showing it busy after an update that didn't. A long busy run counts once, so a box that stays on
  the row through it gives one alert at most. There's no timer, so a burst of work shorter than
  one read of the list can be missed, and a quick new requirement then gives no second alert.
- The first update after Bifrost starts only records the boxes that are already there, so a
  start never sets off notifications for old boxes.
- A session that leaves the list ends its requirement, and new boxes are handled in the order of the
  rows.

## A finished turn

A session doesn't only work when you ask it to. When it runs background agents or tasks, each one
that reports back wakes the session for a turn of its own, and so does a message from another
session or agent. Each of those turns ends with a yellow box like any other, and a notification
for every one of them would tell you nothing new, so a yellow box only notifies you after you've
sent the session a prompt.

- A new yellow box gives a notification only when you've sent the session a prompt since its last
  yellow box, or since Bifrost started. A turn that a background task, another session or agent, a
  schedule, a system message or Claude Code itself started (a resume after a usage limit, say)
  stays quiet, though its box still shows on the row. Only a prompt you typed, sent from a Remote
  Control client or Slack, or sent by the host of an SDK session counts as yours.
- Each new yellow box uses up the prompts before it, even when no notification shows because the
  window has the focus or Notifications is off. Once you've seen the answer, a later wake-up won't
  tell you about it again.
- A turn that ends while the session's agents still work notifies you, as the answer may ask you
  something, but it doesn't use up your prompt. The ends as the agents report back one by one stay
  quiet, and the end after the last one notifies you again. This needs a copy of the mod that says
  which agents run. An agent that nobody has news of any more doesn't count.
- A turn that ends while a command runs in the background does the same, as the command wakes the
  session when it ends. One that never ends, such as a server, doesn't make the next ends tell you
  again.
- A question in ordinary words is only known once the session list says so, at the poll that
  follows half a second after the turn ends. The turn has given its own notification by then, and
  the one for the question takes its place.
- A prompt you type while a woken turn is still running counts, so the end of that turn notifies
  you.
- A red box with its own cause alerts the first time in a requirement. The first permission
  prompt, question or error notifies you and plays the sound, whatever started the turn, and that's
  also true
  when it follows a yellow box with no work between, whether that box notified you or not, so a
  background agent that stops at a permission prompt after the turn has ended still reaches you.
- A quiet yellow box that waits long enough to escalate plays no sound and sends no notification,
  because nothing is waiting for your reply. A yellow box that did notify you escalates as before,
  with its one sound, and one whose agents still work waits for the last of them first ("States and
  alert boxes" in `docs/behaviour/registry.md`). An escalated box that starts a requirement by
  itself, with no yellow box of that requirement before it, follows the yellow rule too: it only
  notifies you and plays the sound after you've sent the session a prompt.
- Bifrost learns who sent each prompt from the Live details mod (see "Who sent a prompt" in
  `docs/behaviour/live.md`), and only while the session's row is live. Without that, for example
  with Live details off or in a session that still runs an older copy of the mod, every new yellow
  box notifies, as it always did.

## The texts

| Box | Title | Body |
| --- | --- | --- |
| Yellow, or the red one it escalates to | The session name | New response |
| Red, with the session in the error state | The session name | Error |
| Red, with a question | The session name | Question |
| Red, with something to approve | The session name | Requires approval |
| A prompt that nobody can name | The session name | Needs attention |
| More than 3 new boxes in one update | Bifrost | 8 sessions need attention (with the real count) |

## Dismissing

You can dismiss a question, an approval or an error when you don't want to deal with it now: with
the × or D on its row, from the row's menu or in Selected Item. It only tidies up. Nothing is
answered, approved or stopped, and the session waits as long as it takes. The rule is in
`BifrostSessions/Model/Activity/RegistryDismissing.swift`.

- A dismissed session goes under Dismissed with its state in grey. It leaves the number on the Dock
  icon and the red dot, and its notification goes.
- Restore brings it back, as do D on the dismissed row and Cmd+Z. That plays no sound and shows no
  notification, as you know about it already.
- It doesn't come back by itself. The next question, approval or error of the same session does
  show, with its own notification and sound. When Bifrost can't tell whether something is new, it
  shows it, because a question you see twice is better than one you never see.
- With Live details, Bifrost knows how many calls wait and what the newest one is, so a second one
  shows even while the first still waits. Without them it only has the few words of the session
  list. If you answer the first in a terminal and another with the same words comes before the next
  poll, it takes them for one.
- A session that ended unexpectedly can be dismissed too. A start that waits for you to trust its
  folder can't, as nothing else would tell you about it.
- It's in memory only, so after a restart everything that still waits shows again.

A new response isn't dismissed, it's marked as read, with the same keys and in the same places. The
session is Idle then, just as after opening its chat. Marking as read never touches a question, an
approval or an error, also when one came in just as you pressed the key. "Mark as unread" in the
menus brings the response back with the age it had, until you open it or mark it as read again. It
gives no notification and no sound, and it never turns red.

## Notifications

- A notification shows only while Notifications is on in Settings and the main window doesn't
  have the focus. If you're already looking at Bifrost, the box itself is enough. A closed window
  never has the focus, and a headless test window counts as focused, so it never gets one. The PR
  Workspace shows no other session than the one that's up in it, so while it has the focus only that
  one gives no notification.
- One update shows at most 3 notifications. When more than 3 boxes appear at once you get a
  single summary instead, and clicking it opens no session.
- Box notifications are silent, because the alert sound below is their sound.
- The notifications come from the macOS notification centre, under Bifrost's own bundle ID. The
  first one asks you for permission, and macOS remembers your answer. They also show while
  Bifrost is the active app, as long as the main window isn't focused.
- Bifrost has one notifier, which the box alerts and the usage notification
  (`docs/behaviour/usage.md`) share. The app makes it as it starts, so a click on a notification
  reaches Bifrost even when it comes in early.
- If macOS refuses a notification, for example because notifications are off for Bifrost in System
  Settings, the Event log says "macOS didn't show a notification." once, with how often it happened,
  and that you can allow them in System Settings. The system log records the first refusal of each
  run.
- A session has at most one notification, and a newer one takes its place. It goes as soon as the
  session has no box any more, because you answered it, it was stopped or it left the list, say.
- The notification of a finished turn stays until somebody looks at the session or answers it, also
  when the session wakes itself: a background agent reports back, the box goes for a while, and the
  woken turn ends quietly, so nothing would take the notification's place. A permission prompt, a
  question or an error ends that too, and so does a park or the session leaving the list. It needs
  the prompts from the Live details mod ("A finished turn" above). Without them the notification
  goes with the box, and the next finished turn gives a new one.
- The summary goes once no session needs you any more.
- When Bifrost starts, it takes away in the same way what's left from before, as soon as the session
  list is there. It doesn't save the boxes, though, so it can't tell whether a session that sits
  there quietly still waits for your answer. The notification of such a session stays until the
  session works, parks or leaves the list.
- macOS keeps all of this. The identifier of the notification holds the session's row ID, so
  Bifrost saves nothing of its own. A notification that a version before 2.0 showed has no such
  identifier, so it stays until you clear it.
- For its other notifications (usage, Reviews, the Daily update and the modules), Bifrost remembers
  the click action of the 20 newest. Clicking an older one, or one from before a restart, only
  brings the app to the front, as macOS does for any notification.
- A test home (a start with `BIFROST_TEST_HOME`) records each notification in memory and shows
  none, so a test run never puts a real notification on screen.

## The number on the Dock icon

- While Notifications is on in Settings, the Dock icon shows how many sessions can't go on without
  you: the ones with a question, the ones that need an approval, and a start whose folder you
  haven't trusted yet. They're the ones under Needs attention in the Overview, so the
  two never disagree. New responses, errors, pull requests and what you've dismissed don't
  count, and the number goes with the last answer. The Overview button has a red dot for the same
  sessions, with Notifications off as well ("The side bar and layouts" in [windows](windows.md)).
- macOS counts the number as part of the permission for notifications and has a switch of its own
  for it. Bifrost never asks for that permission just for the number, so on a new Mac it starts
  after the yes to the first notification.
- Before it had a number, Bifrost only asked for notifications and sound. Apple says that an app
  that has its answer doesn't bring the question up again, but not what happens with something it
  adds later. So Bifrost asks for the number only as part of the first question, and on a Mac that
  answered before, the number may stay away. The red dot needs no permission.
- macOS takes the number away when Bifrost quits, and a test home sets none.

## The alert sound

- While Sound for red alerts is on in Settings, a red box plays the macOS system sound Ping, whether
  or not the window has the focus. A yellow box never plays it. Each requirement plays it once when
  its box is red, and once more for its first prompt or error if that comes later: a yellow box that
  turns red plays it at the red box, a quiet one plays none, and a red box that was already there at
  the start of Bifrost plays none.
- The sound plays at most once every 2 seconds, however many sessions need you. The gap is
  measured on a clock that doesn't jump when the Mac's time changes.
- A test home plays no sound, so a test run is always silent.
- If the sound can't play, Bifrost logs it and carries on.

## A click

- Clicking a box notification brings the main window to the front, restoring it if it was
  minimised and making Bifrost the active app, except in a test home, which never takes the
  focus. Bifrost then selects the session's row and opens it, just as a double-click on the row
  in the Overview does.
- A notification from before a restart opens its session too, also when the click is what starts
  Bifrost. The session then opens once the session list is there.
- If the window was closed, the click opens it first, and the session opens as soon as the
  window shows. It opens only once, so reopening the window later doesn't open it again.
- If a newer click comes while a session is still waiting for the window, the newer session
  replaces it.
- If the session has left the list by the time you click, or it's parked or external, the click
  still brings the window to the front but opens nothing.
