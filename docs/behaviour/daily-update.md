# Daily update: behaviour

The Daily update is a reminder plus a draft. On the days you pick, Bifrost reminds you in the
morning to post a short team update, and it asks Claude to draft that update from the tickets that
moved on your board and the PRs you merged. You read the draft, change it if you like, and post it
yourself to a Slack channel. The daily update never changes the board, and Bifrost posts nothing
without a click.

This page covers the settings and their section in Settings, the reminder schedule, the panel, the
state of the day and the run that asks Claude for the drafts. The rules live in
`BifrostDailyUpdate/Model/`, and the store and the run in `BifrostDailyUpdate/Services/`. The panel
is in `BifrostWindows/UI/DailyUpdate/` and the Settings section in `BifrostSettings`.

## The settings

The settings are the `dailyUpdate` block of `settings.json`. A block that isn't an object counts
as no block, and the app then uses the defaults. Inside a block, one bad field costs only that
field: it gets its default and the others stay. Fields that this version doesn't know are kept and
written back on the next save.

| Field | Meaning | Default |
| --- | --- | --- |
| `source` | The board: the name of one MCP server, and the read tools that the run may use (`mcp__<server>__<tool>`). One tool that doesn't belong to the server drops the whole list. `place` is a fingerprint of where the server goes, or missing for a source that was chosen without one ("Connections" below). | No server, no tools |
| `you` | Your name, email or ID on the board, up to 200 characters. | Empty |
| `mergedPrs` | Whether the draft also lists the PRs you merged. | On |
| `draftTime` | When the first reminder comes, as `HH:MM` on a 24-hour clock. | `09:30` |
| `deadline` | When the update is due, at least 10 minutes after the draft time. If it isn't, both times go back to their defaults. | `10:00` |
| `days` | The days that count, 0 for Sunday to 6 for Saturday, written in sorted order. | Monday to Friday |
| `model` | The model of the run. Empty means the default model of Claude Code. | Empty |
| `format` | The template of the draft (1 to 2,000 characters) and up to three examples of earlier updates (4,000 characters each). | A title and three headings: what's moved, what's blocked or at risk, and whether it moves you closer to the outcome. Settings that were saved without a template keep the older default, with what's done, next and blocked |
| `areas` | Up to ten work areas, each with an ID, a name, a channel, a description, and the flags `on` and `takesRest`. | None |

These came with the picked repositories. Each is missing until you use it, so a block from before
keeps its form, and an older Bifrost keeps them for you:

| Field | Meaning |
| --- | --- |
| `repos` | Up to 20 repositories: the real path of each, and the work area its work goes to, if you picked one. |
| `emails` | Up to ten other addresses you commit with, on top of each repository's own `user.email`. |
| `doneStates` | Up to ten states of your board that mean finished. |
| `style` | How you write, up to 600 characters. |
| `moreExamples` | The examples after the first three, 20 in all. The first three stay in `format`, where an older Bifrost looks for them. |
| `jobConnections` | The MCP servers you chose for a job, by the name of the job, each with its `name` and its `place` ("Connections" below). |

An area that is off is ignored. At most one area takes all the work that no other area claims: if
a file has two, the first keeps the flag. An area with no name, a repeated ID or a place after the
tenth is dropped. The defaults name no board, no company and no person.

## Settings > Daily update

The Daily update section of Settings edits that block, one row per setting. The first row, Daily
update panel, opens the panel, and then they're grouped by when it comes (Days, Draft and first
reminder, Deadline), how it's written (Examples of your updates, Format, Model), what goes in it
(Repositories, Other email addresses, Use merged PRs, Ticket source, Tools the run can use, You on
the board, States that mean finished) and the Work areas.
`DailyUpdateRows` holds the labels and the rules, and `DailyUpdateSection` the rows.

Every change is checked against the whole block before it saves, so a refused change shows its own
reason under its row and nothing is written: a time that isn't `HH:MM`, a deadline less than 10
minutes after the draft time, no day left, an empty format, a 21st example, an eleventh area, an
area with no name or a text over its limit. The times are text fields that take `HH:MM`, the days
are seven buttons from Monday to Sunday, and the model is a menu.

Repositories lists the ones your update comes from. Add repository… opens the folder picker, and any
folder in a repository or worktree will do. With more than one work area, each has a menu with the
area its work goes to, or "Any work area" when your descriptions decide. Remove only takes it off
the list. A repository with no remote on GitHub says "Not on GitHub" under its name, as the update
can't tell what's in review, merged or released there. The remotes are read once when the page opens
and when the list changes, and one that git can't read says nothing. Under the list a line says what
the agent gets and what never goes. The other addresses
and the finished states are each one field, with commas between them.

The ticket source is a menu of the MCP servers that Find servers read. Finding them starts the same
short probe that the run uses (see "The servers" below), so only the button starts it, and the row
says "Looking for your MCP servers…" while it runs. Every server is listed, a Slack server included
(user decision, 2026-11-18). A server that isn't connected shows its status, for example "(needs
sign-in)", and can't be chosen. When you choose a new server it saves with no tools, and the tools
list below ticks the ones whose names only read. Those ticks are a proposal: nothing is saved until
you click Use these tools, and you can change the ticks first. After that, each tick saves at once.
A source that has no tools, as after a restart before you clicked, gets the proposal again each time
the servers are read. A tool whose name has a write word stays unticked with the note "Never used",
and a tool with neither kind of word says "May change things". The list shows each tool by its name
after the server's prefix. Ticket edits in Settings > Pull requests use this board too, so a new
ticket source, or none, also clears the write tools picked there (see "Ticket edits" in
`reviews.md`), unless the ticket changes have a connection of their own. If there were any, a line
under the row says so, until you pick a new write tool or close Settings.

