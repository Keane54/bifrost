# The look: behaviour

This page covers how Bifrost looks: its colours, the slowly moving background behind the canvas,
the blur behind overlapping frames, the UI font and the tooltips. The values are the ones the
user approved.

The code is in `BifrostLook`. `Model` holds the colour tokens, the motion of the background and
the tooltip rules, and `UI` holds the fonts, the blur, the Metal background, the tooltip and the
icons.

## Colours

The window is always dark, and so are the windows that macOS and Sparkle draw for Bifrost, as the
app sets its dark appearance once for all of them. A small set of colour tokens gives everything its
colour:

| Token | Colour |
| --- | --- |
| Background | `#0a0a0a` |
| Panel edge | White at 10 % |
| Title bar | `#2a2a2a` |
| Text | `#d2d2d2` |
| Dim text | `#8a8a8a` |
| Strong text | White |
| Accent | Light cyan `#8fdcec` |
| Snap mark | `#bdbdbd` |

The accent is used sparingly: the top border of a frame, its glow and the tint of a press. The
background of a chat terminal is fully transparent, so the colour of the frame and its blur show
through, and the terminal's scroll slider is white at 40 % at rest, 60 % under the pointer and
80 % while it's dragged. Other tokens arrive with the panels that use them.

## The rebuilt windows and panels

The windows and panels rebuilt for 2.0 share one look: square, dark, Geist Mono for names, values
and controls, and the system font for sentences (user decision, 2026-12-23). `Look` holds its
colours and sizes by what each is for, and `Fonts.look` gives the font of a role. The panels that
aren't rebuilt keep the tokens above.

| Role | Value | For |
| --- | --- | --- |
| `page`, `sideBar`, `band`, `raised`, `field` | `#0a0a0a`, `#121212`, `#161616`, `#1f1f1f`, `#050505` | The page, a list or sheet beside it, a group's heading, a title strip or a button, where you type |
| `hairline`, `rowLine`, `controlEdge` | White at 10, 6 and 17 % | Between surfaces, between rows, round a control |
| `strong`, `text`, `second`, `faint` | White, `#d8d8d8`, `#9a9a9a`, `#848484` | Headings, text, the second line, line numbers and an empty field |
| `accent`, `accentQuiet` | `#8fdcec`, and at 45 % | The stripe and the top line, with the keyboard and without |
| `selected`, `selectedQuiet`, `hover` | Accent at 15 %, white at 7 and 5 % | A selected row with the keyboard and without, the pointer |
| `passed`, `failed`, `needsYou`, `asked`, `new`, `agent` | `#74c88e`, `#f5766d`, `#e2b93b`, `#5e9bec`, the accent, `#b5a3ee` | The states, what somebody asked of you, and what Huginn wrote |
| `merged` | `#a371f7` | A pull request that has merged |
| `waiting`, `reviewed` | `#d98e5f`, `#3fb1c4` | The groups Waiting and Reviewed in the list of the PR Workspace |
| `added`, `removed` and their lines | Green and red, tints at 10 % | The size of a change, the lines of the code |

| Type | Font, size and line |
| --- | --- |
| `title`, `heading` | Geist Mono semibold, 19 on 28 and 14 on 20 |
| `name`, `second` | Geist Mono, 12 on 18 and 11 on 15 |
| `prose`, `note` | The system font, 13 on 20 and 12 on 16 |
| `code` | Geist Mono, 12 on 20 |

Names and headings are set about 1 % tighter, and the title a little more (`Look.Role.tracking`).
Code and prose aren't.

The PR Workspace, the Overview and Selected Item have softer blacks for the same roles, as you look
at them all day (`SoftLook`, user decisions of 2026-12-27 and 2026-12-28): `#1a1a1a` for a list and
`#141414` for the page beside it. A selected row has the `selected` colours above, over the softer
black of the list. These surfaces are solid, whatever the Panel transparency is.

Text has a contrast of at least 4.5 to 1 on whatever is behind it, and a mark at least 3 to 1. The
colour never says something alone, there's always a word or a sign with it.

### The headings of a list

The groups in the list of the PR Workspace have a heading (`GroupHeading`, with `HeadingTint` behind
it) with the name, how many there are and a chevron that says whether it's folded. The colour of the
group is an edge at the left and a fade over the rest, which is stronger for what's waiting for you.
The heading of the group you're in stays at the top of the list, so it's filled, and between two
groups there's one dark line.

