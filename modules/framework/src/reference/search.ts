// The search behind `bifrost-module inspect find`. It's plain counting, the same every time, with
// nothing to train or download: a question's words are looked for in each entry's names and its
// docs, as they are or through a short list of other words for the same thing. An entry that has
// every word comes before one that doesn't, and a word few entries have counts for more. When
// nothing has every word it gives the nearest few rather than a page of anything that has one.
import type { Entry } from './format.ts'
import type { Knowledge } from './knowledge.ts'

// A word of the question, and the word it was found as when that's another one.
export interface Matched {
  readonly word: string
  readonly as?: string
}

export interface Match {
  readonly id: string
  readonly kind: string
  readonly summary: string | null
  readonly matched: readonly Matched[]
  readonly unmatched: readonly string[]
}

export interface Found {
  // Whether the matches have every word that says something.
  readonly sure: boolean
  readonly matches: readonly Match[]
}

// Words that say nothing about what's wanted.
const fillers = new Set(
  (
    'a an and any are as at be by can could display do does for from get give gives has ' +
    'have how i if in is it its many me much my of on need one or our show tell that the ' +
    'their them then there these this to use user want was we what when where which will ' +
    'with without would you your module app bifrost'
  ).split(' '),
)

// What an author might call each thing the SDK has, by the words the SDK uses for it. Both sides
// go through words(), so either can be written in any form.
const synonyms: readonly (readonly [string, string])[] = [
  ['storage', 'save persist remember store keep setting preference cache database'],
  ['job', 'ai llm summarise summarize prompt generate model classify translate'],
  ['notify', 'notification alert push toast banner'],
  ['channel', 'picker'],
  ['chosen', 'choose pick picker select untick remove'],
  ['select', 'dropdown picker choose menu'],
  ['segmented', 'tab toggle switch checkbox off'],
  ['field', 'input textbox form type'],
  ['loading', 'spinner busy progress wait'],
  ['empty', 'nothing placeholder blank none'],
  ['allowed', 'permission denied revoked forbidden refused'],
  ['connected', 'disconnected offline'],
  ['link', 'open url web website browser page original href'],
  ['error', 'fail failed failure wrong problem'],
  ['badge', 'pill chip tag status'],
  ['stat', 'number metric figure count kpi'],
  ['button', 'click press tap'],
  ['row', 'horizontal beside'],
  ['stack', 'vertical column layout'],
  ['card', 'box container'],
  ['heading', 'title header'],
  ['usage', 'left remaining quota spent'],
  ['service', 'outage incident down health'],
  ['user', 'author who wrote sender person name'],
  ['thread', 'reply conversation'],
  ['history', 'message latest newest recent'],
  ['revision', 'older newer version optional compatible'],
  ['refresh', 'retry reload again'],
  ['reload', 'retry again'],
  ['every', 'poll minute hourly repeat interval'],
  ['locale', 'intl timezone language region i18n'],
  ['session', 'agent terminal'],
  ['network', 'http api request download online'],
  ['run', 'test testing harness'],
  ['sample', 'mock fake fixture'],
  ['closed', 'background schedule interval timer'],
]

// A word without its ending, so messages finds message and running finds run.
function stem(word: string): string {
  if (word.length < 4 || word.endsWith('ss')) return word
  const plural = word.replace(/ies$/, 'y').replace(/s$/, '')
  const cut = plural.replace(/(?:ing|ed)$/, '')
  if (cut === plural || cut.length < 3) return plural.replace(/e$/, '')
  // Running is run, but adding is add.
  const single = cut.length > 3 ? cut.replace(/([^aeiou])\1$/, '$1') : cut
  return single.replace(/e$/, '')
}