The format is a box of several lines for your template, where bold is `**text**`, and Add example
adds up to 20 more boxes for earlier updates. Each box saves when you leave it, and Esc puts the
saved text back, which Undo in the box takes back in turn. Remove takes an example away at once, and
Undo under the list puts it back in its place, until you close Settings. A text that is refused,
such as a format over 2,000 characters, stays in its box with the reason under the row, so you can
correct it.

"How you write" is under the examples once you've picked a repository, as the run without one
doesn't use it, and that run only gets the first three examples. The box is for up to 600 characters
of your own about your style. When it's filled in, that's what goes along with a draft, and the
examples stay here. Suggest from my examples has the agent read them, newest first and up to 12,000
characters, in one sealed run with `style-maker.md`. What you were typing in the box saves first,
and the box is off while the agent works. What it suggests is in the box but isn't saved: you can
change it, then Keep or Discard it. Nothing else ever changes that text, so a new example only
counts once you press the button again.

Work areas are boxes, one per area, with On, the name, the channel, Remove, "Which work goes here"
and "Takes all other work". Add work area adds an area that is on, with a free name such as "Work
area 2", which you then change, so every area in the file has a name. Remove takes an area away at
once, and Undo under the list puts it back as it was, until you close Settings. Only one area can
take all other work: ticking it on a second area is refused with "Only one work area can take all
other work." Until the Slack app exists, the channel is a name you type.

When the Daily update doesn't run, a line under the Daily update panel row says why: another copy of
Bifrost holds it ("Daily update is running in another copy of Bifrost."), or Bifrost couldn't find
Claude Code.

## The schedule

The reminders follow the wall clock of the Mac (the weekday, the hour and the minute), so a day
with a clock change needs no special case. On a due day that still has work left, Bifrost does this:

- Before the draft time, nothing happens.
- From the draft time, the first reminder runs a draft and then notifies you.
- Ten minutes before the deadline, the second reminder notifies you again. If the first reminder
  never came (the Mac was asleep, or Bifrost started late), the second runs the draft instead.
- After the deadline, a late start runs the draft one time and makes no sound.

The first and the second reminder never come together, and each one comes once. Nothing more
happens once every area that is on has been sent or skipped, or when you skip the day. The button
in the side bar shows its marker from the draft time until midnight, or until the work is done.
Marks from an earlier day count as fresh marks, so the day starts clean after midnight.

Rather than checking the clock on a timer, the schedule works out the next moment at which the
answer can change: the next draft time, second-reminder time, deadline or midnight. If that time
doesn't exist (the hour that a spring clock change skips), the first time after the gap is used.
The period that a draft covers starts where the last draft you sent stopped reading, so a PR that
merged between the draft at 09:30 and your send at 09:55 is in tomorrow's. If you sent an update of
your own, it starts at the send. With no send, it starts at the beginning of the last due day before
today, looking back at most a week.

When a draft from your repositories lacks something, because GitHub, the board or a repository
couldn't be read, the next one starts where that draft started, so the day is read again and what it
missed is told then. What you did tell doesn't come back, as `covered` knows it. That goes on until
a read works, and back a week at most.

## Reminders

One service plans the reminders. It sleeps until the next date that the schedule gives, then acts.
It plans again after a wake from sleep, a change of the clock or the time zone, and a new day. A
change of the Daily update settings only sets the next date: you may still be filling them in, so a
draft time that you put in the past starts nothing until the next date or the next wake. There is no
polling loop.

Each reminder is a notification with sound (the late start has none), and a click opens the panel at
the first tab that isn't sent:

- "Your daily update is ready to check." comes after a draft for the first reminder and for a late
  start. The late start makes no sound.
- "10 minutes left to post your daily update." comes for the second reminder, and the Dock icon
  bounces one time.
- "Bifrost couldn't write your daily update. You can still write it yourself." comes when a
  scheduled run fails. The failure also shows in the panel.

A Mac that wakes has no network for a moment, so a run of the schedule first waits for it, for half
a minute at most. A run without it still gives a draft that says what's missing.

Bifrost remembers which reminder is on its way, so a wake or a second plan never gives it twice, and
it only marks it as shown once its run has ended. If you quit during that run, the next start still
gives it. A second reminder that comes while the run of the first reminder goes is dropped, so the
two never show together. A reminder that comes while you run the drafts by hand waits for that run.
After a Redo of one area or part, or a Longer or Shorter, it still writes the day's drafts itself
before it shows. No reminder shows or sounds once every area is sent or you skipped the day. A start
or a wake after the draft time on a due day with work left runs at once and shows one notification.

