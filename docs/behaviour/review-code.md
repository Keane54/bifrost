# The code of a review: behaviour

This is the part of the review window where you read what changed: every file of the pull request
under each other, with its header, its lines and the comments between them. What a line is and which
ones differ comes from Git and is in `docs/behaviour/review-diff.md`. This page says how it's drawn
and what happens when anything around it changes. The code is read-only.

`DiffViewer` in `BifrostReviewsUI/UI/Workspace` is what the window fills and hears from.
`CodeView` draws it, `CodeRows` knows where every row is, `CodeText` cuts and measures the lines,
and every size and colour is in `CodeLook`. `CodeSelection` is the caret and what's selected, and
`CodeView+Text` has the keys and the pointer.

## The two layouts

**Unified** has one column with the old and the new number of each line. **Side by side** has the
old version at the left and the new one at the right, and both sides of a row are always as high as
the longer of the two, so they stay level at any width. Where one side has nothing, it has
thin lines across it.

- An added line has a plus and a green tint, a removed one a minus and a red tint. When a line
  became another one, the words that differ are marked in both. Two lines with little in common
  don't get that, as nearly everything would be marked.
- A line that doesn't fit goes on in the next row, after a space where there is one. Nothing is ever
  cut off at the edge, because you can't review what you can't see. The next rows start four
  characters further in than the line itself, so it's clear what they belong to. A line of more than
  4,000 characters goes on in pieces.
- Lines that are left out are one row that says how many they are, and a click shows them. Behind
  that it says what the lines below it are in, such as a class or a function, when Git knows.
- A character that would start a new line inside of one, such as a lone carriage return, has a small
  sign in its place, as the rest of the line would be cut off otherwise. So have the other control
  characters, the ones that turn the reading direction round (⇄) and the ones that show as nothing
  (U+FFFD), such as a zero-width space, which can all make code read as something it isn't. A joiner
  only has one after a Latin letter, a digit or a sign, as emoji and some scripts need it. What you
  copy has the characters themselves.
- When a file doesn't end with a newline, its last line says "No newline at end of file" behind the
  text. When only the ending of a line changed, both lines read the same, so each says "CRLF" or
  "LF".
- A file that was only moved or got another mode says "No lines changed.", and an empty one says
  "This file is empty.".

## Colours

Comments, strings, numbers, keywords, types and functions have a colour of their own (`CodeColours`,
in `review-diff.md`, "Colours"), and comments are the quiet ones. The text never waits for them.
It's there plain, and when they come nothing else changes: not the height of a row, nor the caret,
what's selected or what you copy. Each side of a file goes by its own text and its own name, so a
file that got another ending still has the right ones at the left.

A side is only read when a line of it is near the screen, and the colours are kept for as long as
the file's lines are, also when you change the size of the code.

All of them can be read on whatever is behind them, by at least 4.5 to 1: plain, on a red or a green
line, on the words that differ and on the caret's line. For that a comment is a lighter grey on the
words that differ and on the lines you're writing about. No set of colours does it on a selection or
on what Find has found, so there the text is white. The window is always dark, and the light
colours beside the dark ones in `CodeLook` are for when it isn't.

## The caret

There's a caret in the code as soon as there's code, so the arrow keys work without a click. Its
line has a light shade, and side by side only the pane it's in has it. That's also how you see which
pane you're in, and Option+Cmd with Left or Right goes to the other one.

- The keys are those of any text in macOS: by character, word, row and line, to the beginning and
  the end, a page at a time, and all of them with Shift. Page Up, Page Down, Home and End only look
  somewhere else. Up and Down keep their column through shorter lines.
- It passes over headers, gaps, comments and folded files. At a file that's still loading it stops,
  and it goes on once the lines are there.
- With the keys, the caret is always in clear sight: never under the header, and with three rows
  more to read in the direction it's going. If you scroll away it stays where it was and nothing
  jumps back. The next arrow key does.
