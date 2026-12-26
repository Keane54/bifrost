# Drawing a panel

What a module can draw, how long text is handled, and when its code runs.

## Blocks

A module draws only with Bifrost's building blocks, which the framework exports as React components.
There's no HTML and no CSS, and a block has no colours, fonts or sizes beyond its own props, so
every module fits the app around it. `inspect list block` has them all, and `inspect Button` the
props of one. A lower-case tag such as `<div>` stops the build with BF-CAP-008.

Each prop is typed from the rules Bifrost checks, so `pnpm typecheck` finds a prop that isn't there
or has the wrong kind of value. The rest is only checked when the panel's drawn: whether a number is
in its range, and what can go inside a block, such as words straight inside a `Stack`. A test that
draws the panel finds those.

React works as it does anywhere else: state, effects, context and refs, with keys on a list.

The `label` of a Button, a Segmented, a Select or a TextField is what VoiceOver reads out. Put a
Button's words inside it, `<Button onPress={save}>Save</Button>`, as its `label` only shows when
there's nothing else, and an older Bifrost draws a blank button then. Give a button that's only an
icon a `label` too.

## Every state, not just the full one

A panel is empty before it's full, and any call can be refused. So decide what each panel shows
while it loads, when there's nothing to show and when it can't read something. `Loading`,
`EmptyState` and `ErrorLine` are for those three.

A component that throws while it draws, on data it didn't expect say, takes its panel with it and no
other. The panel says it stopped, the error goes in Bifrost's Event log, and Refresh draws the panel
from the start again.

## A list, its details and its settings

Open a row's details under it, with the button that opened them closing them too, and the list keeps
its place. Settings are a view of the same panel, as a module can't open a second one. Keep a poll
above the views, or it stops while the settings show. In a `Row`, put the name in a `Stack`, which
takes the room that's left. A button with a border never narrows, so keep a long name out of one.
`inspect recipe service-watch` has all of it.

## When the code runs

**Bifrost only runs a module while one of its panels is open.** It starts your code when the first
one opens, and stops it when the last one closes, along with its timers and any call that's still
waiting. A minimised panel or one in a back tab still counts as open. Nothing tells your module it's
about to stop, so save what you want to keep as it changes, and expect to start from the top each
time. That means a module can watch something and send a notification while its panel is open, but
never in the background.

`render` is called once, with every panel in it:

```tsx
render(<Panels panels={{ main: () => <Notes />, detail: () => <Detail /> }} />)
```

Name each entry after a panel in the manifest. `Panels` draws one only while that panel is open, so
start its timers and calls in an effect and stop them in the clean-up, and they end with the panel.
Bifrost says which panels are open straight after your code runs, and nothing's drawn before that.
What you put above `Panels` carries on while any panel is open.

`useFocus` tells you when a panel gets the keyboard focus. It's a moment rather than a state, so a
component that appears later never hears one that's gone. Listen above `Panels`, where there's
always something to hear it, and keep the id in state:

```tsx
function Module() {
  const [focused, setFocused] = useState<string | null>(null)
  useFocus(setFocused)
  return <Panels panels={{ main: () => <Notes focused={focused === 'main'} /> }} />
}

render(<Module />)
```

## Text

**Text is cut and data isn't.** The framework cleans every string on its way to Bifrost, so what you
pass on from a session's name, a message or a job's answer never gets the module paused. Hidden
characters come out, and a line break in something that's one line, such as a title, becomes a
space. A text that's only there to be read is then cut to its cap with an ellipsis, and the first
time it happens the log says which block and prop it was.

What means something to your module or to Bifrost is never cut, as part of an id or a link isn't the
same thing. Going over one of these pauses the module, so keep within them yourself:

- a panel's id or an option's value, and a TextField's value
- the options of a `Select`, 1 to 50, and of a `Segmented`, 2 to 8, each with a value of its own.
  With no rows yet, draw an `EmptyState` in place of a `Select`
- the cards of a `DiscussButton`, up to 8, each with a label of 1 to 40 units and a text of 1 to
  4,000. Cut a long one yourself, as in `log.slice(0, limits.discussText)`, and leave out an empty
  one
- 5,000 blocks and texts in the module at once, nested 24 deep, with 400,000 characters between them
- 20,000 changes in one update or one burst, and then 5,000 a second. Each row that comes or goes is
  a few, so flicking between filters on hundreds of rows gets there
- 1 MiB for one update as JSON, which about 340,000 Chinese, Japanese or Korean characters fill

A long list goes in a `List`, which only draws the rows in view, but every row in it still counts,
so show a page at a time. `limits` has the numbers, for the Bifrost the module is running on, and
`inspect list limit` lists them.

A call is the other way round. Its text is checked rather than cut, so Bifrost never sends part of
what you gave it, and one that's too long is refused. Only `notify` and `discuss` lose their hidden
characters first, as a block does, and half an emoji goes out of any call as `\u{FFFD}`.

## Formatting dates and numbers for the user's locale

`Date`, `Intl`, `toLocaleString` and `localeCompare` all work, and follow the user's language,
region and time zone when you leave the locale out. Every time Bifrost gives you is in milliseconds
since 1970, apart from a Slack `ts`, which is seconds with a part after the point:

```ts
new Date(usage.updatedAt).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })
new Date(Number(message.ts) * 1000).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })
```

Nothing redraws as time passes, so a line such as "2 minutes ago" goes stale unless something sets
state again. A plain time doesn't.

If you need to know which locale it is, to pick a translation say, Bifrost sets it on a global,
which you declare in the file that reads it:

```ts
declare const __bifrostEnvironment: { readonly locale: string; readonly timeZone: string }
```

## Links

A `SourceLink` is the only way a module can open anything, and only the user's click does it:

```tsx
<SourceLink label="Open in Slack" slack={{ channel, ts: message.ts, thread: message.threadTs }} />
<SourceLink label="Release notes" href="https://example.com/notes" />
```

It draws off while a press would do nothing, so there's no need to hide it. An `href` has to be an
`https` URL to a public host, with no login or port, or Bifrost pauses the module. A URL you found
in a message can be anything, so check it before you draw it. One that looks like it holds a token
never opens.