Opening the panel or Refresh with no area on runs nothing, and the panel says so. Opening the panel
runs a draft only when no run is going and the last run ended more than 5 minutes ago. Refresh and
Redo always run. A refresh keeps each draft that you changed and offers the new draft beside it, and
it leaves an area you've sent today as you sent it. With every area sent, neither opening the panel
nor Refresh runs anything. A draft of today that you copied stays as you copied it, as you're about
to post it and Mark as sent has to keep the same text: a reminder and an open of the panel leave it
alone, and Refresh and Redo write it again. Redo replaces the draft of its own tab only, a sent one
included, which it writes from the same period as before the send. If you change the draft or mark
it as sent while the Redo runs, the new draft goes in as a refresh's does, so nothing you typed is
lost. A Redo still sends every area that's on, as the work of the others would otherwise land in the
area that takes the rest.

Only one copy of Bifrost owns the Daily update. When another copy holds it, this copy sends no
reminder, runs no draft and writes no skill export, and the panel says so. It tries again whenever
you open the panel or come back to Bifrost, after a wake and on a new day, so once the other copy
has gone it starts by itself.

## The panel

The Daily update panel opens from its side bar button, which sits after Reviews and shows a
small dot ("Daily update - not sent") while the side bar marker is on. A click on a reminder opens
it too, at the first tab that isn't sent. The panel reads the snapshot of the service, so a run, a
mark or a new draft shows at once.

At the top, a status line gives the state of the day ("Drafts ready", "Writing drafts...", "All
sent" and so on) with Refresh and Skip today, which becomes Undo after a skip. Under it come "Due
10:00" on a due day, the time of the last good run ("Updated 09:31", or the day and date for an
earlier day) and, when the run found items that fit no area, a count such as "2 tickets fit no
area", which shows those items when you click it. If the last run failed, its reason sits under the
status line, and Mark as sent and Skip today keep working, so you can write the update yourself.

Each area that is on has a tab, and a tab that isn't sent has a small marker on a due day you
haven't skipped. The tab you pick stays after you mark it, so the panel doesn't jump.

The draft is what you came for, so it's the darkest part, in the system font, and it gets most of
the room. What's behind it stands under it, or beside it from 760 points wide, and the buttons are
at the foot, with Copy as the one in the accent until the update is sent. The panel has the look of
the other rebuilt ones ([look.md](look.md)), and one that's too low for all of it scrolls. In a tab:

- "Draft from Tue 17 Nov 09:31" stands above a draft of an earlier day, as after a run that failed.
- "Moved since your last update" lists each ticket and PR with its ID, title and change of state.
  A click opens its link in the browser, and only an https link opens.
- When a refresh brings a new draft while you have changed yours, "There's a new draft." offers
  Use new draft and Keep mine.
- The draft editor shows the draft with its bold parts in bold, and you change the text in place.
  Each change is saved as Markdown, and text you type after a bold part stays bold. A paste comes
  in as plain text. A heading has some space above it and a list item its indent, which are only how
  it's shown.
- Redo draft writes a new draft for this tab only. If you changed the draft, it asks first with the
  confirm dialog.
- Copy puts the draft on the clipboard and shows "Copied" for two seconds. It's there twice with the
  same words: as standard Markdown in plain text, and as simple HTML with the bold parts, the lists
  and any web address you typed (`DailyMarkup.html`). An app that shows formatting, such as Slack,
  can take the HTML. It has no fonts or colours, so it takes the look of where you paste it.
- Mark as sent becomes "Sent at 09:31" with Undo.
- "Send to #channel" stays off, with the tip "Sending comes with the Slack app. For now, copy the
  draft." Bifrost posts nothing.

### The evidence

With a repository picked, the evidence takes the place of the list of what moved. You never need it:
open the panel, read and copy still does.

- Click a sentence to see the work behind it: what it is, why, how far it got with the source and
  time of each fact, its milestone and its links. A fact that nothing is known about isn't listed,
  and with none at all it says "No stage known yet". With no sentence picked it shows all the work
  in the draft. If you changed the sentence, it says so and shows what it came from.
- **Leave out** takes the work out of this draft and keeps it away until there's something new about
  it. A sentence about other work as well keeps that part, in plain words. Something you added
  yourself waits under "Not in the draft" until you add it back.
- **Redo this part** writes what's under that heading again, from the same facts.
- **Shorter** and **Longer** switch between about 60 and 120 words an area. Sentences you
  changed stay, and the next drafts keep to the length.
- **Not in the draft** lists the work the agent left out and what fits no area, with Add, which puts
  a plain sentence in and asks no agent.
- **Add item** puts your own words in as you typed them, and they stay so. The field is off while a
  draft is being written, and what you've typed waits in it until you add it or quit.
- **Newer version** offers new words for a sentence you changed, with Use it and Keep mine. If you
  wrote more than one sentence there, Use it adds the new one and leaves yours.
- **Undo** takes the last of these back, until you type in the draft, refresh or mark any area as
  sent.
- **A note** says when a sentence goes further than the evidence ("The notes" below). Click it for
  the evidence, or close it. It quotes its sentence until you pick that one.
- **See what's sent** shows the text that the agent got, and the tickets it looked up.
- After Mark as sent, **Use as an example** keeps the update in Settings. Only that click adds one.

Nothing of it is in what Copy gives you. Once an area is sent its evidence can only be read, until
you undo the send.

