# The review window: behaviour

The review window is where you go through pull requests: the ones that need you in a list at the
left, and the one you've opened beside it, with its overview, its files and its checks. It's a
window of its own, so it can stand next to your sessions or on another screen, and Bifrost's main
window goes on as if it weren't there.

In the app it's called the PR Workspace. Open PR Workspace in the Window menu opens it, and so does
its shortcut, Cmd+P by default, from any window of Bifrost. The Reviews button in the side bar opens
it too, unless you've set that to open the panel (see [The panel](reviews.md#the-panel)), and the
Reviews panel has a button for it. If it's open already, each of them brings it to the front.

The Dock and the Window menu list it with the first words of the pull request that's open, as in "PR
Workspace - Make refunds safe to retry, so…". While the title isn't known it's the repository and
the number.

What you mark and write is saved on this Mac, and nothing goes to GitHub until you click for it.

`ReviewWindow` in `BifrostReviewsUI/UI/Workspace` is the window and `ReviewPage` is what it shows,
with `PRFacts` for what GitHub says about the open pull request and `FilesPage` for its files,
which has `FileFind` and `RepositoryCopy` for find and the copy of the repository. `ReviewWriting`
is what you write in it. The rules of the list are in `BifrostReviews/Model/Queue` and the ones of
the files in `FileList.swift`. `OpenPRReader` does the reading, and `ShellReviewWindow.swift`
connects it all to the rest of the app.

Drawing the list reads it many times over, so it's kept until something it's made from is different.
`PRQueueFacts` is everything the list itself is made from and `ShownQueue` everything that decides
what you see of it, such as the search. The rules can't read anything else, so what a new one needs
has to go in there.

## The list

When the window opens, so does the pull request you left last, or else the first that needs you.

Every pull request you can do something about is in the list once, in the first group that fits:

| Group | What's in it |
| --- | --- |
| For review | Your review is asked for, or your team's, or there are new commits since you asked for changes |
| Requires attention | One of your own has a conflict, a failed check, requested changes, an open comment, or something from Huginn that waits for you, or it's behind its target and nothing else is waited for |
| Ready to merge | One of your own that GitHub lets you merge now |
| Waiting | It's somebody else's move |
| Drafts | A draft that needs nothing from you yet, your own or one you're asked to review |
| Reviewed | You've approved it or commented on it |
| Snoozed | You've put it off until later |
| Closed | It has merged or closed since you reviewed it |

- Waiting is always in small groups, by what it waits for: Awaiting review, Changes requested,
  Checks running, Checking for conflicts and Blocked on GitHub, in that order and only the ones with
  something in them. Their headings go by with the rows and don't fold.
- Each heading has the number of rows under it in brackets, and how many of them are new. The first
  number has a plus after it when GitHub gave only a part of the list, as there may be more.
- A click on a heading folds its group. Drafts, Snoozed and Closed start folded, unless the pull
  request you have open is in there. A group with nothing in it isn't shown. When nothing is for
  review and nothing needs attention, the list says "Nothing needs attention". With only a part of
  the list nobody can know that, so it says "Couldn't load the whole list" instead.
- Ready to merge is what GitHub itself says: the required checks have passed, the approvals the
  target asks for are there, nothing conflicts, and it isn't a draft. Where no approval is needed it
  can be there before anybody has looked, and then the row says which person or team you're still
  waiting for. "More conversations" says that GitHub has more of them than the list reads, so an
  older one can still be open, and the merge itself checks them all. One of your own from a fork is
  in here too when you can merge it, and its merge goes on GitHub.
- For review has what asks you by name first, then what asks your team, and last what others have
  approved already. In those three parts, in Requires attention and in Ready to merge the longest
  wait comes first, and in the other groups the newest. A row whose time nobody knows is the last
  one.
- When GitHub blocks one of your own and doesn't say why, it's under Blocked on GitHub.
- One you asked for changes on comes back as Re-review with "New commits" once there are any. One
  you approved or only commented on stays in Reviewed.
- One of your own is always listed as yours, also when a team you're in is asked to review it.
- A row starts with what you'd do, such as Review or Reply, then has the title in two lines at most
  and the reasons it's there. Last come its author, repository and number, a pencil with what you've
  written and not sent or how a submission that isn't done stands, and its age. Rows in the other
  groups don't ask for anything, so they start with the icon of how the pull request stands (see
  "Open, draft, merged or closed"). In Waiting the small heading has the mark, so its rows have none
  and only add who was asked, or how many of all the checks still run, as in "6 of 9 running". That
  number is only there when the list has every check. Whatever is cut off is in the tooltip.
- The queue has less room than the table, so there it's "1 check failed" without the name of the
  check, and "New commits". When the one that's open has commits since your review, its row says how
  many.
- When the reasons don't fit, whole ones go from the end and "+2" says how many, and what's broken
  comes first. `QueueRow` works out what a row says and how high it is, and `QueueRowViews.swift`
  draws it, so rows that are out of sight are never laid out.
- A square marker is for something new since you last had the pull request open, and the title is a
  little heavier then. There's no word for it. Bifrost keeps that time in the `opened` field of the
  Reviews state (`docs/behaviour/reviews.md`).
- The filter in the bar leaves one repository, or only what's new. A chip under the search says so
  and takes it away again.
- A comment on one of your own needs you until you've answered it, or opened the pull request and
  left it again, and so does the text of a review that only comments. What comes in while the window
  isn't in front hasn't been seen by leaving. An open conversation needs you until you've answered,
  however often you look, and a bot's answer isn't yours.
- A review where Huginn waits for your answer stays in For review and says "Question", as in the
  Reviews panel. The mark for Huginn at work is only there again once you've answered.
- Requested changes stop being a reason once you've asked that person for another review.
- The search finds the rows with every word you type in their title, author, repository, number or
  reasons, the folded ones too. Return opens the first one, and Esc clears the text and then leaves
  the field.
- A right-click gives what you can do from the list: open it on GitHub, copy its link, merge it when
  it's ready (see "Merging"), have Huginn review it, cancel that, snooze it, or take it off the
  list. Snooze starts at the click, so the item says until when.
- The foot names the groups that start further down, with their numbers, and a click goes there.
  When Bifrost couldn't look at GitHub it says so with the time of the list you still see, and with
  only a part of the list it says "Part of the list". When it last looked is in the tooltip of the
  button that looks again.
- A draft of your own is in Requires attention when it needs you, and in Drafts otherwise, where the
  row says it's yours.
- Somebody else's draft waits in Drafts until it's ready for review. Until then it doesn't light the
  dot on the Reviews button, flash or send an alert, and then it's in For review with the alert that
  any new request gets. One you've snoozed or already reviewed is where those are.

## All pull requests

With nothing open, a table of every pull request fills the window, with what to do, how it stands,
the title, the reasons, repository, author, size and age. The button in the bar brings it up at any
time. A click or Return opens one, and Esc goes back to the one you had. The repositories are above
it, so you can leave only one. When the window gets narrower the author and the size go first.

## Opening it from a row