// The words of a name or a sentence, each without its ending: useSlackChannels, slack-read and
// plain words all come apart the same way.
export function words(text: string): string[] {
  return text
    .replace(/([a-z\d])([A-Z])/g, '$1 $2')
    .toLowerCase()
    .replace(/'s\b/g, '')
    .split(/[^a-z\d]+/)
    .filter(word => word.length > 1)
    .map(stem)
}

const byWord = new Map<string, string[]>()
for (const [target, others] of synonyms) {
  for (const word of words(others)) {
    byWord.set(word, [...(byWord.get(word) ?? []), target])
  }
}

// What each kind is worth beside another that matched as well, in the order a tie goes. Whoever
// asks acts on the first line, so what a module is written with comes before what explains it, and
// a refusal or a limit comes first only when little else has the words.
const worth: Readonly<Record<string, number>> = {
  hook: 1,
  call: 1,
  block: 1,
  boundary: 1,
  recipe: 0.95,
  function: 0.9,
  permission: 0.8,
  capability: 0.75,
  type: 0.7,
  guide: 0.7,
  refusal: 0.6,
  diagnostic: 0.6,
  command: 0.6,
  signal: 0.6,
  class: 0.6,
  value: 0.6,
  runtime: 0.5,
  limit: 0.4,
}
const order = Object.keys(worth)

// Docs past this many words don't count, so a long page can't match everything.
const longest = 60

interface Indexed {
  readonly id: string
  readonly entry: Entry
  readonly name: ReadonlySet<string>
  // The names in its signature, and the words of its title and of each of its headings.
  readonly given: ReadonlySet<string>
  readonly headings: readonly ReadonlySet<string>[]
  readonly body: ReadonlySet<string>
}

// What comes before the name in an id and isn't a word of it.
const unsaid = /^(?:bifrost|type|limit|runtime|boundary|testing|build|release)\./

// An entry's name words, and what's said about it. A hook has the names of the calls it makes as
// well, and until somebody describes it, what's said about them.
function indexed(id: string, entry: Entry, knowledge: Knowledge): Indexed {
  const { title, summary, detail, calls, props, covers, sections, names, signature } = entry
  const called = Array.isArray(calls) ? calls : []
  const said = [
    title,
    summary,
    detail,
    ...(Array.isArray(covers) ? covers : []),
    ...(Array.isArray(sections) ? sections : []),
    ...(summary === null ? called.map(call => knowledge.entries[call]?.summary) : []),
    ...(typeof props === 'object' && props !== null ? Object.keys(props) : []),
  ]
  // What a hook or a function takes and gives back, by name, which is often what's asked for:
  // every, limit or reload. A call's args are too close to the wire to be somebody's words.
  const own = entry.kind === 'hook' || entry.kind === 'function' ? String(signature ?? '') : ''
  const given = [...own.matchAll(/(\w+)(?=\??:|\(\):)/g)].map(([name]) => name).join(' ')
  const body = words(said.filter(each => typeof each === 'string').join(' ')).slice(0, longest)
  // What its entry point is called is only as good as its own name where its docs say it too, or
  // everything a test can import would come before the guide to testing.
  const [, point = ''] = /^(testing|build|release)\./.exec(id) ?? []
  const others = [...(Array.isArray(names) ? names : []), ...called]
    .join(' ')
    .replaceAll('bifrost.', '')
  return {
    id,
    entry,
    name: new Set([
      ...words(`${id.replace(unsaid, '')} ${others}`),
      ...words(point).filter(each => body.includes(each)),
    ]),
    given: new Set(words(`${given} ${point}`)),
    // A code has no title but the line that says what it's about.
    headings: [
      title ?? (entry.kind === 'diagnostic' ? summary : null),
      ...(Array.isArray(sections) ? sections : []),
    ]
      .filter(each => typeof each === 'string')
      .map(each => new Set(words(each))),
    body: new Set(body),
  }
}

export function search(query: readonly string[], knowledge: Knowledge): Found {
  const entries = Object.entries(knowledge.entries).map(([id, entry]) =>
    indexed(id, entry, knowledge),
  )
  const said = query.flatMap(each => each.split(/\s+/)).filter(Boolean)
  const telling = said.filter(word => !fillers.has(word.toLowerCase()) && words(word).length > 0)
  const asked = [...new Set(telling.length > 0 ? telling : said)]
  if (asked.length === 0) return { sure: false, matches: [] }

  const having = new Map<string, number>()
  for (const { name, given, body } of entries) {
    const all = new Set([...name, ...given, ...body])
    for (const word of all) having.set(word, (having.get(word) ?? 0) + 1)
  }
  const rarity = (word: string) => Math.log(1 + entries.length / (having.get(word) ?? 1))

  // How well one entry has one word of the question, directly or as another word for it.
  // Its name counts for most, then what it takes and gives back, then what's said about it. A
  // heading with the whole question in it is as good as a name.
  const hit = ({ name, given, headings, body }: Indexed, word: string) => {
    const parts = words(word)
    const others = words(asked.filter(each => each !== word).join(' '))
    const tries = [
      { found: parts, share: 1 },
      ...parts.flatMap(part =>
        (byWord.get(part) ?? []).map(as => ({ found: words(as), share: 0.7, as })),
      ),
    ]
    let best: { score: number; as?: string } | undefined
    for (const { found, share, ...rest } of tries) {
      if (!found.every(each => name.has(each) || given.has(each) || body.has(each))) continue
      const heads = headings.some(heading => [...others, ...found].every(each => heading.has(each)))
      const inName = found.every(each => name.has(each)) || heads
      const weight = inName ? 3 : found.every(each => given.has(each)) ? 2 : 1
      const rare = Math.max(...found.map(rarity))
      const score = rare * share * weight
      if (best === undefined || score > best.score) best = { score, ...rest }
    }
    return best
  }

  const exact = new Set(exactly(said.join(' '), knowledge))
  const scored = entries.flatMap(each => {
    const matched: Matched[] = []
    const unmatched: string[] = []
    let score = 0
    for (const word of asked) {
      const best = hit(each, word)
      if (best === undefined) unmatched.push(word)
      else matched.push(best.as === undefined ? { word } : { word, as: best.as })
      score += best?.score ?? 0
    }
    if (matched.length === 0 && !exact.has(each.id)) return []
    if (!asksAbout(each.entry, matched)) return []
    // Its name is the question, in letters the words above leave out.
    if (matched.length === 0) matched.push({ word: said.join(' ') })
    // How much of its own name the question has, so bifrost.sessions comes before a longer name.
    // What an entry point is called says nothing of one name in it, and a word that says little is
    // still a reason to put runModule before replay.
    const names = words(each.id.replace(prefix, ''))
    const wanted = new Set([
      ...matched.flatMap(({ word, as }) => words(as ?? word)),
      ...words(said.filter(word => fillers.has(word.toLowerCase())).join(' ')),
    ])
    const share = names.filter(word => wanted.has(word)).length / Math.max(names.length, 1)
    const { id, entry } = each
    return [
      {
        match: { id, kind: entry.kind, summary: entry.summary, matched, unmatched },
        score: score * (1 + share / 2) * (worth[entry.kind] ?? 0.5) * (tool(id) ? 0.6 : 1),
        exact: exact.has(id),
      },
    ]
  })
  scored.sort(
    (one, other) =>
      Number(other.exact) - Number(one.exact) ||
      one.match.unmatched.length - other.match.unmatched.length ||
      other.score - one.score ||
      order.indexOf(one.match.kind) - order.indexOf(other.match.kind) ||
      (one.match.id < other.match.id ? -1 : 1),
  )
  const [top] = scored
  if (top === undefined) return { sure: false, matches: [] }
  const sure = top.exact || top.match.unmatched.length === 0
  if (sure) {
    // Those with every word, less the ones that barely do, and then any with fewer of the words
    // that have them so much better, such as in their name, that they score at least as well.
    const whole = scored.filter(each => each.exact || each.match.unmatched.length === 0)
    const best = Math.max(...whole.map(each => each.score))
    const good = whole.filter(each => each.exact || each.score >= best * 0.4)
    const rest = scored.filter(each => !whole.includes(each) && each.score >= best)
    return { sure, matches: [...good, ...rest].map(each => each.match) }
  }
  // Only those with as many of the words as the best one, and nearly as well.
  const near = scored.filter(
    each =>
      each.match.unmatched.length === top.match.unmatched.length && each.score >= top.score * 0.6,
  )
  return { sure, matches: near.slice(0, 3).map(each => each.match) }
}

// Whether a question is about what a boundary says no to. A boundary shares words such as slack
// with everything the SDK does have, so it only answers a question with one of its own.
function asksAbout({ kind, about }: Entry, matched: readonly Matched[]): boolean {
  if (kind !== 'boundary' || !Array.isArray(about)) return true
  const has = new Set(matched.flatMap(({ word, as }) => words(`${word} ${as ?? ''}`)))
  return about.some(own => words(String(own)).every(each => has.has(each)))
}

// What comes before the name itself in an id.
const prefix = /^(?:bifrost|type|limit|runtime|testing|build|release)\./

// What the build, the tests and the release import, which a question about a panel rarely means.
const tool = (id: string) => /^(?:build|release)\./.test(id)

// The entries whose name the question is, with a hook answering to its name without use as well,
// so refresh means useRefresh and not only the signal it listens for.
function exactly(name: string, { entries, aliases }: Knowledge): readonly string[] {
  const id = [name, `bifrost.${name}`].find(each => Object.hasOwn(entries, each))
  if (id !== undefined) return [id]
  const hook = Object.keys(entries).filter(
    each => entries[each]?.kind === 'hook' && each.toLowerCase() === `use${name.toLowerCase()}`,
  )
  return [...hook, ...(Object.hasOwn(aliases, name) ? (aliases[name] ?? []) : [])]
}