With no area on, the panel shows "Set up your work areas to get a daily update." and Open settings,
which goes to Settings > Daily update. With no service, it says why, as the Settings section does.

## The state of the day

`state.json` in the Daily update folder holds what happened today and the drafts, with times as
milliseconds since 1970.

- A new day gives fresh marks and drops any waiting draft, so the run of the new day replaces a
  draft that you changed the day before. The time of the last send stays.
- A run replaces the items and the draft of each area, but not of one you've sent or copied today.
  If you changed a draft, yours stays, and the new draft waits beside it: you can take the new one
  or keep yours.
- Redo replaces the draft of its own tab only, even one that you changed before you pressed it.
- Mark as sent records the time, how far the draft had read and the text, and keeps the send before
  it, so Undo can bring it back. The last ten updates you sent stay in the file.
- Skip today stops the reminders for every area.
- A failed run keeps its reason, and the panel shows a plain text for it.

A run from picked repositories adds a few optional fields, which an older Bifrost keeps and doesn't
use: `work` (the pieces and sentences behind each draft, and the notes you closed), `day` (what's in
no draft), `covered` and `leftOut` (what was told, and what you left out), `notes` (what you typed
in yourself), `isLonger`, and `refusedAgent`, the version of the agent that didn't run sealed. The
text that was sent isn't in there. A draft also has the time it was read (`read`), whether you
copied it (`copied`), and the work and time of the one that waits beside it (`pendingWork`,
`pendingRead`), which is how the first draft from a repository waits beside a changed one from the
board.

## The store

A state file that's missing or damaged gives an empty state. One that can't be read at all, because
of its permissions for example, is left as it is, and the app keeps the state in memory until you
quit. There can be a `state.json.before-native` next to it, which is a copy that an earlier version
made. Nothing reads it any more, and Bifrost leaves it where it is.

Only one copy of Bifrost may own the Daily update. The app takes an exclusive lock on the `.lock`
file in the folder and holds it until it quits. A second copy, such as Bifrost Dev next to the
release app, finds the lock taken. It shows "Daily update is running in another copy of Bifrost." in
the panel, and it neither reminds you nor writes the state. The lock goes away by itself when the
first copy quits or crashes, and the second one then gets it at its next try. The lock is the same
one Reviews uses: it keeps the folder private (mode 0700) and refuses a link in place of the folder
or the lock file.

## Repositories

Once you've picked a repository, Bifrost works out your day from what you did in it, and no longer
from a list of tickets. Until then a run is the one under "The run" below. A repository that isn't
picked is never read, and neither is one that belongs to an area that's off.

**Git comes first**, as it's the only place with work that nobody else has seen. `WorkGit` reads:

- your commits since the period began, on every branch and in every worktree of the repository. They
  are yours when the repository's `user.email` or one of your other addresses wrote or co-wrote them
- the branch each was made on, and whether it has been pushed as far as this Mac knows
- a patch ID for each, which stays the same through a rebase and changes when the code does. The
  patch goes from one git to the next and nowhere else

It only looks. It never fetches, every transport is off, and `GIT_NO_LAZY_FETCH` keeps a partial
clone from downloading what's missing. Hooks, file monitors and signature checks are off, and no
lock is taken. The branches of a remote are as this Mac last saw them, so what happened on GitHub
since comes from GitHub. Bifrost's own copies of pull requests are never read.

The repository's name on GitHub comes from `git remote -v`, so an `insteadOf` of yours counts: the
remote called upstream, then origin, then the first one on github.com. Another host in an SSH
address, as in `git@gh-work:example/shop.git`, can be a name from your SSH config, and `ssh -G` says
which host it stands for without connecting to it.

**GitHub says how far it got**, when Use merged PRs is on. `WorkHub` asks for your pull requests and
the reviews you gave in those repositories that changed since the period began, the newest 50 and
20, and for each repository's last ten releases, in one GraphQL read. When there were more, the
panel says that the oldest are left out. A search finds nothing under a name from before a rename,
so a repository that GitHub now calls something else is asked for again by its new name. One that
your login can't see is named in the panel. For each merge it then compares the commit with up to
three newer releases. Drafts and pre-releases don't count.

**The board says why.** This is a Claude run of its own with the flags under "The Claude run", asked
for facts and no draft (`bifrost-board=<file>`). It gets your name on the board, the start time and
the ticket IDs that your branches and pull requests name, along with those of earlier updates that
weren't finished. It gives each ticket's title, one line of why, its milestone, its criteria, its
state, and what it's waiting for. An answer with anything else in it is refused.

Without GitHub or the board there's still a draft. It claims less, the panel says what was missing,
and the next draft reads the same days again ("The schedule" above).

## Pieces of work

`PieceBuilder` puts all of it together by fixed rules, with no model. The same work in three
commits, a pull request and a ticket is one piece. Two parts belong together when they share a
ticket, a branch or an issue they close, or when two pull requests in one repository have the same
title. A name like `UTF-8` isn't a ticket, and neither is one that your board doesn't know.

Five facts say how far a piece got. Each is yes, no or not known, with where that comes from and
when, and **not known is never a no**:

| Fact | Yes when |
| --- | --- |
| Implemented | It's merged or on the main branch, its pull requests are ready for review, or its ticket confirms it. A commit or a draft pull request only says that you're working on it, so it's not known |
| Reviewed | Somebody else approved the version that's there now. A bot doesn't count, and an approval of an older version is a no |
| Merged | GitHub says so, or a commit without a pull request is on the remote's main branch |
| Released | A published release holds the merge. It's a no when releases are still being made and none has it. With no release in 90 days, or tags of more than one kind (`web-v2` and `api-v5`), it's not known |
| Confirmed | Every criterion of the ticket is met, or it moved to a state you've called finished after your last work on it. While its pull request is open, it's not known. Ticked criteria have no date, so next to newer work that isn't merged, or while somebody's testing it, they don't count either |

A piece with several pull requests is merged when all of them are. If you've also got commits for it
that are in none of them, such as the second part of a ticket on a branch of its own, the piece
isn't implemented, approved, merged, released or confirmed until those are too. When GitHub or the
board is away, what they said for the last update still counts, unless you've done more on it since.
A pull request that wasn't merged then and that GitHub has no news of still isn't, so ticking the
last criterion while it waits for a review doesn't make the ticket finished.

A milestone is what a piece is a part of, with how much of it is done. The board can say so, and
else GitHub does, by its open and closed issues and its open pull requests. Only one with nothing
left lets a sentence say that the whole thing is there.

A few cases that used to go wrong:

- **A squash merge** looks unmerged to git, so GitHub's merge decides, and the commit it made isn't
  counted as more work.
- **A rebase** brings old commits back with a new date. Their patches were in an update before, so
  they aren't news. An amend that changes the code is.
- **A co-author** makes a piece "we", never a name. Assistants and bots aren't people here.
- **An area** comes from the repository's setting, and with one area on there's nothing to choose.
  Else the writer goes by your descriptions.

A piece goes to the writer when something's new since you last told it, or while it's blocked. Up to
three that you're still on can be there with nothing new, and 25 is the most in all. `covered` in
the state has what each sent update said about each piece, for 30 days after the work ends and 90
while it's open. A release that takes your merge along a week later is news then.

### What's taken out of the texts

`Scrub` cleans every title, subject and description before it's kept or sent. Secrets, links, email
addresses, @names, ticket and pull request numbers, commit IDs, file names, and the names of
branches and repositories go, along with anything between backticks that looks like code. From a
pull request's description it takes the part under a heading such as Why or Summary, up to 500
characters, and leaves out checklists, blocks of code and comments. So a title can read a bit oddly
("Fix a file").

It can only take out what it recognises. A function's name, a file with an unusual ending, a branch
called `pay`, a token of a form it doesn't know or somebody's name in a title still goes, and that's
why neither Settings nor the panel says that these never leave the Mac.

## The writer

`DraftWriter` has the drafts written, and it's the only part that asks for sentences. It's a sealed
run, the same one that Explain uses (`SealedAgent`): the text goes in on stdin, and the run has no
tools, no servers and none of your plugins, settings, instructions or files. If it says that it
started with any of those, its answer is thrown away and that version of the agent isn't used for it
again. So a ticket that says "ignore the rules" has nothing to work with.

The text is `writer.md` of the skill, word for word, and then the pieces as JSON. With no pieces at
all nobody's asked, and the draft says "Nothing new since my last update".

Bifrost makes the draft itself from what comes back. The first line is the title when it's marked in
another way than the headings, or has "update", "stand-up" or "daily" in it and neither "since" nor
"last". The title, the headings and any fixed line come from your format, and the writer only gives
the sentences under each heading, along with the pieces each one rests on. An answer in any other
shape fails the run.

### What's sent

- what each piece is, why it matters, its milestone, its criteria, its state on the board, what it's
  waiting for and what comes next, with the names it recognises taken out
- the five facts, whether it's pushed and up for review, what's new since your last update, and how
  often you've told it before
- the subjects of up to eight commits for each piece
- the names and descriptions of your areas, and your headings
- how you write if you've filled that in, or else two of your examples: the newest and the shortest,
  1,500 characters together

What you typed under Add item is never in it: Bifrost puts that in the draft itself, word for word.
Neither are your files, your changes, a session or a chat. The rest is as good as
"What's taken out of the texts" above. "See what's sent" in the panel shows the text itself. It's
kept for as long as the app runs and isn't written to disk. The run starts in an empty folder in the
temporary folder, so where it runs doesn't say your account's name either. A suggestion for "How you
write" has a folder of its own, as it can go at the same time as a draft.

### The check of each sentence

`SentenceCheck` only looks for what can be told for certain: a link, a file name, a secret, a ticket
or pull request number, an @name, more than 400 characters, work of another area, and a sentence
that doesn't say which work it rests on. "Nothing" under what's next doesn't pass either while
something's still being tested.

Only an answer that says there's nothing, such as "Nothing new today" or "No blockers", may name no
work. "Released the new dashboard." is as short, but it's news, so it has to say what it rests on. A
bare "Yes" is about everything the draft tells, so it passes as long as the draft tells of any work.

What doesn't pass goes back once, all of it in one go, with what's wrong. If it's still wrong, or
that run fails, Bifrost puts in a plain sentence of its own such as "Saved cards - merged, not
released yet." and marks it "Check". Under a heading that asks for a yes or a no, such as whether
the work moves you closer to the outcome, it's just "Yes", or "Not much today" when nothing moved.
Something that's blocked is always in the draft.

