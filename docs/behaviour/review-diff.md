# The diff of a pull request: behaviour

The review window shows what a pull request (PR) changes: which files, which lines of them, and
where in all that you are. This page says what those facts are and where they come from. The window
itself, and how the code is drawn, are separate from this, so everything here can be tested without
one. The code is in `BifrostReviews`: `CloneReader` asks Git, and the types are in `Model/Diff`.

## Where it comes from

Everything comes from Git, in Bifrost's own clone of the repository, and never from GitHub's list of
files. A comment is sent with a line number, and GitHub refuses one that isn't in its diff, so there
has to be one set of numbers and it has to be Git's. Bifrost asks for the diff that GitHub shows,
with three unchanged lines around each change, and fixes every setting that your own Git config
could change, such as the number of those lines or how a change is found.

The clone holds no file contents until something asks for them. The list of files needs none, unless
a file was moved and edited, and the diff then fetches what it needs in one go.

What a PR changes is measured from the merge base, the last commit that the branch and its target
have in common. Two branches that merged each other have more than one. Git names one of them
without saying so, so Bifrost asks for all of them and starts the diff at the first. Once a PR is
merged, its last commit is in the target itself and the difference is nothing, so the target as it
was just before the merge takes its place. When Bifrost doesn't know what that was, it says that it
couldn't compare.

If the last commit is in the target already and the PR isn't merged, there's nothing left in it, and
the comparison says that rather than showing an empty list.

## The files

Each file is in the list once, in Git's order, with its two versions. Most are text. The others have
nothing to draw, and say what they are:

| Kind | What you're told |
| --- | --- |
| Binary | That it is. Git's rule: there's a zero byte near the start |
| Submodule | The two commits it moved between. It's in the list like any other, as moving one changes what's built |
| Git LFS | The size of the real file, which stays where it is. Git only has a few lines that point to it. When there's anything beside those lines, the file is shown as text, so nobody can hide code under them |
| Too large | Its size. The limit is 16 MiB, for a file or for the diff of one |

None of these takes a comment on a line, and none of them stops the others from showing.

A file that was moved has its old path as well. One that only became executable, or turned into a
link, has no lines to show for it, so that's a fact of its own (`ModeChange`).

A PR whose whole diff is over the limit is read some files at a time, with the same answer.

### Generated files

A file that a tool wrote is marked with the reason, so the window can put it last and count it
apart. Bifrost goes by the name for lockfiles, minified code, source maps, Protocol Buffers and
`node_modules`. A repository can say it as well, with `linguist-generated` in `.gitattributes`, and
that wins in both directions. It's read from before the PR, so an author can't mark their own work
as generated in the same PR and have it moved out of the way.

## Lines and rows

Git ends a line at a newline and nowhere else. The text of a line comes without its ending, and the
ending can be had apart, because copied code has to have the file's own, and two lines can differ in
nothing else. Text that isn't UTF-8 shows a � for each bad byte. A place in a line counts UTF-16
units, with a tab as one.

A row holds line numbers and never text: a line, a gap where unchanged lines are left out, or the
message for a file with nothing to draw. That way a line stays the same line when you change the
layout, open a gap or change the scope. An unchanged line goes by its number on the new side.

- **Unified** has the old lines of a change first, then the new ones.
- **Side by side** puts them next to each other, first with first. When one side has more, the rest
  stand alone.
- **A gap** can be opened in part. What's still hidden stays a gap.

If the changes Git gave don't fit the text they belong to, the file doesn't show and there's an
error, as every number after that would be wrong.

**Changed since viewed** compares a file with how it was when you marked it as viewed. The mark
keeps both versions of the file by their Git IDs, so it can say this after any push.

## Find

Find is `git grep` over the files of the comparison, whatever the case, in the new version and in
the deleted lines of the old one. Every match in a line counts, and they come from top to bottom, as
the rows do. A folded file is searched like any other, and a binary one isn't. What you type is
always plain text and never a pattern. If one file has too many lines that match, find says so and
asks for a longer text.

## A saved line after a push

A comment that isn't sent yet is saved with its lines, their text, the commit they were on and the
merge base they were shown against. After a push, `move` says where they are now. It goes by what
Git says changed between the two versions of the file, and then the text has to be the same at both
ends. If a line changed, if something new came in between them or if the file left the PR, there's
no answer and you choose. A question is better than a comment on the wrong line in public.

The same lines can be in a file more than once. When one of two copies goes, Git shows one of them
as deleted, and it can't know which it was. So Bifrost also checks that there's no other way to
match the two versions that keeps as many lines (`LineTwins`). If there is one, and it could put the
comment on a copy, there's no answer either.

A deleted line is one of the merge base, so it's looked for from the one that was saved to the one
of now. When the clone no longer has the commit it needs, that isn't known, and the comment stays
where it was.

## Where you are

Three things that are easy to take for one another are kept apart in `ReadingState`:

- **The caret** stays on its line when you scroll away, as in any text on the Mac.
- **The file in view** is the one that's marked in the list, and the one V marks as viewed.
- **The current line** is what a key acts on when you comment, reply or ask for an explanation. It's
  the caret's line or the selection, but only while that can be seen. Out of sight it's nothing, and
  the key brings the caret back instead of acting on a line you may not expect. A selection over
  several files is nothing too, as it isn't one place.

The file in view is the one with the most to see. Another one has to show 60 points more before it
takes over, about three lines, so the mark doesn't flicker around the middle.

A file you go to on purpose, from the list, with V or by moving the caret, is marked at once, even
if it's too short to ever fill the window. It stays marked for 120 points of scrolling by hand, and
until it's nearly out of sight. Only your own scrolling counts for that, so a diff that arrives and
pushes the rest about changes nothing. Of a row of short files, the next one in the list is marked.
