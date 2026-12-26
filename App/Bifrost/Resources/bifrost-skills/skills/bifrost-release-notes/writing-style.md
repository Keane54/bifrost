# How release notes are written

This is the style to use where the user and the repository don't say otherwise.

## What to say

- **What people can do now,** not what was built. "Export any report as a PDF", not "added a PDF
  rendering service".
- **Where to find it,** when it isn't obvious: the menu, the key or the command, exactly as the
  product shows it.
- **The one thing they'd worry about,** if there is one: what it costs, what it can reach, whether it
  asks first.
- Then stop. The notes say why something is worth trying, and the docs say how it works.

## The shape

1. **Open with what the release is about,** in a sentence that names the biggest one to three
   things. It has to work on its own, as it's often all that shows. A second sentence can say how big
   a release it is.
2. **Each big thing gets a heading** and a line on what it lets you do. Three or more points become
   a list, and one or two stay prose.
3. **Smaller improvements share one list,** each with its area in bold and a short phrase.
4. **What works differently comes last,** under a heading of its own: what's gone and what replaces
   it, defaults that changed, and what to do after updating. If something breaks until they act, say
   so in the opening as well.

A small release needs only the opening and a list, or a single paragraph.

| Release | Words |
| --- | --- |
| Major | 200 to 350 |
| Minor, with something big in it | 100 to 200 |
| Small | 50 to 100 |

These are guides, and what works differently doesn't count towards them. Put its small changes
together in a sentence or two, but don't drop one to save words. Everywhere else, little to say means
fewer words, and leaving out the third-best thing beats squeezing it in.

## How it sounds

- Professional, confident and friendly, as somebody who knows the product well would put it.
- British spelling. Button labels, commands and code stay as they are.
- The product's name rather than "we" or "our": "It's Larder's biggest release yet". The reader is
  "you".
- List items start alike, usually with a verb, and none runs past a line or two.
- A heading names the thing.
- Enthusiasm comes from what the thing does. "Biggest", "faster" and "first" are claims, so check
  them, and give a number only when somebody measured it.
- A fix says what works now, or what no longer goes wrong. No apology and no root cause.
- No version as the title, unless the repository does that, and no commit hashes, ticket numbers or
  file names.
- None of these: excited to announce, seamless, powerful, robust, enhance, leverage, effortless,
  "not just this but that", "whether you're … or …", a joke, an em dash, or a last line that sums up.

## An example

The product and everything in it are made up. Take the shape from it, never the words.

```markdown
Larder 3.0 adds shared shopping lists and a planner for the week.

## Shared lists

Shop from one list with the people you live with. Ticks show up on everybody's phone straight away.

- Invite somebody with a link from **List → Share**.
- See who added what.
- Keep a list to yourself, which is still how each one starts.

## Plan the week

Drag recipes onto a day and Larder adds what you're missing to your list.

## Also new

- **Search:** Finds recipes by what's in them.
- **Timers:** Keep running when your phone is locked.

## What's changed

The old Favourites tab is now a collection called Favourites, with everything you'd saved. Larder
3.0 needs iOS 18 or later.
```