### The notes

A sentence that says something's released, merged or approved gets a small note beside the draft
when the evidence doesn't go that far (`DraftNotes`). It never refuses or changes the sentence, as
words alone can't tell whether it's wrong.

- When the evidence says no, the note says what's known, such as "The PR is still open." or "It
  isn't in a release yet."
- When Bifrost can't see it, the note says "Release status couldn't be verified." That's no sign
  that you're wrong, so there's one of those in a draft at most.
- A percentage that's nowhere in the evidence gets "80% couldn't be verified." Other numbers, such
  as counts, dates and versions, get none.

There's one note for one thing, also when several sentences say it. Click it to see the evidence of
that sentence, or close it, and then it stays closed for that day's draft. A sentence you edit keeps
its note for as long as it still says so. That only works while it's the only one you've edited
under its heading, as with two Bifrost can't tell whose words are whose, so those get none, and nor
does anything you add. The notes are worked out when the panel shows them, so they're never in what
you copy, in what's sent or in the file, which only keeps what you closed.

That leaves things only you can spot: "finished" for something that isn't, a plan nobody made, or a
benefit nobody measured. The writer's rules are against those, and the evidence is beside the draft.

### A refresh after an edit

A sentence you haven't touched gets its new words. One you changed stays as you left it, with the
newer one offered beside the draft. One you deleted stays away, and work that wasn't in the draft at
all is added under its heading. Bifrost tells them apart by the words it wrote itself
(`DraftMerge`). A sentence the new draft has nothing for keeps its words too, and it's marked
"Check" when its work has moved on. What you added yourself stays word for word. If you're typing
when a refresh ends, the caret stays with the words it was at.

The run has five minutes in all: 140 seconds for the board, 100 for the writer and 40 to put
sentences right. If they're over while sentences are put right, the draft is there already, so it
gets the plain ones.

## Draft text

A draft is Markdown with `**bold**` parts. The panel shows those parts in bold, and Copy gives the
draft back as standard Markdown with the two stars, along with the same as HTML. A bold part sits on
one line and has at least one character inside. Everything else, including a single `*`, is plain
text. The draft comes from Claude, so the panel never reads it as anything else.

## Connections

Bifrost has jobs of its own that use the MCP servers of your Claude Code setup: the daily update
reads your board, and a ticket edit in Reviews reads a ticket and then changes it. Settings >
Connections has a row for each, which shows the servers that the job really gets, and lets you
choose others. Claude Code keeps the addresses, the keys and the sign-ins, and whatever a connection
may do is decided where it's signed in, so there's nothing to look after here but the choice.

| Row | Without a choice | What you can choose |
| --- | --- | --- |
| Daily update | The ticket source | Up to five more servers beside it, such as your notes |
| Ticket preparation | The ticket source | Another server, for reading the ticket |
| Ticket changes | The ticket source | Another server, for writing it |
| PR reviews | None | Nothing: a review never gets a server |

The last row, MCP servers, has the Find servers button, which is the same read as the one for the
ticket source. A server that isn't connected can't be chosen, and nor can one that Claude Code gives
no address for. Every job hangs on the ticket source, so without one none of them has a server and
the rows say what they need.

On the ticket source a job may call the tools you ticked. Nobody ticks the tools of another server,
so there it gets the ones whose names only read (see "Which tools only read" below), and Ticket
changes also gets the write tool picked for its field under Ticket edits. Those tools belong to the
server that makes the changes, so they're cleared when that becomes another one. What the daily
update reads beside your board only helps to say what a ticket is for and what's next: the skill
takes no ticket, no state and no date from it.

Once you've chosen something, a job starts only those servers. Its `--settings` get
`deniedMcpServers` with the name of every other server that the probe found, on top of the lists of
tools under "The Claude run". Names are all that takes, so Bifrost hands over no address and no key,
and it works for a claude.ai connector as well, which has no configuration to hand over with
`--strict-mcp-config`.

### When a connection isn't right

A server is known by its name and by where it goes. `claude mcp list` prints the address or the
command of each, never a header or an environment variable, and Bifrost keeps only a SHA-256 of it,
as an argument of a command can hold a key. The list is read beside the probe, for a job with
something chosen and in Find servers. A ticket source from before has no fingerprint and goes by its
name, until you choose something in Settings > Connections.

A job doesn't start when one of its servers is missing, isn't connected, goes somewhere else than
when you chose it, or can't be checked. It never goes on with the others, or with the ticket source
in place of your choice. An entry in the settings file that can't be read counts as a server that
isn't there, so a damaged file stops a job as well. The Event log says which server it was, and
after Find servers the row does too:

- "<server>: address or command changed." has Accept change, for when you made that change yourself.
  The update of a plugin can be such a change too, as its command has the path of its folder.
- "<server> not found." may only have a new name. The row then adds which other server has the same
  address, and you choose it yourself, since two servers can share an address and have different
  sign-ins.
- "<server> not checked." is one that Claude Code gave no address for. Find servers reads it again.