A double-click on a row of the Reviews panel, or Open in PR Workspace in its menu, opens the window
on its pull request. The row's own buttons open it there too, at Huginn's findings, at what you
wrote or with the merge sheet up, whichever you clicked (see
[Opening a review](reviews.md#opening-a-review)). When the window is already there, it goes to that
pull request.

On a pull request of yours where Huginn asks something or has something ready, a click on the
row, Review on it or in its menu, and the notification "Comments require attention" open the window
too. Overview goes to the first question, or else the first reply or ticket edit, once the
conversations have been read, and with only fixes the first one's page opens
(`ReviewPage.showProposals`). When all of it is unused, Overview goes to that line. The keyboard
stays where it was, so nothing is answered or posted by a key you pressed for something else.
They do that whatever you've set the Reviews button to open. `reviews.md` has the rules for all of
it (see [Huginn's proposals](reviews.md#huginns-proposals)).

## One that left your lists

A pull request can leave every list while there's still something of yours in it, as after a merge
or when its repository was renamed. GitHub may have nothing left to read, so opening it shows just
what you wrote: your draft, new words for a comment you've sent, your private notes and any text an
older build kept, each with its place. You can select any of it, and **Copy all** takes the lot.
**Open on GitHub** is there too. **Delete…** asks first, and leaves a draft that's still being sent
as it is. `KeptTextView` draws it.

## The open pull request

You pick a view with the tabs in the middle of the bar, or with 1, 2 and 3. Another pull request
starts at Overview, however you get to it, unless what you clicked leads to a place in it. Opening
the one that's up already changes nothing, and neither does a new look at GitHub.

The comparison is read when you look at Files, or after half a second on Overview, which says how
many files are left. A file's lines are only read when it's about to come into view, so a large pull
request opens as fast as a small one. A file that couldn't be loaded folds, and its header says so
with a Try again button. An answer that comes after you've moved on to another pull request is
dropped.

An approval needs to know that you've had the comparison in front of you. The window can say so
only for the one that's up now, once its code has been drawn where you can see it, and with no file
in it that couldn't be loaded (`FilesPage.comparisonShown`). One that comes up behind Overview
doesn't count until you look at Files. A file that Git was too slow for doesn't stop an approval,
but until its lines are here it's named beside Approve, as nobody has seen it.

## What's read

When you open a pull request, Bifrost reads two things from GitHub: how it is now, with its checks,
and everything that's been said in it. It reads both again each time it has looked at GitHub for
the list, for as long as the pull request is open in the window, so Overview, Checks and Files all
talk about the same moment.

The last read of the 20 pull requests you were in most recently stays in memory (`PRFacts`), so
going back to one shows it at once. It's read again behind that, and what's up stays put until the
new answer is there. When the last read is less than a minute old and Bifrost hasn't looked at
GitHub since, it isn't read again. A pull request that leaves the list is forgotten, and so is
everything when another account signs in or the window closes. Files keeps the last five comparisons
in the same way (`FilesPage`), each for the scope and your newest review. The kept one is there at
once, and another takes its place only when there has been a push or the target has changed.

When the pointer rests on a row for 0.2 seconds, Bifrost reads what it would read if you opened it,
so it's often there by the time you click. It does that for at most two pull requests at a time and
never copies or fetches a repository for it, and the row doesn't count as opened. One that's still
waiting for its turn is dropped when the pointer leaves, and opening the row joins a read that's
running.

A kept read is only something to look at. Submit, Approve, Resolve, Update branch, Push merge and
Ready for review each read GitHub themselves right before they write, and nobody is offered or named
for another review until the new conversations are there.

- A read that fails never looks like an empty answer. The part it's for says that it couldn't be
  loaded and why, with Try again. When there's an earlier answer that one stays up, with "Couldn't
  refresh" and how old it is.
- What Bifrost couldn't work out for itself is tried again each time GitHub has answered: the files,
  what's left since your review, the lines of a finding or a note, and the size of a commit. A copy
  you've cancelled only starts again when you say so.
- GitHub gives long lists in parts and Bifrost stops at a limit. The page says that there are more
  on GitHub then.
- The comparison comes from Bifrost's own clone (`docs/behaviour/review-diff.md`). When there's none
  yet, it's made once a pull request has been open for half a second, so going down the list with
  the arrow keys doesn't copy everything you pass. Copies are made one at a time. One that's still
  waiting for its turn is dropped when you move on, and one that's being made goes on. Overview and
  Checks work meanwhile, and Files says "Copying the repository… 40%" with Cancel, "Waiting to copy
  the repository…" while another one goes first, or why that failed with Try again.
- Bifrost then fetches exactly the commit GitHub named, into refs of the window's own
  (`refs/bifrost/window`), so it never gets in the way of Huginn's round. When the branch it
  targets is gone, the commit GitHub kept for it is used.

## Overview

Under the title is what there is to do, the most pressing first, with its age, what's behind it and
one button that takes you there. The first button is the main one. It starts from the reasons of the
row in the list and fills them in with what GitHub has said since, so a comment you've answered is
gone. On your own that's every open conversation somebody else spoke last in, and the newest comment
or review text that's on the whole of it, and on another's only the ones you've said something in. A
bot doesn't count as somebody who spoke. `OverviewPoints` makes the list and `OverviewViews.swift`
draws it.

Things that belong together are one point with the rest as lines under it, and only when the data
says that they do: a fix and the conversation or the checks it's for, two fixes that are one commit,
or a comment and a finding on the same lines of the same commit. Each keeps its own line with who
said it and where it leads, as sharing lines doesn't mean that one answers the other. Nothing is
joined because it sounds alike.

Two or more comments that wait for you are one line, "2 new replies" or "3 new comments", with who
they're from and when the newest came. A click on the line opens it, and then each of them is there
with who said it, when, where and its first two lines, the newest first. View on the line goes to
the newest one, and each has a View of its own. One you've started to answer, or that has a fix or a
failed check, is still a point by itself. When somebody else has commented on the whole pull request
since you last did, each of those comments waits for you, but not a bot's. GitHub doesn't say which
one a comment of yours answers, so it counts for everything before it.

When the list knows of a reply or a comment that isn't in what the page could read, there's a line
for that too, with Open on GitHub, so nothing the list says is missing here.

After a review of yours, the commits that were pushed since are a point too, right after the
request. It's one line with Review all and One by one on it, and it opens like the comments do. What
you've opened stays open for as long as you're on that pull request. The list has the commit you
reviewed and the newest one, how much changed between them, and each commit with its title, author,
time and size, the oldest first. A click on one opens it by itself in Files, Review all opens
everything since your review, and One by one starts with the oldest. A longer list shows eight until
you ask for the rest. What came in from the target branch isn't listed, and a merge has no size, as
what it brought in is somebody else's work.

After a force-push your reviewed commit isn't in the branch any more, so the point says the commits
were replaced, how many files differ from what you reviewed, and lists the ones that are there now.
When there are more than a thousand, or when GitHub doesn't have the reviewed commit any more,
there's no list and no number.

Git says all of this from Bifrost's own clone, so it's there once the files have been compared,
which starts by itself when you open a pull request. The sizes come a moment later, one after the
other, as Git may still have to fetch the files of a commit (`CommitSteps.readSizes`).

When somebody has asked for changes, the point says who and quotes them, and View goes to what they
said. That's over once you've asked for another review or GitHub says it's approved, and a bot's
isn't there unless GitHub itself says that changes are requested. What Huginn wants from you is
in its strip over the points (see "Huginn's work"), so it's no point as well.

On your own pull request the button is Request review… once there are commits they haven't seen and
none of their conversations is open, and View review under the text goes to what they wrote. The
same button is under the reviewers at the side for as long as there's somebody to ask, and in the
Review menu, which says why when there isn't (`ReviewPage.askOffer`). They all open the sheet, and
nothing goes before you click there (see "Submitting"). Once somebody has been asked and you close
it, the page is read again, so the point goes straight away.

When several checks failed, the ones that don't have to pass are the last ones and say "(optional)".
Two jobs with the same name count as two when they're from different workflows, and each then has
its workflow's before its own, as in "Nightly / test".

**Merge requirements** are at the side. Each says how it is now and never what's asked for, with
what's in the way first. A red cross is broken, an amber "!" is worth a look, a blue person is a
missing approval, and a grey dash is a skipped check. What GitHub hasn't answered has a mark of its
own and never looks met. Checks and the points above use the same marks. `MergeNeed` has the rules.

- When the checks couldn't be read here but the list says that they failed or are running, that's
  what the requirements, Checks and its tab say too, with the time the list is from. A conflict the
  list knows of is there in the same way. When the list
  says they passed it stays "Check status unavailable", as that may not be so any more.
- A failed check that's required and one that isn't are told apart, as in "1 required check failed"
  with its name under it, and "2 optional checks failed" with "Not required to merge". When GitHub's
  list is cut or doesn't say which are required, it's only "3 checks failed".
- "1 check skipped" is there when the whole list was read, and those aren't in the number that
  passed.
- "3 open conversations" is what Overview shows as not resolved. Whether they stop the merge is up
  to the target, so "Blocked on GitHub" can be there as well. It has no number when only a part of
  them was read.
- When only a check that isn't required failed and its name isn't known, it's "Checks" with "Not
  required to merge", so the tick for the required ones never hides it. The same goes for optional
  ones that still run.
- "All required checks passed" is there only when GitHub's own merge status proves it, as a required
  check that hasn't started isn't always in the list.
- Bifrost doesn't read the rules of the target branch. "Needs approval" is there while GitHub asks
  for a review, with who has approved and who was asked under it. It never says how many more it
  takes, as GitHub doesn't say whether it's a number or a certain person that's missing. When no
  review is required there's no line about it.
- "Checking for conflicts…" is GitHub still working it out, and "Conflict status unavailable" means
  it couldn't be read. Being behind the target only shows once GitHub says it's in the way.
- "Blocked on GitHub" is there when GitHub blocks the merge and nothing in the list can be the
  reason, as GitHub doesn't give one.
- The reviewers are under it, with the commit somebody looked at when there have been others since.

The description comes before what there is to do when the pull request is somebody else's, with only
its first paragraph until you ask for more, and after it when it's yours. Until it's been read it
says "Loading…" and has the room of three lines, so what there is to do hardly moves. A pull request
with more than 40 files has them by folder, with how far you are. A folder takes you to its first
file you haven't viewed, and when Hide Viewed or the filter leaves that out, all files show again.
When nothing about it can be loaded, the page only says that, with a button to try again, and
there's no Submit review.

Huginn's findings that are a point already, and that you can get to in the code, aren't listed
again under it.

## Conversations

What's been said comes last in Overview, with the number of conversations that are open and done.
A long page shows its top at once with the first few of them, and the rest follow right behind a few
at a time (`TalkFolds.drawn`). Going to one of them brings them all. They're in cards, the newest
first (`TalkCard`):

- **A review** says who, the verdict in its colour, when, and the summary. The conversations it
  started hang from it with a line, in the order they were written. A review that only commented,
  with no summary and nothing hanging from it, isn't there, as GitHub makes one of those for every
  answer.
- **A comment on the whole pull request** is a card of its own.
- **A conversation** is a card of its own when GitHub doesn't say which review it's of, or that one
  couldn't be read. Nothing hangs from something GitHub doesn't say it belongs to.

A conversation has its file and line, which take you there in Files, and says whether it's open or
resolved. Then come the last four lines of the code it's about, the first comment, and the replies
hanging from that. The code is the piece GitHub sends along with the conversation, so it's how it
was when the comment was written, and Bifrost never fetches anything for it. One on a whole file has
no code, and an outdated one says so beside its file. At the foot are Reply and Resolve, and your
own comments have Edit and Delete (see "Writing").

- Open shows what isn't resolved, and "2 done" under a review says how many more there are. All
  shows those too, each on one line that opens.
- A click on the head of a conversation folds it, and a click on a line folds what hangs from it.
  One you're answering or have ticked stays open, also when somebody resolves it meanwhile.
- The summary of a bot is one line that opens when it's longer than four lines.
- J and K go to the next and the previous conversation, in the order they're on the screen. M goes
  to the next one that's still open, through the files (see "Files").
- A point or a line of the panel that leads to one unfolds whatever it's under.
- When Huginn has a question about a conversation or a comment on the whole pull request, its
  card has the question under what's been said, and you answer it there (see "Answering Huginn").
  A reply or a ticket edit it has ready is in the same place (see "A reply that's ready"). That card
  stays open until it's done with, also when it's resolved or its review is folded.

A point that leads to a conversation doesn't take it out of the list, so a review always has all of
its conversations. What you've written and not sent is above them under "Your draft". Texts are
shown as they were typed, without the comments a template hides in them.

## Open, draft, merged or closed

A pull request has the shape and the colour it has on GitHub: green for open, grey for a draft,
purple for merged and red for closed. Beside the author in Overview it's a badge with the word
(`PRBadge`). In the list it's only the icon, with the word in the tooltip. Rows in Waiting have
none, and a row that starts with a step has no room for one, so a draft there says "Draft". The
table has the icon at every title.

## A draft pull request

On your own draft there's Ready for review under what there is to do, which asks people to look, so
it says who before you click: the people and teams GitHub has as reviewers. GitHub also asks the
code owners at that moment and doesn't say beforehand who they are, so the line only says that they
may be asked. One click does it. There's no way back to a draft from here, but there is on GitHub.

Who's asked is read when you open the draft and after each look at GitHub. If that fails, it says so
with Try again, and there's no button, as you wouldn't know who you're asking. The names stay up
when a click fails, with the reason under them. Check again only ever looks. What happens after the
click is in `docs/behaviour/reviews.md`, "Small changes of your own".

## Updating the branch

When your own pull request is behind its target and GitHub lets you update it, there's an Update
branch button under the merge requirements in Overview, and the same in the Review menu. Without the
button Overview only says why when it also says that the branch is behind, as there's nothing to
miss otherwise. The menu item is always there, and when it can't act it has the reason in it, such
as "Update Branch (conflicts with main)".

Both open one sheet, which reads the pull request again and says what an update does before you can
click it: a merge commit with the latest of the target goes to your branch, on top of which commit
and from which account. It may dismiss approvals, with the names of who has approved, and the checks
may run again. Under that are the
commits that come in, the newest 50 at most. When GitHub can't give those it says so, and you can
still go on.

What you click on is what the sheet showed. It never changes under your pointer: when somebody
pushes or the target changes meanwhile, the click sends nothing, the sheet says who it was and then
shows how it is now, and that takes a click of its own.

Afterwards the sheet says that it's updated and who still approves of it, which it looks up again
with the next poll as GitHub can take an approval away a moment later. A link opens GitHub's own
page with what came in. When it isn't sure whether the update worked, the button is Check again,
which only looks and has no way to send anything (`docs/behaviour/reviews.md`, "Updating a branch").
You can close the sheet at any time. An update that's on its way goes on, and Overview says how it
went. Until the page has read the updated branch, there's no button and nothing about merging, as
both would be from before the update. "Updated with main." goes once there are other commits on the
branch or its target.

`UpdateModel` decides what the sheet, Overview and the menu say, and `UpdateSheet` draws it.

## Sheets

Submit, Update branch, Merge, Push, Apply all and the list of keys are sheets over the window. They
take the room the window has and follow it when you make it smaller, so their buttons never end up
outside it (`SheetRoom`).

## Merging

When merging is what's next for a pull request of yours, "Ready to merge" in Overview has the button
Merge…, and so does the bar at the top right, unless you've written something that isn't sent, as
Submit has that place then. The menu of its row in the list has Merge… too, and so does its row in
the Reviews panel, which brings the window up for it. Each opens the same sheet, and none of them
merges by itself.

The sheet reads the pull request again and says what a merge does before you can click it: the
method, the branch with its newest commit and how many there are, who approved it, how many
conversations are open, and the title and the description of the commit. When the checks started
before the target changed it says that as well.

It starts with the method GitHub would give you, which is the one you used last in that repository,
and with more than one allowed you can choose another. Only the ones that the repository allows and
the rules of the target branch leave are there: a ruleset can ask for certain methods, and a linear
history takes no merge commit. When one's left it's just its name, and when none is, it can't be
merged from here.

You can edit the title and the description before you merge. They start as what GitHub would use
itself for that method, by the settings of the repository, and the "(#123)" of a squash is in the
title, as GitHub adds nothing to one it's given. Each method keeps its own words until it's merged
or you close the window, so closing the sheet loses nothing. When the sheet reads the pull request
again, what you've typed stays and a text you haven't touched is the new one from GitHub. Only a
part you've changed is sent, so the rest stays GitHub's own default. A merge needs a title, and an
empty description gives a commit without one. A text that GitHub didn't give is left out, and a
rebase has none as it makes no commit of its own.

The click goes through `MergeFlow` (`docs/behaviour/reviews.md`, "Merging"), so the row must still
offer the same merge and GitHub is read once more right before it. When there's a new commit, or it
isn't ready any more, nothing is sent, the sheet says so and then shows how it is now, and that
takes a click of its own.

With a merge queue on the target the button is Open on GitHub, as a merge would only join the queue.
It's the same when GitHub didn't say whether there's one, and in the trial and Inside builds, which
don't merge. When the page doesn't know about the queue yet the button is Merge…, and the sheet
finds out.

- After a merge the sheet closes, Overview says "Merged" and into which branch, and the row leaves
  the list right away. Next pull request, or ], opens the one that came after it.
- When GitHub refuses, the sheet has its reason and you can click again. Nothing is sent again by
  itself.
- When no answer came it says "Merge not confirmed.", and the button is Check again, which only
  looks and has no way to send anything. Once Bifrost knows, it's merged or you can merge again,
  and that it isn't merged only counts after half a minute, as GitHub can still be at it.
- You can close the sheet at any time. A merge that's on its way goes on, and Overview says how it
  went. When it didn't go and the pull request isn't ready to merge any more, "Not merged" comes
  first there, with the reason, until you go to another pull request.

No key merges. Return only makes a new line in the description, Cmd+Return does nothing on the
sheet, and Esc closes it.

`MergeModel` decides what the sheet says, `MergeSheet` draws it and `CommitField` is the box of the
title and the description. `ReviewPage+Merge.swift` has
what the page and the list say. `MergeModelTests` covers them from the window.

## Checks

The checks of the newest commit, with that commit's ID: the failed ones first, with the ones that
have to pass above those that don't, then what's still running. The ones that passed are one line
with their number, which opens to show them, and skipped ones come last. A fix Huginn has for the
failed ones is right under them.

The title goes by the same rule as the mark in the list, so with one failed check it's "1 check
failed" while others still run. When only GitHub's test merge failed it's "Checks failed", without a
number. When GitHub's answer is still about an older commit it's "Checks running", without the old
ones. "No checks" is only there when GitHub says so, and when it couldn't get them the title is what
the list last knew, or "Check status unavailable" when that doesn't help.

**Why a check failed** is under each failed job of GitHub Actions: the step, the reason and the part
of its log that says so. The first three are open, and another one is read once you open it. One
that's open stays open, also when the checks above it change. A check
of another service has no log that Bifrost can read, so it only has View, which opens its page.

- The reason comes from rules for what the usual tools print (`FailureRule`): Vitest, Jest, Swift
  Testing, XCTest, pytest, Go, Rust, Node's own runner, Playwright, tsc, swiftc, Biome, ESLint and
  the workflow itself. Nothing is guessed. Without a line that a rule knows it says "No clear reason
  found" and shows the end of the log, and a bare "Error: ..." isn't one, as a test that passed can
  print that too. A test that failed and passed when the job ran it again isn't the reason either.
  Bifrost knows that for XCTest, Go and Playwright, as their logs name each test in full.
- The file is only named when it's surely that one: a path that fits two files of the repository, or
  one outside it, names none. Which files there are comes from the clone, so when that's still being
  copied the log is read once more after that. Show in Files goes to the line, and it's there when
  the pull request changes the file. When Hide Viewed or the filter leaves that file out, all files
  show again. pytest names a failed test without its line, so that comes from
  the trace under the test's own heading, and without one there's only the file. A workflow can test
  the merge with the target rather than the branch, and then the line can be a few off.
- Only the log of the failed step is read (`OpenPRReader.log`), and it goes through the token mask
  (`docs/behaviour/panels.md`) before anything else looks at it. The heading of the log says how
  many secrets that hid. The ones GitHub hid already are `***` in it and don't count.
- Show more adds 20 lines on both sides, and Copy takes the lines that are up. Very long lines
  are cut on the screen and whole in the copy.
- The logs are only in memory, and they go with the pull request or the window. GitHub keeps one for
  90 days as a rule, and after that it's "The log is no longer on GitHub".

**Re-run failed** is beside the title when a job of GitHub Actions failed, on anybody's pull
request. A line under it says which workflows a press starts, and that the jobs which depend on the
failed ones go again too. It's off until those names are there, while the answer on the screen is
old, and while other jobs of the same workflows still run, as GitHub doesn't start those yet. GitHub
can take a moment to close a workflow after its last job, so when every check is done and one is
still open, Bifrost reads it up to four more times while Checks is showing, with a longer wait
before each, and then leaves it. After the press each workflow has a line with its own result until
its new jobs are in the list. The rules of the write are in `reviews.md`, "Re-running failed
checks", and `RerunModel` decides what's shown.

**Fix with Huginn** is beside it on your own pull requests, and starts one round on the failed jobs,
also with "Fix failed checks automatically" off. What it makes is a fix that waits for you, right
under the failed checks. Why it's off is under the title: a fork, more checks than Bifrost can read,
conflicts, changes in Huginn's copy that aren't on GitHub, Huginn at work, checks that
still run, a fix or a question that's waiting, or a commit that has had its two fixes. While the
round waits or runs that line says "Queued" or "Fixing failed checks…". It isn't there in a version
that only reads, or without Huginn's program. A press goes on when you open another pull request,
and when nothing came of it the reason is there when you're back, until there's a new commit or you
press again. The rules are in `reviews.md`, "CI", and `AgentFix` is the button.

**When CI keeps failing** on a pull request of yours, one line under the failed checks says that
Huginn could try to fix it, with the way to "Fix failed checks automatically" in Settings. It never
turns that on. It's only there while the setting is off, and once the same GitHub Actions job has
failed on three commits in a row: one failure is normal, and so is a fix that doesn't work the first
time. "Don't show again" is for all pull requests and stays (`ReviewChoices`).

- A job that doesn't have to pass only counts when no check of the pull request has to. A job that's
  still running, that was cancelled, or that GitHub doesn't say this of never counts.
- It's not there for a fork, a pull request with conflicts or an ignored repository, as Bifrost
  wouldn't fix those with the setting on either, nor while a fix for the checks waits already.
- Bifrost keeps nothing about the checks of earlier commits while the setting is off, so the window
  asks GitHub for the last ten commits, once for each failure (`CommitChecksQuery`). When that
  doesn't work there's no line. After a force-push GitHub only has the new commits, so the count
  starts again.

## Files

The list at the left and the code have the same files in the same order: the source, then the
tests, the docs, and what a tool wrote. Files that are no longer changed come last. By path is a
choice, and those last two stay at the end then too.

Each folder in the list has a heading that folds it. With more than 40 files only the folder you're
in is open, and every heading says how many of its files are left. A filter looks in all of them.
Beside the name of a file there's an icon when it has an open conversation, a finding of Huginn's
or a comment in your draft, and then how many lines it adds and takes away.

**A file is in one state,** the same in the list and in its header, and never in two: "Not viewed"
with an empty ring, "Viewed" with a filled tick, or "Updated since viewed" with a ring that's half
full. In a narrow window the last one says "Updated". A click on it marks the file or takes the mark
away. When you take the mark off a file that was updated, it's "Updated since viewed" again, for as
long as the window is open. The tip says why: the file changed, it may have changed and that
couldn't be told apart from the target's changes, or only the target, the path it was moved from or
the mode is another one.

**What's left to view.** The bar says how many files you haven't viewed, and how many of those are
generated. That number is about everything in the comparison, so the filter and Hide Viewed never
change it, and the bar says separately how many files it shows then, with Show all.

There are two such numbers once you've reviewed the pull request: since your review, and in all
changes, where a file you skipped last time still counts. `FilesPage.left` has both, whichever
comparison is up, and `leftLines` has them as texts, such as "9 files remaining since your review".
Every page that says what's left takes it from there. The one that isn't up is read behind the
other, once for each version, and it isn't shown until it's known. Overview asks for them with
`loadSoon`, half a second after you've stopped on a pull request. `leftNow` is the one of the
comparison you're reading, which is what the bar, the end of the files, Overview and the sheet show,
and `leftTip` has both.

- V marks the file you're in and goes to the next one you haven't viewed, from the top again after
  the last. The generated ones come once the rest is done. Shift+V marks it, or takes the mark
  away, and stays. The state in a file's header, the ring in the list and the list's menu do the
  same for any file, and the menus mark a whole folder, or everything a filter shows. None of those
  moves the code you're reading. Cmd+Z takes back the last one.
- A file that couldn't be loaded can't be marked, and neither can one that Git was too slow for
  until it has loaded. V and Shift+V don't mark one that still says Loading either, as nobody has
  seen its lines. V goes on to the next one.
- A mark is for the two versions of the file you looked at, the pull request's and the target's,
  with its mode and the path it was moved from. It holds through a push or a rebase that leaves them
  alone. When it doesn't hold any more, View update in the file's header and in the list's menu
  shows only what's different since then, and View all brings the rest back. It isn't there when
  the contents are still what you viewed, or when that's all you see already. When the version you
  viewed can't be read any more, the header says "Full diff" and you get the whole file. Going to a
  new line leaves it on, and going to an old one brings all of the file back, as that has other
  lines on the left.
- A viewed file folds, and so do generated files, files that are no longer changed, and files with
  more than 1,500 changed lines. When a pull request has only generated files they start open.
- With Hide Viewed on, a file you've marked without going on stays until you go somewhere else.
- The marks are saved with the rest of your review (`docs/behaviour/reviews.md`).

**What's still open.** M goes to the next conversation or finding that is, and Shift+M to the one
before, from Overview and Checks too. They go through the files in the order of the list, line by
line, and start again after the last one (`ReviewWalk`). The caret lands on the line, so R answers a
conversation straight away, and a finding is opened. When you've moved the caret yourself, they go
on from there. The bar says how many there are, beside the files that are left to view, and a click
there does what M does. With none left it isn't there. When the bar has too little room for both,
"9 of 11 files remaining" is only "9 of 11 files".

- A conversation you've ticked or finished a reply to is done until you submit, and so is a finding
  you've added to your draft or dismissed. They pass those.
- What the code doesn't have comes last, in Overview: an outdated conversation, one on a whole file,
  and anything in a file that a filter, Hide Viewed or Since your review leaves out. An old line
  isn't there since your review either, as the left side is what you reviewed then. A conversation
  that Huginn has a question, a reply or a ticket edit for comes there too, as you deal with that
  on its card.
- They only move you, so they never mark a file as viewed.
- The number at the tab of the panel can be another one, as that counts what's been said on the
  whole pull request too.

**All changes, or since your review.** A pull request you've reviewed before opens with what's new
since then, and the menu in the bar or S switches. The menu says for each what's left in it, and
with enough room the bar has the two versions beside the name. Files nobody has touched since are
one line at the end of the list, "Unchanged", which opens all changes. When the version you reviewed
is gone or can't be compared, you get all changes with a line that says so. The choice is only off
when it's gone, and only until you've reviewed the pull request again. Otherwise S tries it once
more.
When nothing was pushed the page says that instead of showing an empty list, and if the target of
the pull request changed it says that too, with a button that opens all changes at the first file
you haven't viewed.

**A push while you read** moves nothing. A line over the code says "New commit 7c0e2d5" with View
latest commit, and the comparison you have stays up until you press it, also when you switch
between all changes and what's new. When the pull request got another target, the line says "Target
changed from basket to main." and Review changes opens all changes at the first file you haven't
viewed. You stay at the line you were at, or go to the next file when the push took
yours out.

Another comparison never leaves you with an empty page: the one before stays up until the new one
is there, and if it doesn't come, a line says so and why, with Try again. What was pushed meanwhile
stays there to read under it. A file that's the same in both stays folded or open as you left it,
and you stay in the file you were in. When you were on your way to a line of such a file, you still
get there.

**Find** looks in the whole comparison, also in files that haven't loaded and in deleted lines. It
takes the place of the bar, so the code doesn't move. It starts at the file you're in, goes round
and round, and opens a folded file or a gap when a match is in there. It only goes to files that
show. When the only matches are in files that a filter or Hide Viewed leaves out, it says "No
matches in the files shown". Next to the matches it says so when some files couldn't be searched
completely. When it couldn't search at all, Return tries again.

A change that no line shows is in the file's header, such as "Now executable". Option+Down stops at
a file whose changes aren't known yet, so it never passes one by.

The marked row in both lists is one you can see: they scroll when you go to another file or pull
request, and never because of a new list.

Copy takes the lines as they are in the files. When your selection goes over a file that's still
loading, that one is a line of its own in the copy, "src/app.ts: not loaded".

Side by side, the order and the code size are remembered on this Mac.

How the code is drawn, and what stays where it is while you read, is in
[the code of a review](review-code.md).

## One commit at a time

With new commits since your review, the bar has two arrows that go one commit back or forward, and
so do { and }, the keys of the pull requests with Shift. From the whole comparison, forward is the
oldest. An arrow that leads nowhere isn't there, and the other one keeps its place. The bar then
says which one it is, "2 of 3", with its title, and the line under it has the commit, the author and
the time. All, Esc or a click on Files brings the whole comparison back, just as you left it.

A commit is compared with the one before it. A merge is compared with the branch as it was, so it
shows everything it brought in. J, K and U work as in Files, and the list of files is away.

It's only for reading. A line in one commit can be somewhere else in the pull request, or not in it
any more, so a comment from here could end up at the wrong place. Comments, notes, viewed marks and
Explain stay with the whole comparison, and their keys say so with a button to the same file there.
Submit works as always, and what you've seen of a single commit never counts for an approval.
`CommitSteps.swift` has the rules. It keeps the last three commits you opened. A commit, a fix and a
merge each take the place of the files, so opening one closes the one before.

## Writing

A comment, a suggestion and a reply all have the same kind of box, right under the line they're
about, and what was said on GitHub stands there as well. Under every box it says who'll see it. All
of it goes from edge to edge and starts where the code does, and the stripe at the left says what it
is: a conversation, something of yours, or something of Huginn's. The lines you're writing about
have a tint of their own.

You open one with the + beside a line, by dragging over line numbers, with Comment in the menu of
what you've selected, or with C for the line or the selection you're on. R answers the conversation
on that line, and each conversation has a Reply button. When the caret is out of sight, C and R only
take you back to it, so you never comment on a line you can't see. Pressing it on a line where you
have an unfinished comment opens that one again.

**What you type is never gone.** Each letter goes straight into the draft of the pull request
(`docs/behaviour/reviews.md`, "Your draft"), and the box itself keeps nothing. So it doesn't matter
what closes it: another file or pull request, a push, a layout, the window or Bifrost itself.

- Add to draft, or Cmd+Return, finishes it, and it goes with your next submission. Until then it
  says "Unfinished" and is never sent. Opening a finished one doesn't change that as long as the
  text is the same.
- Close or Esc closes the box and keeps the text. Only a box with nothing in it goes away.
- One that's in your draft already has Save and Cancel instead when you edit it. Cancel or Esc puts
  the text back as it was, and Cmd+Z in the code brings your change back.
- Delete takes it out of the draft, and Cmd+Z in the code brings it back. A reply can't come back
  while another one of yours to that conversation is being sent, so Cmd+Z does it after that.
- When you empty one that's in your draft and go to another pull request, or close the window, it
  has its old text again, as Cmd+Z doesn't go along.
- While something is being sent its box shows the text and takes no more of it. What you'd type then
  wouldn't be kept.
- The Mac doesn't correct what you type in any of these boxes, nor in the message of a commit, as it
  would change names and code.
- Suggest a change puts the lines in the box as a suggestion for you to change. GitHub has no
  suggestions for old lines, so it isn't there for those.
- A comment that's part of a submission that isn't done yet stays as it was sent, without Edit or
  Delete.
- When Bifrost can't keep what you'd type, no box opens and it says why. When a save fails, a line
  over the code says so for as long as it's true.

**Where GitHub takes a comment.** Only on changed lines and the few around them, in one block, and
not on a pull request that's merged or closed. Anywhere else the reason stands under the line
instead of a box. Old lines in Since your review, or in a file that shows what's new since you
viewed it, belong to a comparison GitHub doesn't have, so it says how to get to one it does.

**Conversations.** One stands under its line, and one on a whole file under the file's header. A
resolved one is a single line until you open it. An outdated one has no line any more and is only in
Overview. While you still read an older version after a push, they stay where they were in it, and a
new one stands under the header. The same goes for old lines when the left side isn't the pull
request's own.

- Resolve is only a tick in your draft, and happens when you submit. Bifrost keeps the time of the
  newest comment you had in front of you, so a question that comes in later is shown to you first.
  That's why a conversation you've answered or ticked is always shown whole, in Overview too.
- When a conversation is deleted on GitHub, your reply to it is under "Your draft" in Overview, to
  copy or delete. A tick on it goes, as there's nothing left to resolve.

**After a push** your comments stay on the version you wrote them on. Once you look at the new one,
a line over the code says how many that is, and Move draft moves all whose lines are exactly the
same. The others stand under the file's header with the lines they were about, and Move to current
line puts one where your caret is. Overview lists every comment, also when its file isn't in the
pull request any more.

**Submitting.** The button in the bar opens the sheet (`docs/behaviour/reviews.md`, "A submission").
It says how much isn't sent yet, also after you've closed the sheet while a submission was waiting,
because closing it takes that click back. The sheet always goes by the comparison that's on the
screen, so when that one changes, a choice to approve goes with it. When the comparison isn't loaded
yet, you go to Files and the sheet comes once it is, unless you've gone to another view or begun
to type by then. When it or the conversations can't be read,
you're where it says why instead. Until Bifrost knows which GitHub account is yours, the button is
there but off, and its tip and the menu item say so. On your own pull request it's only there once
you've written something. The summary's box in Overview closes when the sheet opens, as the sheet
has that text from then on.

The sheet has two sides. What goes to GitHub is at the left, under the account it goes from: the
decision, your summary, and a row for each comment, reply, tick and fix, with where it's put. A
suggestion is drawn as the change it makes, unless there's more in the text than that, which then
stays as you typed it. The cross at a row takes it out of the draft. What stays in Bifrost is at the
right: what you haven't finished, with Continue to go on with it, your notes, and Huginn's
findings. So everything you wrote is on one of the two, and nothing's left out without a word. The
repository, the commit and the branches are in the head.

- **What you can't choose says why, right under it.** When Approve is off there's a line such as
  "Checks must pass before approval, integration-tests failed", with a button to where you see to
  it. A new commit comes first, then the checks, then changes you haven't had on the screen. It
  only says early what the approval checks again when it goes, and what isn't known counts as no.
- **When the button is off, the foot says why**, in front of what's left: "Choose Comment, Approve
  or Request changes.", "Request changes needs a summary." or "Preparing the fixes…". The button
  goes by those same words (`SubmitModel.whyNot`), so it can't be grey without them. When the fixes
  couldn't be prepared just now, there's a Try again beside the reason.
- **The foot says what's left**, such as "9 files remaining since your review" and "1 unedited
  comment from Huginn", which counts the summary too. When there are two comparisons it names the
  one you're looking at. Neither stops you.
- The sheet can stay open for another submission. It knows the review it has just sent, so that one
  doesn't hold the next as somebody's new review would.
- On your own pull request there's no decision, so it's Submit comments and that's chosen for you.
  In Bifrost Trial it's the same with somebody else's, as only comments go from there.
- When a fix of yours goes along, there's a ticked "Request review from" for everybody whose latest
  decision asks for changes or was dismissed, and you can untick each of them. That's kept for as
  long as the draft is there, until Bifrost quits. You, bots and people GitHub already has as asked
  aren't in it. It comes from the conversations that are loaded, so when those aren't all there,
  this part isn't either. It goes last, once all the rest is there.
- Opened with Request review…, the sheet has that part without a fix too, only without whoever has
  been asked about this commit already. With nothing else to send, the button is Request review.
  Otherwise your whole draft goes along, as it always does. It's about the newest commit, so when
  Files is still at an older one, that's compared first. Whoever you untick stays that way until you
  close it.
- Once you've clicked, the rows are what was frozen then, each with what became of it: Sending,
  Sent, Refused, Only you can see it, or Not confirmed.

`SubmitModel` decides what the sheet offers and `SubmitSheet` draws it. The words are in
`SheetText`, and `SheetParts` has what all the sheets and pages here are made of.

## What's been written

A description, a comment, a reply, a finding, a note and an explanation are Markdown, and that's
how they're drawn (`Prose`). A draft is too, as soon as you're not typing in it. Apple's parser
reads the text (`ProseMarkdown`), and the Mac's own text view draws it (`ProseArea`), so it's one
text you can select and copy, or one before a fold, one in it and one after it. Only the look is
made there: what you quote and edit, what Huginn gets and what's sent is the text as it was typed.

It has headings, lists in lists, check boxes, quotes, code, tables, links and lines. A heading is
never larger than the title of the pull request, and a check box is a sign that can't be clicked.
The cells of a table wrap. When its columns still don't fit, the text scrolls sideways and its
paragraphs stay as wide as what you see. Scrolling down always goes to the page around it.

HTML is drawn too, as bots write a lot of it. `HTMLToken` finds the tags, and `ProseReader` gives
them the same looks as Markdown has:

- Bold, italics, struck through, code, keys, line breaks, paragraphs, headings, lists, quotes,
  lines, tables and links do what you'd expect. What's in `<sub>` and `<sup>` is plain text.
- `<details>` is a fold: a box with its summary, which opens on a click and starts closed.
- `<script>`, `<style>`, `<iframe>`, `<object>`, `<embed>`, `<svg>`, `<math>`, `<template>` and the
  parts of a form go, with everything in them.
- Any other tag of HTML goes and its words stay.
- What only looks like a tag stays as it was typed, such as `a < b`, `List<String>` or
  `<your-name>`, and so does an `<input>` somebody writes about. HTML in a block of code or between
  backticks is code.
- A tag that's never closed does nothing, so it can't hide or change what comes after it. Tags that
  close in the wrong order each still end at their own end.

**It can come from anybody,** so nothing in it does anything by itself:

- Nothing is loaded. A picture is its description with a link.
- Only links to http and https open, on a click, and the tip has the real address (`ProseLink`). Any
  other address stands behind the link as text, and so does one with a name in front of its host,
  such as `https://github.com@other.example`. When the words of a link are an address with another
  host than the one it opens, the real one stands behind them. A hard press on a link shows no
  preview, as that would load the page.
- Nothing in a tag counts but where a link or a picture goes, the words for a picture and the number
  a list starts at. A link in HTML goes through the same checks as any other.
- The comments of HTML, and what goes with a script, stay hidden in what's on GitHub. In your own
  words and Huginn's they show, so you never send something you can't see.
- No word goes missing. `ProseMarkdown` compares what was typed with what's drawn and with what it
  took out on purpose, and when a letter isn't there, such as a cell that a table has no column for,
  the whole text shows as it was typed. So does one that can't be read. Where a link goes isn't part
  of that.
- Nothing takes long to draw. A table shows as it was typed when it has more than 30 columns, or
  when all tables of the text have more than 3,000 cells together, as a few letters can ask for a
  million of them. One in HTML is a line for each row then. A text with more than 50 quotes or lists
  in each other shows as it was typed too, and what's in more than 100 folds, or more than 5 in each
  other, shows without the fold.

A text of more than 8,000 characters shows its start with Show all under it, as reading and laying
out all of it would hold up the window. A folded one shows its first few lines, and never a part of
a table or of a block of code.

This is only about the review window. The older panels show everything from GitHub as plain text.

## Changing what you've sent

Your own comments in a conversation have Edit and Delete, in Files and in Overview, where GitHub
says you may. They're for comments in conversations only, not for a comment on the whole pull
request or the text of a review. What happens after the click is
in `docs/behaviour/reviews.md`, "Small changes of your own".

- **Edit** opens a box with the comment's text as you wrote it. What you type is kept with every
  letter, beside your draft and not in it. Close and Esc keep it, and the conversation then shows it
  as "Your change, not sent" and stays whole. A change that's back to the old words is no change.
- **Update comment** sends it right away, so it has its own click and Command-Return doesn't do it.
  The conversation is read again before the box goes, and what you typed meanwhile stays. When that
  read fails, the box says "Sending…" until one works, as the old words would be up otherwise.
- When the comment has changed on GitHub since you started, both are there: what it says now, and
  yours. Nothing goes until you click Replace with yours, which only replaces the words you see.
- When it was deleted on GitHub, your words are under "Your draft" in Overview, to copy or discard.
- **Delete** asks once, with the comment's words in the question, as it can't be undone. Return is
  Cancel there. If the comment says something else by now, nothing goes.
- Discard change throws your words away, and Command-Z brings them back.

There are no keys for these, just as there's none for anything else that's on GitHub at once.

## Huginn's findings

When Huginn has reviewed the pull request, what it found stands under the lines it's about and in
Overview. Its colour and icon say that it's Huginn's, and it says that only you can see it, once
for all of them in Overview, so it's never taken for a comment on GitHub. In the code it's one line
until you open it, or come to it with View in Overview. The purple line at its left goes on up
beside the lines it's about, and those have purple behind their numbers. What was added and removed
looks as it always does. Side by side the line is on the side the finding is about. When you take
the finding away, all of that goes. `ReviewFindings` is the model and `FindingViews.swift` draws
them, with the rules in `ReviewFindings+Rules.swift` and `RuleViews.swift`.

- In Overview each one is a box of its own with its title and how bad it is, the file and line, the
  text, and one row of buttons. One without a title has the file and line as its title. What you've
  dealt with is a quieter box without the purple: the dismissed ones there, and everything under
  Your draft.
- What Huginn suggests and why is in the strip (see "Huginn's work"), or over the boxes while
  the strip is about something newer. It's only there to read: it never picks anything in the sheet.
- Huginn's summary is the first box until you add it to your draft, and its note to you is the
  next.
- **Add to draft** makes a comment in your draft with Huginn's words, and moves it up to Your
  draft. It's a comment like any other from then on: you edit it, delete it or send it. When you
  delete the comment, or take the click back with Cmd+Z in the code, the finding is back. Once it's
  sent, it isn't.
- Every comment in your draft has a label that says whose words it has: **Huginn**, **Huginn,
  edited** once you've changed them, or **You**. It's there in Overview, in the code and in the
  panel, and only you see it.
- **Edit** lets you change the words first. The box has Add to draft and Cancel. Your words are kept
  with the finding, so they're still there after a restart, and Cancel puts Huginn's back. When
  Huginn reviews again meanwhile, they stay with the review they were about.
- One about the whole pull request is only in Overview, and so is Huginn's summary. They have the
  same buttons. GitHub has one text for the whole pull request, the summary of the review, so
  everything you add goes in there, one after the other, and Your draft has it as one comment,
  "About the whole pull request". The sheet has the same text.
- One on lines that aren't in the diff goes into the summary too, as GitHub doesn't take a comment
  there. Its text starts with the file and the line then, the line being the one Huginn saw.
- Cmd+Z takes one of those out again without touching what you've typed since. It only does that
  while the text is a paragraph of its own, as it was put in, and the only one with those words.
  Once you've written on in it, it's yours, so Cmd+Z leaves it alone. Delete that comment, clear the
  summary in the sheet, type something else over all of it or delete the draft, and all of them are
  back.
- **Dismiss** takes a finding away. Cmd+Z in the code brings it back, and so does Bring back in
  Overview, where the dismissed ones are folded behind their number. In the code one line stays in
  its place, with a field for the reason and Bring back. It never takes the keyboard, and it goes
  with the next thing you do: you move the caret, go somewhere else, open or dismiss another one,
  write something or mark a file as viewed. Words you've typed in the field keep it there until you
  use them or press Esc.
- **Add rule**, or Return in that field, makes a rule of what you typed, word for word, for every
  later review in this repository (see "Rules" in [Review rounds](reviews.md#review-rounds)). The
  line says so then, and View rules goes to them. Bring back on that finding takes the rule away
  again. A repository has 30 rules at most, and then Add rule is off.
- A bug that a rule covers is there as always, with **Matches rule** and the rule under its text.
  Anything smaller starts with the dismissed ones, after your own and marked **By rule**. Bring back
  leaves that rule as it is. Neither is a stop for M.
- The rules of the repository are in Overview under the findings, folded behind their number, and
  there's nothing there without one. Each has the finding it came from and the number of its pull
  request, with Edit and Delete. Cmd+Z in the code takes any of it back.
- Nothing gets to GitHub in any other way. When you submit, the sheet says how many comments still
  have Huginn's words unedited, also when they're from an earlier review.
- After a push Bifrost looks for the lines of each finding, by the same rule as for your comments:
  only lines that read exactly the same take it along. It does that by itself, as nothing about a
  finding is public. One whose lines are different stands under the file's header with "Outdated"
  and the lines it was about. If you add that one to your review, it's a comment you still have to
  place.

Only the last review shows. Without Huginn none of this is there, and everything else in the
window works the same.

## Huginn's work

One button in the bar and a strip under the title in Overview say what Huginn is up to on the
pull request that's open, and start, stop and open its work. Both draw the same `AgentWork`, and
every word is in `AgentText`.

| | The strip | The button in the bar |
|---|---|---|
| Not asked yet | Huginn review | Review with Huginn |
| Waiting | Waiting for a review slot, with how many are running | Queued |
| Reviewing | Reviewing, with the time since the round began | Reviewing, 3m |
| Asking you something | Question | Question |
| Updating | Updating findings, with the time as well | Updating, 1m |
| Done | Suggests: Request changes, with how many findings are left | 3 findings, or Reviewed |
| After a push | New commits since last review | Review again |
| Failed | Review failed, with the reason | Try again |
| Yours, with comments | 2 comments, with who wrote them and when | Address 2 comments |
| Yours, being worked on | Addressing 2 comments, Resolving conflicts or Fixing checks | Addressing, 1m |
| Yours, with a question | 1 question, with two lines of it at most | Question |
| Yours, with fixes | 2 fixes ready | 2 fixes ready |
| Yours, with a reply | Reply ready | Reply ready |
| Yours, with a ticket edit | Ticket edit ready | Ticket edit ready |
| Yours, with several of these | 1 fix and 2 replies ready | 3 to review |
| Yours, with a conflict | Conflicts with main | Resolve conflicts |

- What's on offer comes from the menu of the row in the Reviews panel (`ReviewsMenu`), and the
  commands do too, so the two places never differ. A click only does what's on offer at that moment.
- A click on the button does the first thing of the strip. Where its label says how it stands and
  not what you'd do, such as "Queued", it opens the menu. It never stops anything by itself.
- The menu beside it is the same list every time, so you know where to look, and what there's
  nothing to do for is grey. On your own it's Address comments and Resolve conflicts, on somebody
  else's Review with Huginn or Review again, and then Open session and Stop session. Cancel is in
  the place of Stop session while Huginn hasn't started. What's ready for you isn't in it, as the
  button goes to the first of it and the strip has a button for each kind. Something that's only on
  offer now and then, such as Try again, gets a line of its own when the strip doesn't have it. With
  nothing in it that acts there's no arrow, and none of it has a key.
- **Open session** is there whenever there's a session to open, and opens it here (see "The
  session"). Answer goes to the question (see "Answering Huginn"). Show in Event log is in the
  menu at the ··· of the bar. It opens the log in the main window, and it's there while something
  that went wrong hasn't worked since.
- When the checks of somebody else's pull request failed Huginn can't review it, so the button is
  off and says why. It's the same with one you've reviewed already, until somebody asks for a review
  again.
- When the review waits for you to trust the repository, the strip has **Trust**, which brings up
  the Reviews panel in the main window, where the question is. With no main window it says where to
  look.
- A session that waits for you after its round comes before anything else, so the strip says
  Question then, with what went wrong under it if anything did.
- "2 comments" are the ones that wait for you to hand them over, as Address comments has them in the
  Reviews panel. One on the whole pull request, or the text of a review, stops counting once you've
  said something there yourself after it.
- The number of commits Huginn hasn't seen is only there when it's known, which is when you
  reviewed the same commit as Huginn. The files of a conflict are known once Huginn has
  resolved it.
- When Huginn's last round failed while it has a question or something ready for you, the strip
  says why as well.
- What the strip says isn't a point under it as well. A finding, a fix or a reply that belongs to a
  comment or to the failed checks stays there with it.
- In a tight bar the title of the pull request goes first, then its repository, then the button's
  words. A count or a time stays as long as it fits, and at the end it's only the icon and the menu.
- In Bifrost Inside and the trial build no agent starts. The buttons are there and off, and say so.
- With two or more things that can go together there's "Apply all (3)" as well (see "Apply all").

## Answering Huginn

What Huginn asks about your own pull request is answered in Overview, in the card of the
conversation or the comment it's about. A question about something without a card, such as the
checks or a comment that's gone, is right under the strip with a line that says what it's about.

- With choices there's a row for each, with "Suggested" on the one Huginn would pick, and a click
  on a row sends it at once. Under a choice is a line on what it means, when Huginn gave one.
  "Something else…" opens a box for your own answer, with Send and Cancel.
- A plain question has the box straight away.
- "Dismiss" leaves it to you, and the question goes.

Answer in the strip, in the bar's menu or beside a point goes to the first question that's still
open, unfolds its card, and gives the keyboard to the first choice or to the box. Tab goes round the
choices and the buttons whatever the Mac's own setting for that is, Return presses one, Esc lets go,
and ⌘↩ sends what's in the box. With the keyboard nowhere in particular, Tab goes to the question
too.

View on GitHub at the top of the card opens the comment in the browser. A reply, a ticket edit and
the page of a fix have it too, until they're done with.

While an answer is on its way the buttons are off, and after that the card says "Working..." until
Huginn is done or has given up. One that couldn't be sent says so, with everything you typed
still there. What's half typed is saved like the rest of your draft, so it's still there when you
come back to a pull request, open the window again or restart Bifrost. It belongs to that one
question: it goes when you send it, clear it or press Cancel, and when the question is gone. A later
question about the same comment starts with an empty box.

`ProposalsFlow` gives the cards (see [Huginn's proposals](reviews.md#huginns-proposals)).
`PageProposals` holds them for the whole page, `AgentCards` is one read of them by conversation, and
`ReviewQuestions` has what's behind a question. What Huginn asks
while it reviews somebody else's pull request is asked and answered in its session. A choice counts
as a question here and in the list, as there's nothing to look at yet, where the Reviews panel
counts it with the proposals.

## A reply that's ready

When Huginn thinks a comment on your own pull request needs an answer and no change, it writes
the reply and leaves the sending to you. It's in the card of its conversation, in the same box as a
question, and one whose comment is gone is right under the strip. The box says who it's for, that
Huginn wrote it, and has the reply as it'll look on GitHub. For a comment that isn't in a
conversation that's with the quote GitHub gets as well. A reply longer than 12 lines is folded, with
"Show all" under it.

- **Reply and resolve** posts it and resolves the conversation. Outside a conversation there's
  nothing to resolve, so it's **Post reply** there. The line over the buttons says what the click
  does, with the name of anybody who gets asked for another review because of it. Only the people
  it names are asked.
- **Revise…** opens a box for what should change, and Huginn writes it again. When the notes
  couldn't be sent it says so and they're still there. Notes you haven't sent are kept like an
  answer you haven't, so they're there after a restart too.
- **Discard** drops it. The conversation stays as it is.
- When it's out of date it has **Redo** in place of the first two, which takes along what you'd
  typed.

Once it's posted the box says so until you open another pull request, and the page is read again, so
the reply is where it belongs. One that couldn't be posted says why and keeps its buttons. When
somebody resolves the conversation on GitHub first, the box leaves it, and nothing counts the reply
any more. It's in one folded line in Overview then, "1 unused proposal", with a ticket edit or a
question that went the same way. **Bring back** makes a reply or a ticket edit count again, and its
own button is still the only thing that sends it. **Clear** drops it. A question only has Clear, as
nobody waits for the answer.

"Reply ready" is also what the list says. "Review reply" in the strip and "View reply" beside a
point go to the box, but the keyboard doesn't go to its first button by itself, as that one posts
something. Tab gets you there.

There's one Apply at a time for a pull request (`ReviewRounds.applyProposals`), so nothing is ever
posted twice. While one that you didn't start here is on its way, such as one that goes on after a
restart, the box says so and there's nothing to press. `ReviewQuestions` has what's behind it,
`HeldText` the words and `HeldViews.swift` draws it.

## A ticket edit

Sometimes the comment is right and the ticket is what has to change. Huginn's edit to it is in
the same box, with the same buttons. It says which ticket and which field, and has the new text with
what goes struck through and what comes in marked, and the reply that goes with it. A long text is
folded to the changes with a little around them, so one at the end isn't missed. One that's too
long to mark is only the new text, and says so.

**Apply and resolve** updates the ticket, posts the reply and resolves the conversation, and nothing
is posted when the ticket couldn't be updated. The rest depends on the ticket:

- While its text is being read, which can take minutes, the box says so and has no Apply yet.
- When it couldn't be read there's **Try again**. A text that's too long, or a board that takes no
  edits, says so and leaves only Discard.
- When somebody has changed the ticket since, **Redo** reads it again and puts the edit in the new
  text. What you'd typed stays in its box.
- When the edit may have been written and nobody can tell, the box asks you to look at the ticket.
  Its button is **Reply and resolve** then, or **Post reply** outside a conversation, as only the
  reply is left to send.

## Apply all

"Apply all (3)" in the strip opens a sheet with everything Huginn has ready on your pull request,
so you can look through it in one place and send what you agree with in one go. It isn't in Bifrost
Inside or the trial build.

On the left is the list. Each item says what it is ("Reply to user-b", "Edit PTF-0808", "Fix for
user-b") and where, with a tick that's on to begin with. On the right is everything there is to know
about the one you're at: why Huginn did it, the comment it answers with the code that's about,
the change as a diff with each of its files, the new text of a ticket, the reply as GitHub gets it,
and what a click does with it. A file with a long diff shows the start of it until you ask for all.

- **View** closes the sheet and goes to that item in Overview, with a line around it until you go
  somewhere else.
- **Apply (2)** sends what's ticked and nothing else, one after the other. The foot names who gets
  asked for another review because of it, and only they are.
- A fix can be for several conversations and one Apply answers all of those, so they're ticked
  together.
- What can't go with the others comes last, without a tick and with the reason in a few words, such
  as "Requires an answer" or "Out of date". "Requires a check" is one that only goes by itself, from
  its own card, as it may hold something private, or its conversation was reopened or has an answer
  of yours since.
- Everything in it is what the state says at that moment. When something about an item changes while
  the sheet is open it says "Changed" and loses its tick, one that's gone says "Removed", and one
  that has just come or was still loading has no tick yet. A tick is for the text you had in front
  of you, and that's compared once more when you click, so another one is never sent in its place.
- While it's applying, each item says how it's getting on. When all of it went the sheet closes.
  Otherwise it stays, with why one didn't go beside the ones that did, and you can tick that one
  again. When something stops it halfway, what hadn't gone yet stays as it was. Closing the sheet
  stops nothing, and the cards in Overview say how each one went.

**Edit** beside a reply opens it in a box, so you can change the words before it's posted. Save puts
yours in the place of Huginn's, in the proposal itself: the card in Overview shows them too and
its own button posts them. The label over the reply is **Huginn, edited** then, on the card as well,
and **Huginn** again once you save Huginn's own words. An item whose edit you haven't saved says
"Unsaved edit" and doesn't go. What you've typed is kept when you close the sheet or restart
Bifrost. A reply that an earlier Apply may have posted can't be edited, as the next one looks for it
on GitHub by its words. A fix has no Edit, as Bifrost writes that reply itself with the commit in
it.

Under the item is a box for Huginn, "Ask or change". It's the box of Revise on the card, so what
you type is there too and goes the same way: Huginn gets your notes with the proposal and makes a
new one. While it's at it the item says "Working" and has no tick, and you can go on with the
others. Once the new one is there it says "Changed" until you tick it. What you asked and what
Huginn said to it stay under the item, for as long as Bifrost has the pull request open in that
window. An item with a message you haven't sent says "Unsent message" and doesn't go either.

The list has the keyboard: ↑ and ↓ go through it, Space ticks, ⌘↩ applies and Esc closes the sheet.
In a text box ⌘↩ saves or sends what's in there and never applies anything.

`ApplyAllModel` has what the sheet shows and sends, and `ApplyAllSheet` draws it. What can go
together is `ProposalRules.applicableGroups`, and `ProposalsFlow.applyAll` sends it through the same
Apply as the cards (see "Applying a proposal" under
[The push and the writes](reviews.md#the-push-and-the-writes)). `ShownPatch` makes
the lines of the diff from the patch that's pushed.

## The session

Open session shows Huginn's session with the pull request, under the code. The button in its head
moves it to the side and back, and it stays where you put it for every pull request. The size you
drag it to is kept as well, one for each place. `SessionSplit` has the places and
`ReviewPage+Session.swift` what the buttons do.

- **It's the same chat as in the main window**, and one session has only one. So opening it here
  closes it there, and Open in main window, or opening it from there in any other way, takes it out
  of here. The connection goes along, so nothing of it is lost. Closing it leaves the session
  running, and closing the main window leaves this one open. It goes by itself when the session has
  ended. If you were typing in it, the keys do nothing until you stop for a second or click, as the
  rest of your sentence would otherwise run the window's shortcuts.
- While it's up the session counts as open, so Bifrost doesn't stop it however long it's idle. Its
  10 minutes start once you close it here or go to another pull request, and it's a day while the
  findings don't include what you've talked about (see "PR sessions" in
  `docs/behaviour/reviews.md`).
- It belongs to the pull request you opened it for. Another one has no session up until you open
  that, and coming back brings the first one back without taking the keys. When Huginn starts a
  new session it isn't up by itself.
- **While it has the focus the keys are the session's**, Esc too, and none of the window's own do
  anything. Only the ones of the menu bar, with Cmd, still work. Holding the dictation key talks to
  it, and the head says Listening. Click anywhere else and the window has its keys again.
- At the side it needs room, so the queue and then the files fold away for it as they do for Notes.
  When there still isn't enough, because you asked for one of those yourself, it's under the code
  until there is, and the button to move it is off.
- The line under it says what a message is for: it's included in the review or the fixes while
  Huginn works, a reply lets a review go on that waits for your answer, and after a review you can
  ask about a finding or correct it.
- **Update findings** is in a box there once you've talked with Huginn after its review, as the
  findings don't include that yet. It asks Huginn for them again and keeps what you've done to
  them, and what's new comes in without a tick, as `docs/behaviour/reviews.md`, "Review rounds",
  describes. It's off while Huginn is busy, and when it didn't work the box says so and you can
  try again.
- **Discuss** on a finding opens the session with the finding's title and place in the prompt, for
  you to finish and send. It doesn't do that while Huginn waits for an answer, as the text would
  be taken for one, and says so.

## Notes

A private note is something you write for yourself, about a line, a few lines or the whole pull
request, also when it's your own. Every note says that only you can see it. `ReviewNotes` is the
model and `NoteViews.swift` draws them.

- N, or Note at the end of what you've selected, opens one under the line. Pressing it on lines that
  have a note opens that one again. In the panel, Add note writes one about the whole pull request.
- The panel has all of them under Private, in the order you wrote them, and a note about lines
  stands under those as well. Its box is only ever open in one of the two places.
- Each letter goes straight into the pull request's file, as with a comment. Close, Esc and
  Cmd+Return all close the box and keep the note. Cmd+Z in the code brings back one you deleted or
  cleared. One that's empty when you go to another pull request has its old text again.
- Any line can have one, also where GitHub takes no comment and once the pull request is merged or
  closed. Only old lines in Since your review, or in a file that shows what's new since you viewed
  it, can't, as for a comment.

**A note is never sent.** It isn't in your draft, and a submission is only made of the draft, so
there's no place in it for a note. The sheet has them under "Stays in Bifrost", also the one you're
still writing.

**Add to draft** turns a note into a comment in your draft, which is then a comment like any other.
Cmd+Z makes it a note again, with the words it has by then, unless it's already on its way. A note
about the whole pull request goes into the comment about that, and Cmd+Z takes it out again as it
does with Huginn's. When the draft can't take it, the button is off and its help
says why.

**After a push** a note follows its lines when they read exactly the same, by itself, as nothing
about it is public. `LineFinder` does that for Huginn's findings too. Otherwise it stands under
the file's header with the lines it was about. The file keeps the place where you wrote it.

## A fix

When Huginn has a change ready for one of your own pull requests, it has a page of its own in the
window. Its place is where its reason is: under the conversation or the comment it answers, or under
the failed checks. The ones that wait for you are also listed in Overview, and in the list the pull
request says "Fix ready". `ReviewFixes` is the model and `FixViews.swift` draws it.

The page has why the fix is there and how big it is, with the whole conversation, the message of its
commit and the changes in the same code view as Files. Esc, or the name of the view you came from at
the top, brings you back.

**What you see is the commit that'd be pushed.** Bifrost puts the fix on the newest head by the
rules of a submission (`docs/behaviour/reviews.md`), and shows that commit. When somebody has
pushed, it's made again on the new head, and as long as the change comes out exactly the same you
only see the line about where it goes change. When it doesn't, the page says "New commit 7c0e2d5.
This fix doesn't apply on top of it." with View commit, and the fix can't be added or applied. The
old lines stay up to read.

When Git couldn't hand the change over, the page says that it couldn't be loaded and reads it again
every few seconds, so it's there without a click. Try again does it at once.

- **Edit** changes the commit's message. What you type is kept as a text of yours, also after a
  quit, and the commit only gets it from Save message or Cmd+Return. Until then the fix can't be
  added or applied. Once it's saved the fix has a new commit with the same changes, for your draft
  too. When that can't be done, the box keeps your text and says why. Esc leaves the box, and Cancel
  throws your text away. Your text belongs to the comment, so it can be from before a later fix. The
  commit's message now is above the box whenever your text is something else.
- **Add to draft** puts the fix in your draft with the answer "Fixed." in each open conversation
  it's for, and ticks Resolve there if you may resolve it. The page shows that answer under the
  conversation, and you can change both where the conversation is. If you've written a reply there
  already, that one goes with the fix. A comment that isn't a conversation gets no answer from the
  draft, and the page says so. It waits until the conversations have loaded, as the fix would go
  without its answer otherwise. An older read of them won't do, as the one it answers may not be in
  it, so the page reads them again. The fix is only pushed when you submit, and it stays in the
  draft whatever you do with Resolve.
- Several fixes in your draft go as one commit with their messages joined, and the page says so.
- **Remove from draft** takes it out again. It also leaves by itself once it can't be used any more:
  the conversation was resolved on GitHub, or you applied it, discarded it or sent it back. The tick
  that came with it goes, and its reply is unfinished and says "Fix no longer included". Adding the
  fix again brings both back, and Add to draft on the reply sends it without the fix. One that no
  longer fits after a push stays until you remove it, and nothing in the draft is sent before that.
- **Apply and push…** pushes it without waiting for your draft, with everything an Apply does
  (`docs/behaviour/reviews.md`, "Applying a proposal"). It asks first, in a sheet with the same two
  sides as Submit: the commit, the branch and the commit under it, the files, the account, and each
  reply in the words it's posted with, apart from the ID of the commit, which is only there after
  the push. It also names everybody the Apply asks for another review once their conversations are
  resolved, by the rules the Apply goes by (`ReviewerRules.reviewersToAsk`), as each of them gets a
  notification. Nobody else is asked, also when somebody new asks for changes before it's done, and
  whoever doesn't need asking by then is left out. While the conversations aren't loaded it says
  that whoever requested changes is asked, without the names, and then the rules alone decide. The
  sheet is about the push it opened with. When the fix changes, goes or would land on a newer
  commit, the sheet closes, and a click that was just too late pushes nothing.
- **Revise…** sends it back to Huginn with what you'd like changed, and what you've typed there
  is kept until you send it or press Cancel.
- **Discard** throws the fix away, with a message you were still writing for it. The conversation
  stays open, and Huginn won't take that comment up again by itself. A fix that answers two
  comments stays on the other one.

Add to draft, Apply and push, Revise and Redo are off in Bifrost Inside and in the trial build
(`ReviewPageLinks.sendsFixes`), as neither pushes. The trial build does submit, but a draft with a
fix in it isn't sent there, and the sheet says to remove the fix first. Nothing of it goes without
the fix, as its replies say that it's fixed. The same goes for the rest of an earlier submission
whose push hasn't gone.

A fix whose conversation was resolved on GitHub, or whose failed checks are out of date, is unused.
It leaves every count at once and is one folded line in Overview, where you can discard it or bring
it back.

## A resolved merge

When Bifrost has resolved the conflicts of your pull request and the merge waits for you
(`docs/behaviour/reviews.md`, "Pushing a resolved merge"), Overview says "Conflicts resolved" with
View merge, and the list gives that as the reason it needs you. The page covers the view you came
from, as the page of a fix does. `ReviewMerge` is the model and `MergeViews.swift` draws it.

It shows the branches, why the merge waits, and the files that had conflicts as the merge changes
them on your branch. The files that came in from the target without a conflict are only counted, as
they were reviewed over there. A file that came out exactly as one side had it is named, since the
other side's change isn't in it.

- **Push merge…** asks in the same kind of sheet, which says what it brings in and where it goes,
  and then pushes exactly the merge on the page. It needs all of it to be readable, and
  GitHub's newest commit to be the one the merge was made on. When that stops being so the sheet
  closes, and a click that was just too late pushes nothing. It's off where Apply and push is, and
  so is the question at the end of this page.
- **Discard merge…** asks first, and then deletes the merge. The page goes once the merge has. The
  conflicts aren't resolved again by themselves until the branch has a new commit.
- Both are off while Bifrost is doing something else with the pull request.
- When somebody pushes, the page says "New commit 7c0e2d5. This merge is out of date and can't be
  pushed." It never turns into another merge while you're reading it. When the merge has gone, it
  says so.
- The question whether Bifrost goes on pushing merges by itself is here too, for as long as it's
  asked in My PRs.

## Explain

You select some lines, ask what they do, and the answer comes in a card under them. On a Mac with no
agent there's no button, no menu item and no key, and the same goes for Bifrost Inside and Bifrost
Trial, which never start one. The menu bar only looks for one when the review window comes to the
front. `ExplainModel.isOn` switches all of it off.

Explain is beside Comment at the end of what you've selected, in the Review menu and on E. Like C it
acts on the selection or the line you're on, and when that's out of sight it only takes you back.

What goes out is Bifrost's own few sentences, the file's path and the whole lines you've selected,
from the side you selected them on. The rest of the file, the pull request's texts and the name of
the repository stay here. Lines that are folded away between the first and the last one go along,
and the card says from which line to which it is. With lines of two files selected, E only takes you
back to the caret. Known kinds of secrets are masked first, and What's shared shows exactly the text
that's sent. The mask only sees the lines you've selected, so it can't know the middle of a private
key by itself. Over 400 lines or 32 KB, Bifrost asks you to select less and never cuts anything off.

The first time in a repository you see that text before anything is sent, with "Share this with
Claude Code?" and Share. The name comes from the provider (`AIProvider.program`). Always in this
repository is kept on this Mac, and Settings > Pull requests lists where you've said it, so you can
take it back. The explanations themselves are never saved.

There's one card at a time. It says which lines it's about, and "Not posted to GitHub". While the
agent works it has Stop, and then Copy, or Try again when there's no answer. The answer is drawn
like everything else that's been written (see "What's been written"). The lines it's about are
marked like those of an open comment while the card is under them, and the menu of the
selection stays closed there. Asking for the same lines again brings you back to the card and starts
nothing. Closing the card, going to another pull request, closing the window
or quitting ends the run and throws the card away.

The card works without the mouse too. Cmd+Return is Share while it asks, and E never answers that
question. When the start of the card isn't on the screen, Cmd+Return only brings it up, so nothing
goes out that you aren't looking at. Esc closes the card, which also ends a run, as long as the
focus is in the code or in the card itself. The rest of its buttons are reached with Tab, when macOS
lets Tab go to every control. A text of more than about fifteen lines scrolls inside the card, and
fades at the bottom while there's more of it.

After a push, or in another comparison, the card stays under its line only when that's surely still
the same line. Otherwise it's under the file's header and says "These lines may have moved."

The run is sealed the way a module job is (`docs/behaviour/modules.md`): it has no tools, no
servers, no settings and no files, it isn't saved as a session, and it gets two minutes. It uses
the model for review sessions. The code can come from a stranger and may tell the agent something,
but without tools the worst it can do is a misleading answer on your own screen.

When the run is over, Bifrost first looks at what the agent said it started with. If that shows a
tool, a server or a plugin that isn't the CLI's own, or doesn't say, the answer is thrown away, the
card says "Couldn't run this safely. Explain is off until you update Claude Code.", and the Event
log says what was found. It's on again with another version. One that's too old says "Update Claude
Code to 2.1.299 or later to use Explain." A run that fails for another reason, such as no network,
says why and you can try it again. Each of them leaves a record in the Event log too, and what the
agent printed is in there only until Bifrost quits.

## The bar and the panels

The bar at the top is the window's title bar, so you can drag the window by it and double-click it
as any other. Its three buttons are the Mac's own. Over the list it has the buttons that hide the
list, show all pull requests, filter and look again. Over the rest it has the pull request, its
three views, the button of your review or of a merge, the menu with everything else, and the one
that shows the panel at the right. `ReviewBar.swift` draws it.

The panel at the right has three lists: the conversations, your draft, and what's private, which is
what Huginn found and your notes. Their names are always whole, however narrow you make it. A
line takes you to its place in the code, or to Overview when it has none, and that's where you
answer or change it. The draft has everything the number on Submit counts, so the conversations
you've ticked, the fixes and your summary too, and that last one opens the sheet. Notes are the only
thing you write in the panel itself. `PanelViews.swift` draws it.

The pull requests are at the left, that panel at the right, and Files has a list of the files beside
the code. The two lists are a little wider in a large window. You drag the lines between them, and
macOS remembers how wide they are and which ones are open, as it does the window's place.

When the window gets too narrow for the code, the pull requests go first and then the files, so side
by side on a laptop is only code. They come back when there's room again. Q and F bring them back
before that, until you put them away. This never changes what you've chosen for a wider window, and
a panel you've closed only opens with its own button or key, or with / for the pull requests.

**Only the Code** (.) puts every panel away while you're in Files or on the page of a fix, so the
code has the whole window. It's also the last button in the bar over the code. It lies over what
you've chosen and changes none of it, so everything's back as it was when you press it again, press
Esc, go to Overview or open another pull request, and after a restart. Esc closes what's open first,
such as Find. It stays on when you go to the next file. Q, F, P and / end it: that one opens, and
the others are as they were before. When a panel with the keyboard focus goes, the focus goes to the
code.

## Keys

| Key | What it does |
| --- | --- |
| 1, 2, 3 | Overview, Files, Checks |
| Q | Show or hide the pull requests |
| F | Show or hide the files, in Files |
| P | Show or hide the conversations, your draft and your notes |
| . | Only the code, in Files, and everything back as it was |
| 0 | All pull requests |
| [ and ] | The previous and the next pull request |
| { and } | The previous and the next new commit, in Files |
| / | Search the pull requests |
| O | Open it on GitHub |
| J and K | The next and the previous file in Files, and conversation in Overview |
| M and Shift+M | The next and the previous conversation or finding that's still open |
| Option+Down and Option+Up | The next and the previous change, on into the next file |
| The arrows | Move the caret in the code, as in any text of macOS (`review-code.md`) |
| Option+Cmd+Left and Right | Side by side, the old and the new version |
| V and Shift+V | Mark the file as viewed and go on, or mark it and stay |
| H | Hide the files you've viewed |
| S | Only what's new since your last review, or all changes |
| U | Side by side |
| C | Comment on the line or the selection |
| N | Write a private note on the line or the selection |
| E | Explain the line or the selection, when there's an agent on this Mac |
| R | Answer the conversation on the line |
| Cmd+Return | Add what's in the box to the draft, or share the lines when Explain asks |
| Cmd+F, Cmd+G and Shift+Cmd+G | Find in the changes, the next match, the previous one |
| Cmd+Z | Take back a viewed mark or a deleted comment |
| ? | Every shortcut |
| Cmd+, Cmd- and Cmd+0 | The size of the code |
| Esc | One step back, out of a fix too |
| Cmd+W | Close the sheet that's in front, or else the window |

When the window opens, no text box has the focus, so the first key you press is a key of the
window. Once there's code to see the focus is in the code, unless you've put it in a list or a text
box.

A letter is only a key while you aren't typing. With the focus in a text box it's text, and under a
sheet it does nothing. In the moment before a new box has the focus, a letter does nothing either.
The main window's shortcuts don't work here, and a key only gets to a session while the one in here
has the focus (see "The session"). No key approves, requests changes, updates or merges: those are
always a button. The one key that sends something besides your own words is ⌘↩ in the sheet of Apply
all, for what's ticked there.

The keys about files only act while Files shows. The menu bar has a Review menu while the window is
in front. It shows the keys with Cmd and not the letters, because a letter in the menu bar would be
taken from the text box you're typing in.

## What never moves

Bifrost looks at GitHub while you read, and none of what it finds may move what you're looking at.

- New rows come and old ones go around the row you have at the top of the list, and the one you
  picked stays picked, also when it changes its group.
- While you move the pointer over the list, each row stays in its place, so you never click on
  another one than you aimed at. New ones wait and ones that are gone stay, while the words and the
  number are already the new ones. Ten seconds after the pointer last moved, or once it leaves, the
  list catches up.
- A new list never touches the pull request you have open, nor the focus, nor how far you've
  scrolled. If the pull request leaves the list, it stays open with its title and its author, and
  Bifrost stops saying what state it's in.
- Under the title, what the list knows already comes first: the state, the author and the lines
  added and removed. The newest commit and the number of files come after those once they've been
  read, and the branch has a line of its own that's there before it is.
- When a file above you loads, the line you're reading stays where it is.
