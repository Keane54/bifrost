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
was just before the merge takes its place. When Bifrost doesn't know what that was, there's an error
and never a PR without files.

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

A file that was moved has its old path as well. One that became executable or turned into a link, or
that's new and is one of the two, has no lines to show for it, so that's a fact of its own
(`ModeChange`).

A PR whose whole diff is over the limit, or takes too long, is read some files at a time, with the
same answer. If Git takes too long over one file, that one is in the list without its changes and
`unread` names it, in Since your review too. It's tried again when you open it, and only that file
then has an error. Reading a comparison has three minutes in all, with Since your review the same as
without, and what's left after that waits until it's opened too.

Two files whose names differ only in how an accent is stored are the same name to Bifrost and two to
Git. It's rare, and one would be shown as the other, so Bifrost says it can't compare that PR. A
single file with its accents stored apart from their letters shows like any other. But macOS
changes such a name on its way to Git, so Git can't be asked for it: find names it as one it
couldn't search, and a saved line in it isn't placed again after a push.

### Generated files

A file that a tool wrote is marked with the reason, so the window can put it last and count it
apart. Bifrost goes by the name for lockfiles, minified code, source maps, Protocol Buffers and
`node_modules`. A repository can say it as well, with `linguist-generated` in `.gitattributes`, and
that wins in both directions. It's read from before the PR, so an author can't mark their own work
as generated in the same PR and have it moved out of the way.

## Since your review

When you've reviewed a PR before, the window can show only what its author did after that. If
somebody just adds a commit, that's the difference between two commits. After a rebase or a merge of
the target it isn't, as most of that difference is other people's work. A mistake here would hide
code from you, so the rule comes from a trial on real and random histories, and it's kept exactly as
it was measured. Don't improve it without a history that shows it going wrong.

The rule needs the commit you reviewed, the name of the target and every merge base, all as they
were at your review (`ReviewedVersion`). The first of these that fits is the answer (`SinceAnswer`):

| | When | What you see |
| --- | --- | --- |
| 1 | GitHub hasn't got the commit you reviewed any more | Everything, and that this is why |
| 2 | Nothing was pushed | That, and what the target did to the diff |
| 3 | The PR is merged and nobody knows how, or it's in its target already | Everything, or that nothing's left in it |
| 4 | Nothing came in from the target | The commit you reviewed against the newest one |
| 5 | There's more than one merge base, none was saved, or Git fails | Everything |
| 6 | Anything else, such as a rebase | What the author did, without the target's changes |

For step 6 Git replays what you reviewed onto the new base, as a rebase with no commits of its own
would, and what differs between that and the newest commit is the author's. Nothing is checked out
for it. PRs that stand on another PR need a second look, as the parent's work may have moved with
them: a file that only came along with the parent isn't the author's, and one with the work of both
is shown whole.

Whatever can't be told apart is shown whole and says why. When the answer is everything, the
comparison is the same one as All changes, and `says` has the reason. "The changes are the same" is
only ever said when nothing was pushed.

If the clone has lost the commit you reviewed, Bifrost asks GitHub for it by its ID and keeps it
(`SeenCommits`). When GitHub can't be reached that's an error, as it can work a minute later.

**The newest review is the one that counts**, also when Bifrost can't compare with it. You then see
all changes, and that it couldn't compare with your last review (`LastReview`). An older review
never stands in for it, as that could hide code: say you approve a timeout of 10, then one of 30,
and the author puts it back to 10. Against your first review nothing has happened to it.

A review you wrote on github.com counts as well (`OutsideReviews`). GitHub says which commit it was
about but not what the target was then, so Bifrost works that out from the last poll before it. If
the target has only moved on since then, and the merge bases are the same with the target of that
poll as with the one of now, they were the same at your review too. They're then saved with it, and
the commit is kept. Otherwise it's saved without them and can't be compared: when Bifrost wasn't
running, when it had never seen the PR because nobody asked you to review it, or when the target was
rewritten, renamed or took part of the PR in between. With no clone yet, or when it can't fetch, the
target of that poll waits, and each poll tries again until the PR closes or Bifrost quits. A second
review of the same commit is a review like any other, with a base of its own, because the target can
have changed between the two. Bifrost knows its own reviews in the poll by the time GitHub gave
them.