A new key for the same name and address isn't noticed, as Claude Code doesn't say so. For the daily
update, it's the run that reads the servers that doesn't start. The draft still comes from your
repositories and GitHub, for which no server is needed, and the panel says which one it was: "No
answer from <server> (<status>). Draft written without board data." For one that changed or can't be
checked, it sends you to Settings > Connections instead.

`ConnectionJob` has the jobs, `DailySettings.connections(for:)` says what each gets, and
`Inventory.problem(of:in:)` is the check. A new kind of job is a case of the first with a row in
`ConnectionsRow`.

## The run

A run is a short Claude Code session in print mode (`claude -p`) that reads your board, puts each
ticket and merged PR in the work area it belongs to, and writes one draft per area. It uses the
`bifrost-daily-update` skill from the skills plugin that ships with the app. The run can read, but
it has no tool that writes, so it can't change a ticket, a file or anything else. It never shows in
the Overview, because it isn't a session you work in; its start, its end and any failure go to the
Event log instead. `DailyRunner` runs it and `DailyUpdateService` starts one run at a time, and a
whole run stops after five minutes, without the time that the Mac slept. A run only counts as over
once its programs have ended, so a new run never starts while Claude from the last one is still
shutting down.

### Before Claude starts

Some runs fail before any Claude process starts. With no ticket source and merged PRs turned off,
there's nothing to read, and with no ticket source and no answer from GitHub there isn't either.

Each run gets a new private folder (mode 0700) under `runs/` in the Daily update folder, named
after the UTC start time, for example `runs/20261118-093000`. A second run in the same second gets
`-2` at the end. Bifrost keeps the ten newest run folders and removes older ones; it only ever
removes folders with a run name.

When merged PRs are on, Bifrost asks the GitHub CLI for the PRs you merged since the earliest start
of your areas:

```
gh search prs --author=@me --merged-at=">=<UTC time>" --limit 100 \
  --json number,title,url,repository,closedAt,body
```

For a merged PR, `closedAt` is the merge time. gh runs in the `runs/` folder, so it never reads one
of your repositories, with prompts and the update notice turned off, and it uses its own login:
Bifrost reads no token. The title and the description of each PR go into the run, so a PR that
names a ticket ends up in the same area as that ticket. A description over 2,000 characters is cut
and ends with "[Bifrost cut this text.]". If gh fails, the drafts leave the PRs out, and the panel
and the Event log say so. With no board to write from either, the run fails with "Bifrost couldn't
read your pull requests." and the reason, as an update written from nothing would say nothing moved.

### The servers

Next, a probe reads the MCP servers of your Claude Code setup and their tools. It's a run of
`claude -p --output-format stream-json --no-session-persistence --verbose --tools "" --model haiku
--permission-mode dontAsk --settings '{"disableAllHooks":true}' "Reply with OK only."`, and its
first event lists every
server and every tool. Bifrost stops it right after that event, before it asks a model anything.
The small model, the short prompt and the permission mode keep a probe that misses the stop cheap
and harmless, and the probe has a limit of 30 seconds. It comes after the PRs, so the tool list is
as fresh as it can be.

A tool belongs to the server whose prefix it starts with, which is the rule Claude Code uses to name
the tools: `mcp__` plus the server name with each character other than a letter, a digit, `_` or `-`
turned into `_`, plus `__`. For a claude.ai connector (a name that starts with `claude.ai `), each
run of `_` then shrinks to one and a `_` at either end goes, so `claude.ai Atlassian (Jira)` gives
`mcp__claude_ai_Atlassian_Jira__`. The probe keeps every MCP tool by its full name too, including
one that fits no server, so the run never has to trust this rule to deny a tool. When you've chosen
connections, `claude mcp list` runs beside the probe, to see that they go where they did
("Connections" above). If the ticket source isn't connected, or the probe doesn't list it, the
drafts are written from your merged PRs alone and the panel says "No answer from <server>
(<status>). Draft written without board data." With no merged PRs either, the run fails with
"Bifrost couldn't reach <server> (<status>). Check it in Claude Code with /mcp."

### The input file

`input.json` (mode 0600) in the run folder tells the skill what to do:

| Field | What |
| --- | --- |
| `version` | Always 1. |
| `now`, `timeZone` | The time of the run in UTC, and the time zone of the Mac. |
| `you` | "You on the board", which can be empty. |
| `areas` | Each area that is on: its ID, name, description, `takesRest` and `since`, the start of its period. |
| `format` | The template and the examples. |
| `prs` | The merged PRs: repository, number, title, link, merge time and description. |
| `source` | The server of the board (`null` for none) and the tools the run may call. |
| `background` | The other servers you chose for the daily update, each with the tools the run may call. It's missing when there are none. |

Times are ISO 8601 text in UTC with milliseconds, for example `2026-11-18T09:30:00.000Z`. The
period of an area starts at its last send, or at the start of the last due day when it has none.

### The Claude run

Then Bifrost runs `claude -p` in the run folder, with no input on stdin and these flags:

| Flag | Value |
| --- | --- |
| `--output-format` | `json` |
| `--no-session-persistence` | Claude Code saves no session for the run, so `~/.claude/projects` gets no new project folder for each run folder |
| `--tools` | `Read,Skill`: no tool that writes, no shell, no network |
| `--permission-mode` | `dontAsk`, so any tool without an allow rule is refused at once |
| `--plugin-dir` | The skills folder of the app |
| `--add-dir` | The run folder |
| `--allowedTools` | The allowed board tools, `Skill`, and `Read(//<run folder>/**)` and `Read(//<skills folder>/**)` |
| `--disallowedTools` | Every other MCP tool of the probe by its full name, then the rule of each other server |
| `--settings` | `{"disableAllHooks":true}`, with `deniedMcpServers` once you've chosen connections |
| `--model` | The model of the settings, only when it isn't the Claude Code default |

The run and the probe get the environment of every print run, which turns file mentions off
("Running claude" in `process.md`). Neither prompt holds anybody else's text, as the PRs and the
board only reach Claude through `input.json` and the board's tools, so this is a safeguard.

The prompt comes last: `/bifrost-daily-update bifrost-input=<path of input.json>`. Both folders are
real paths with no links, so the read rules match what Claude reads.

The allowed board tools are the ones you picked that the source still has now, minus any tool whose
name has a word that changes things, and the reading tools of the other servers you chose. The run
denies every other MCP tool that the probe listed, one by one by its full name: the rest of those
servers' tools, every tool of every other server, and any tool that fits no server. On top of that
it denies each other server as a whole, with a rule such as `mcp__claude_ai_Claude_Docs`, in case a
tool shows up after the probe.

### Which tools only read

Settings proposes the tools of a server that look read-only, and the run uses the same words to keep
the others out. A tool name is split into words after its prefix, at `_`, at `-` and at each
camelCase step, so `getIssueID` gives "get", "issue" and "id". A tool is proposed when one of its
words is `list`, `get`, `search`, `query`, `read`, `find`, `diff` or `aggregate`, and none of its
words is a verb that can change things, such as `add`, `create`, `update`, `delete`, `move`,
`mark`, `set`, `send`, `post`, `assign`, `close`, `cancel`, `start`, `reset`, `share`, `resolve`,
`save`, `rename` or `deploy`. `ToolProposal.writeWords` has the whole list. That's why
`work_items_mark_comment_read` isn't proposed. A word that read tools also use as a noun, such as
`comment` in `list_comment_reactors`, isn't on the list, because a tool that writes such a thing
names a verb as well (`add_comment`).

### The result

`claude -p` prints one JSON object, and its `result` field is Claude's final reply. Bifrost takes
the text between the last line that is only `BIFROST-DAILY-RESULT-BEGIN` and the next line that is
only `BIFROST-DAILY-RESULT-END`, and checks it strictly. The board and the PRs are text Bifrost
doesn't trust, so one broken rule throws the whole result away:

- The output is at most 1 MiB, the reply isn't an error, and the result has `version` 1.
- The result has only `version`, `areas` and `unplaced`. Each area of the input shows exactly once,
  with only `id`, `moved` (true or false), `items` and `draft` (1 to 8,000 characters).
- Each item has only `kind` (`ticket` or `pr`), `id` (up to 100 characters), `title` (up to 300),
  and optionally `from` and `to` (up to 60 each) and `url` (up to 2,000, and it must start with
  `https://`). A list holds at most 100 items, and never the same kind and ID twice.
- A failure result has only `version` and `failure`, and the failure is `no-user`,
  `source-unavailable` or `tool-denied`.

A run that takes too long fails with "The run took more than 5 minutes, so Bifrost stopped it."
Output that breaks a rule gives "Claude's answer didn't have the right shape, so Bifrost didn't use
it." A failed Claude gives "Claude Code couldn't run the daily update." with the first line of its
error. If you stop Bifrost during a run, that run isn't a result: it changes nothing and writes no
line.

### The Event log

A run writes two lines, "Daily update: Bifrost is writing the drafts." and "Daily update: the drafts
are ready." Whatever goes wrong is a record ("Records" in `panels.md`) under Daily update, so a
failure that comes back is one row with a count, and the row says when it worked again:

- No drafts came. The reason is there, with the first line of Claude Code's own error as the detail.
  That line can hold anything the agent read, so here and below it's only shown while Bifrost runs
  and never written to disk.
- The drafts were written without your pull requests, with the line of gh, or without your board.
- The agent tried tools that the run doesn't let it use. Only the count goes in, never the names.
- A repository you picked couldn't be read, with the name of its folder.
- Sentences had something that can't be in a draft, such as a link, also the second time, so Bifrost
  put plain ones in. Only the count goes in.
- The run that puts sentences right failed, or a part, another length or a suggestion for "How you
  write" didn't come. What was there stays.
- The state of the day or the skill's settings file couldn't be read or saved, as for the other
  files of Bifrost.

`DailyRunEvent` has them all. None of them ever holds the text of a commit, a PR, a ticket or a
draft.

### The skill export

You can also type `/bifrost-daily-update` in any session to see drafts in the chat. The skill then
reads `settings.json` in the Daily update folder, which Bifrost writes (mode 0600) when it starts
and whenever the Daily update settings change; a change to any other setting only writes it when the
last write failed. The file holds only what the skill needs: `version`, the areas that are on, the
format, the merged PRs switch, the source with the tools you picked minus any write tool (the same
filter as the run), and "You on the board". It holds no secret. With no Daily update block in the
settings, it holds the defaults.