### Buttons

A button (`LookButton`, or `LookButtonStyle` in SwiftUI) is square and 26 high, or 24 in a row, with
an edge and the fill of `raised`, which is a little lighter under the pointer (`raisedMore`). The
one to press has an edge and a tint in the accent, and there's at most one in a view. In a
panel a `LookButton` gets the panel's metrics, so it follows the Interface scale.

## Movement

When a list or the tiles of the Overview change, you see where everything goes (`Movement`). What
stays slides to its new place, and what goes fades out where it was, in 0.13 s. What's new fades in
once the others have made room for it. A row takes 0.26 s to get to its new place and a tile, which
is larger, 0.34 s. They're fast at first and slow at the end, so it's clear at once where something
is going.

Only a change of what's there moves. When you make the panel larger or change the Interface scale,
everything is in its new place straight away, and with reduced motion in macOS it always is. What
you open with a click, such as a menu or the card of a session, is just there.

## The animated background

Behind the canvas, soft fields of colour drift slowly over a dark gradient, using the colours of
the app icon.

- The background has a base gradient, at an angle of 120 degrees and twice the size of the window
  in each direction, and six colour fields in the icon's colours. Yellow and orange come only from
  the fields, because a dark yellow or orange in the base looks brown.
- The base gradient's stops are green, blue, violet, red and violet (`Motion.baseColours`). The
  Take control loader of a chat window uses the same list, so it always has the colours of the
  background.
- The strengths are 0.15 for the glow of a field, 0.10 for the base and 0.0075 for the fine grain
  on top. Each field fades almost to nothing before its edge, so no edge ever shows.
- The motion moves 30 times a second on an ease-in-out curve (`cubic-bezier(0.42, 0, 0.58, 1)`), and
  each cycle runs forwards and then back. One Metal shader draws all the layers at half the device
  pixels of the window, which costs far less and doesn't show in a gradient, and adds a fine noise
  so that the gradients have no bands. A Mac with no Metal device shows the plain background colour
  instead.
- The background draws on a thread of its own, never on the main thread, so a busy Mac or a slow
  window server can't hold up typing. It draws at most 30 frames a second, one for each step of
  the motion, into a small set of buffers that the window shows in turn. If every buffer is still
  in use, it skips that frame instead of waiting. While the window is minimised or fully covered
  it draws nothing, and it catches up as soon as the window shows again.
- The fields move only when the Animated background setting is on, the window is active (focused
  and visible) and reduced motion is off. When the window becomes inactive, the fields pause where
  they are. Turning the setting off after the fields have moved also pauses them, so they don't
  jump. When the setting is off from the start, or reduced motion is on, the fields stay at the
  first step of each cycle.

## Blur and scale

When one frame covers another, the frame on top blurs what's behind it, so the lower frame shows
through softly.

- The blur is a gaussian blur of 8 layout units (user decision). A private Core Animation layer
  (`CABackdropLayer` with the `gaussianBlur` filter) does it, and only one file uses that private
  API. If a later macOS removes the private classes, a public `NSVisualEffectView` material takes
  over, though it gives no control over the radius.
- One layout unit is `interfaceScale / 100` points, and the Interface scale runs from 80 to 150 %.
  The rects in the stored layout keep their meaning at every scale. The sums multiply by the
  percent before they divide, so 880 points at 110 % gives exactly 800 units.

## Fonts

- The UI font is Geist Mono in the weights 400, 500 and 600, from the OTF files of the Geist Mono
  1.8.0 release, one file for each weight, with the licence (OFL). The files are in the app's
  resources, and only the Bifrost process registers them, so the user's own fonts don't change.
- A weight under 400 uses 400, and a weight over 600 uses 600.
- A character that Geist Mono doesn't have falls back to SF Mono, then Menlo, then the system
  fallback. If the registration fails, the UI font is SF Mono.

## Tooltips

All the tooltips share one timing, so moving along a row of buttons doesn't wait at each one.

- A tooltip opens once the pointer has rested on its view for 300 ms. While another tooltip is
  showing, or up to 400 ms after one closed, the next one opens at once. A tooltip closes at once.
- It sits 6 units from its view, above or to the right, centred on the view. It flips to the
  other side when there's no room, and slides along its side to stay 5 units inside the window,
  but it never leaves its view behind.
- A tooltip that shows takes a new text of its view at once, as when the rows of an Overview move
  under the pointer.