GitHub also makes a review for each reply, with no text of its own and sometimes on a newer commit.
You haven't reviewed that commit by saying thanks, so a reply doesn't count (`ReviewAnswer.isReply`,
which Huginn's round goes by as well). A poll only has your newest review of each PR, reply or
not. When that one is new to Bifrost, it reads your last 100, which is all GitHub gives at once, and
takes the newest you wrote. With only replies in there the review it knows still counts, as long as
nothing between the two is unread. If they can't be read, or one may be a reply but not all its
comments came, nobody can say which it is. Bifrost then can't compare until it's known
(`unreadReview`), as that shows you more.

A single comment on github.com is filed as a review of the newest commit too. One remark doesn't
mean you've looked at the rest of a push, so a comment with no text and just one line comment
doesn't count either (`ReviewAnswer.isRemark`). At worst you see something twice. A review you sent
from Bifrost always counts, however short it is.

### What each file is

Every file that's in the PR now, or was at your review, has one state:

- **Changed**: the author changed it since your review, and you see only that.
- **Full diff**: the whole diff of the file. Either the author's changes couldn't be separated from
  the target's, or the target changed what the file's diff is, for example because the PR has
  another target now. If both changed it, you see the whole diff too, as that has both.
- **No longer changed**: it was in the PR when you reviewed it and isn't now. No comment goes on it.
- **Unchanged**: nothing happened to it since your review. A file that wasn't in the PR then is
  never called that. It's shown whole.

A file can be changed and have no lines to show for it, when the author took back an executable bit
or renamed a file that's new in the PR. The mode and the old path of the whole PR don't say so, so
each file also has the two for what's on the screen (`shownMode` and `shownOldPath`).

### What the target did

A PR can get another target, or its target can be rewritten, and the diff changes with nothing
pushed. A comparison of commits can't show that, so it's said beside it (`TargetChange`). It's only
"rewritten" when the old merge base isn't in the target any more. A target that took a part of the
PR changes the diff as well, and then the files say so by themselves.

## Lines and rows

Git ends a line at a newline and nowhere else. The text of a line comes without its ending, and the
ending can be had apart, because two lines can differ in nothing else. Text that isn't UTF-8 shows a
� for each bad byte. A place in a line counts UTF-16 units, with a tab as one.

A row holds line numbers and never text: a line, a gap where unchanged lines are left out, or the
message for a file with nothing to draw. That way a line stays the same line when you change the
layout, open a gap or change the scope. An unchanged line goes by its number on the new side.

- **Unified** has the old lines of a change first, then the new ones.
- **Side by side** puts them next to each other, first with first. When one side has more, the rest
  stand alone.
- **A gap** can be opened in part. What's still hidden stays a gap. The one right above a hunk has
  Git's heading of that hunk, the text behind the second "@@" (`FileDiff.heading`).

`ChangedWords` says which words of a changed line differ from the line next to it, and nothing when
the two have little in common.

If the changes Git gave don't fit the text they belong to, the file doesn't show and there's an
error, as every number after that would be wrong.

**View update** compares a file with how it was when you marked it as viewed. The mark
keeps both versions of the file by their Git IDs, their modes and the path it was moved from
(`ViewedMark`), and it only holds while all five are the same. So a script that became executable
has to be viewed again. When the file still has the contents you viewed, a comparison with them
would be empty. You then see the file's whole diff and the reason: the target changed the file, it's
moved from another path, or its mode changed (`ViewedDiff`).

## Colours

The code gets colours for its comments, strings, numbers, keywords, types and functions
(`CodeColours`). They come as places in each line beside the text, in UTF-16 units, so they can't
change, hide or move a character. The text never waits for them: it shows plain, and
`FileDiff.colours` finds them off the main thread. A megabyte takes about a hundredth of a second,
and about a tenth at worst.

There's no parser behind it. One small scanner goes by a table for each language (`CodeLanguage`):
how comments start and end, which quotes there are and what a "\" does in them, and the keywords.
It knows Swift, TypeScript and JavaScript with JSX, Python, Go, Rust, Java, Kotlin, C, C++ and
Objective-C, C#, PHP, Ruby, SQL, shell scripts, YAML, JSON, HTML and XML, CSS, SCSS and Less, and
Terraform. The language comes from the name of the file, or from the first line of a script without
an ending. Everything else is plain, and so are a file over 4 MiB, a line of more than 5,000 bytes
and a line with bytes that aren't UTF-8.

It reads the whole file and not only the lines you see, as a comment can start far above them.
Nothing may stay open: a string or a comment without an end isn't one, and the scan goes back to
where it began. That way half-written code doesn't turn the rest of the file into a string.

A function is any name right before a "(" that isn't a keyword or a type, both where it's made and
where it's called. One with something in between, such as `f<T>(x)`, stays plain.

These come out wrong or plain, and all of them are right again once they end:

- Ruby's `%w[...]`, `%Q{...}` and regular expressions over several lines are read as code.
- A regular expression in Swift is plain, and in JavaScript or Ruby it can be missed after a bracket
  or a name. A missed one is read as code: a quote in it can colour what's up to the next one on
  that line, and "//" or Ruby's "#" the rest of it. In JavaScript it can also run on over several
  lines, as a "/*" goes on to the next "*/" and a backtick to the next backtick, for example in
  `if (ok) /[/*]/.test(x)`.
- The text between two tags of JSX is plain, but one with a colon or a bracket in it is read as
  code, so a word in it can have a colour up to the next tag.
- What's in a `<script>` or `<style>`, the HTML around PHP and the markup in a template are plain.
- The code in an f-string of Python, or in a string of C# or PHP, has the colour of the string. So
  does a script in YAML after `|`.

## Find

Find is `git grep` over the files of the comparison, whatever the case, in the new version and in
the deleted lines of the old one. Every match in a line counts, and they come from top to bottom, as
the rows do. A folded file is searched like any other, and a binary one isn't. What you type is
always plain text and never a pattern. If one file has too many lines that match, find says so and
asks for a longer text.

Some files can't be searched, or only in part: one that's too large, the deleted lines of one that
took too long to read, and one whose name, or old name, has its accents stored apart. Their names
come with the matches (`notSearched`), and the window says "Some files couldn't be searched".

There are two limits it doesn't tell you about. Text inside a file whose accents are stored apart
from their letters isn't found when you type an accent. And in a few rare scripts, such as Balinese,
macOS changes a name on its way to Git in a way that Git doesn't undo, so that file is left out.

## A saved line after a push

A comment that isn't sent yet is saved with its lines, their text, the commit they were on and the
merge base they were shown against. After a push, `move` says where they are now. It goes by what
Git says changed between the two versions of the file, and then the text has to be the same at both
ends. If a line changed, if something new came in between them or if the file left the PR, there's
no answer and you choose. A question is better than a comment on the wrong line in public.

The same lines can be in a file more than once. When one of two copies goes, Git shows one of them
as deleted, and it can't know which it was. So Bifrost also checks that there's no other way to
match the two versions that keeps as many lines (`LineTwins`). If there is one, and it could put the
comment on a copy, there's no answer either. All the comments on a file are looked up together, as
fifty of them then take about twice as long as one.

A deleted line is one of the merge base, so it's looked for from the one that was saved to the one
of now. It also has to be a deleted line still, as an unchanged one goes by its new side. When the
clone no longer has the commit it needs, that isn't known, and the comment stays where it was.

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