- A jump takes it along: to the first line of a file, to the line, or to what Find is at.
- When you go to a conversation, a finding or a comment, all of it is in sight afterwards, with the
  lines it's about above it. When there isn't room for both, the last of the lines stay, and one
  that's higher than the view shows from its start.
- When a new version of the pull request is up, it stays if its line still reads the same and you
  can see it. Otherwise it's on the first line you can see.

The caret, what's selected and the file you're in are three things (`review-diff.md`, "Where you
are"). A key about a line does nothing but go back to the caret when you can't see it, and V goes by
the file you're reading.

## Selecting and copying

Drag, double-click for a word, three clicks for a line, and Shift+click for up to there. Beyond the
edge a drag goes on scrolling. When something else has the keyboard the selection stays, in grey.

Unified has old and new lines between each other, and those were never one text. So a selection is
of one version: the one of the line you started on, or the new one when that line didn't change.
Side by side it's of the side you're in. The other layout shows the same text selected.

Copy takes the lines that show, as they are in the file, without numbers or signs. Lines that are
left out aren't copied. With nothing selected it does nothing, so what you'd copied before is still
there. Select All selects the file you're in, as the others may not even be loaded.

A click on a line's number, or on the + that's there when the pointer is over the line, is about
that line, and a drag along the numbers is about all of them. That's where a comment starts.

When you let go of a selection you made with the mouse, a menu opens under its last line, or above
it when there's no room: Comment, Private note, Explain when there's an agent on this Mac, and Copy,
each with its key. It closes when you choose something, press Escape, select something else or open
a box at those lines, and it's gone while the selection is out of sight. It doesn't open while you
select with the keyboard, as it would be over the lines you're about to select, and the keys do the
same.

The right button has the same menu on any line, about what's selected or else about the word under
the pointer. On the numbers, a header or lines that are left out it only has Copy, as the rest would
be about other lines. Both menus are made from `ReviewPage.codeActions`, and code that takes no
comments, such as that of a fix, only has Copy.

## Find

Everything Find has found is marked while it's open, and the one you're at stands out. When you
close it, the caret is there.

## One header for each file

A file has one header, and it's the same one wherever you see it. When it would scroll out at the
top while there's more of the file to come, it stays there, and the next file's header pushes it
out. When you pull the content down past its beginning, the header comes along with it.

## What never moves

Files load while you read, comments arrive, and panels fold. Whatever changes, what you're reading
is at the same height in the window afterwards. That's

- the comment box you're typing in, while you can see it,
- or else the line you went to last, while you can see it,
- or else the first whole row under the header at the top.

There are four cases of their own. A file or a gap that you've just clicked stays under the
pointer. When the file at the top is still loading, its first lines come up where it said
"Loading…", so you don't land on the next file. When another comparison is up, such as after a
push, every file loads again, and the line with the same number comes back to where it was. And
while your fingers hold the content past an end, it stays held.

Only the window can send you somewhere else, with a jump to a file or a line, and it does that once
for each jump. A line that's in clear sight already doesn't move for it.

## Comments

A comment or a box stands under its line, on the side it's about, and one about the whole file
stands under the header. When its line is left out it's under that gap, and if the line is gone from
the file it's at the end of it, so no comment disappears.

Each keeps the same view for as long as the window has it. What's typed in it, the selection and the
undo are still there after a file loads, a layout or a size changes, or you've scrolled away and
back. In a folded file you can't see what you type, so the keyboard goes back to the code.

A comment's height is only known once it's been laid out, which takes too long for hundreds of them.
Until it's near it counts as 120 points high, and the change isn't noticed, as what you're reading
stays put.

## Large pull requests

All heights and places are sums, worked out before anything is drawn. Only the rows near the screen
have a view, and only files near the screen are asked for, the ones in sight first. A row is 20
points at the usual size and code has one width for every character, so most lines never have to be
measured.

The window counts code as seen once the first screen of it is there and somebody can see it. Behind
Overview or Checks the view says nothing, and it looks again when it's back.
