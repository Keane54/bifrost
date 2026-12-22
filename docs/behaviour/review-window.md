# The review window: behaviour

The review window is where you go through pull requests: the ones that need you in a list at the
left, and the one you've opened beside it, with its overview, its files and its checks. It's a
window of its own, so it can stand next to your sessions or on another screen, and Bifrost's main
window goes on as if it weren't there.

It isn't finished, so nothing in the app opens it yet. In a Debug build, the Window menu has Open
Review Window. The list there is your real one, and the files are made up.

`ReviewWindow` in `BifrostWindows/UI/Reviews/Workspace` is the window and `ReviewPage` is what it
shows. The rules of the list are in `BifrostReviews/Model/Queue`, and `ShellReviewWindow.swift`
connects it all to the rest of the app.

## The list

Every pull request you can do something about is in the list once, in the first group that fits:

| Group | What's in it |
| --- | --- |
| Needs attention | Your review is asked for, or one of your own has a conflict, a failed check, requested changes, an open comment, or something from the agent that waits for you |
| Ready to merge | One of your own that GitHub lets you merge now |
| Waiting | It's somebody else's move |
| Reviewed | You've approved it or commented on it |
| Snoozed | You've put it off until later |
| Closed | It has merged or closed since you reviewed it |

- Only Needs attention has a number. It has a plus after it when GitHub gave only a part of the
  list, as there may be more.
- Snoozed and Closed start folded, unless the pull request you have open is in there. A group with
  nothing in it isn't shown, apart from Needs attention, which says "Nothing needs attention".
- A row says where the pull request is and whose it is, its title, and the reason it's there with
  its age. With several reasons the most pressing one shows, and the tooltip has them all. A mark
  at the right says that checks failed or still run, and that the agent is working on it.
- The dot is for something new since you last had the pull request open. Bifrost keeps that time in
  the `opened` field of the Reviews state (`docs/behaviour/reviews.md`).
- A comment on one of your own needs you until you've answered it or opened the pull request. An
  open conversation needs you until you've answered, however often you look.
- The search finds the rows with every word you type in their title, author, repository or number,
  the folded ones too. Return opens the first one, and Esc clears the text and then leaves the
  field.
- A right-click gives what you can do from the list: open it on GitHub, copy its link, have the
  agent review it, cancel that, snooze it, or take it off the list.
- The line at the bottom says when Bifrost last looked. When it couldn't, the line says so with the
  time of the list you still see.

## The open pull request

You pick a view with the buttons in the middle of the toolbar, or with 1, 2 and 3. The view stays
the same when you open another pull request.

The comparison is only read once you look at Files, and each file's lines only when it's about to
come into view, so a large pull request opens as fast as a small one. A file that couldn't be
loaded folds, and its header says so with a Try again button. An answer that comes after you've
moved on to another pull request is dropped.

An approval needs to know that you've had the comparison in front of you. The window can say so
only for the one that's up now, once its code has been drawn and with no file in it that couldn't
be loaded (`ReviewPage.comparisonShown`).

## Panels

The pull requests are at the left, Notes at the right, and Files has a list of the files beside the
code. They're ordinary Mac panels: you drag the dividers, and macOS folds the lists when the window
gets narrow and remembers all of it, as it does the window's place. Code Only folds all three, and
the same key or Esc brings back the ones that were open. When a panel with the keyboard focus goes,
the focus goes to the code.

## Keys

| Key | What it does |
| --- | --- |
| 1, 2, 3 | Overview, Files, Checks |
| Q | Show or hide the pull requests |
| F | Show or hide the files, in Files |
| P | Show or hide Notes |
| . | Code only, in Files |
| [ and ] | The previous and the next pull request |
| / | Search the pull requests |
| O | Open it on GitHub |
| ? | Every shortcut |
| Cmd+, Cmd- and Cmd+0 | The size of the code |
| Esc | One step back |
| Cmd+W | Close the sheet that's in front, or else the window |

A letter is only a key while you aren't typing. With the focus in a text box it's text, and under a
sheet it does nothing. The main window's shortcuts don't work here, and no key pressed here can get
to a session. No key approves, requests changes, resolves or merges: those are always a button.

The menu bar has a Review menu while the window is in front. It doesn't show the letters, because a
letter in the menu bar would be taken from the text box you're typing in.

## What never moves

Bifrost looks at GitHub while you read, and none of what it finds may move what you're looking at.

- New rows come and old ones go around the row you have at the top of the list, and the one you
  picked stays picked, also when it changes its group.
- While the pointer is over the list, each row stays in its place, so you never click on another
  one than you aimed at. The words and the number are the new ones all the same.
- A new list never touches the pull request you have open, nor the focus, nor how far you've
  scrolled. If the pull request leaves the list, it stays open.
- When a file above you loads, the line you're reading stays where it is.
