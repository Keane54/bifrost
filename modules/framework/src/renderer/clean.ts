// Cleans what the renderer sends the way Heimdall checks it, so a hidden character a module passes
// on from a session name, a job's answer or a field never reaches the host, where it would pause
// the module. Each string goes through cleanText by its block's rule: a text node and a text prop
// with lines keep LF and tab, and every other string goes on one line.
//
// A text that's only there for the user to read is then cut to its cap, as real data can always be
// longer than a sample was, and one long string would pause the whole module. The cap is the one
// the Bifrost the module runs on keeps. One that can't be empty and is shows as an ellipsis, as a
// message or a name can have nothing in it, or nothing but hidden characters. An id, a value, a
// link or a card goes as it is, whatever its length, as a part of one means something else.
// Heimdall still checks the rest, such as those and the choices, and it still refuses an unknown
// block or prop, which is cleaned here as one line.

import type { BlockRule, PropRule } from '../blocks/schema.ts'
import { blocks } from '../blocks/schema.ts'
import { limits } from '../client/support.ts'
import { cleanText } from '../text.ts'

type Props = Record<string, unknown>

// Hears about each text that was cut: where it is, such as "Card title", and its length before and
// after, for the renderer to log.
export type OnCut = (where: string, from: number, to: number) => void

const ignore: OnCut = () => {}

// Whether each string field of a DiscussButton card, and of a Segmented or Select option, keeps
// LF and tab. PropRule has no shape for either, so they're written out here: a card as
// discuss.json's DiscussCard takes it, with a label on one line and a text that can hold lines, and
// an option as the options check in Blocks.swift takes it, with its value and label on one line.
// Tests hold the first to the spec and the second to that Swift. An option's label is the one field
// of either that's cut, as a card is for the user to copy from, so it goes whole or not at all.
export const cardLines: Readonly<Record<string, boolean>> = Object.freeze({
  label: false,
  text: true,
})
export const optionLines: Readonly<Record<string, boolean>> = Object.freeze({
  value: false,
  label: false,
})

// The kinds whose value goes to Heimdall as it is when it isn't a string.
type WholeKind =
  'text' | 'line' | 'int' | 'bool' | 'choice' | 'icon' | 'handler' | 'link' | 'slackRef'

const rules: Readonly<Record<string, BlockRule>> = blocks

// The rule of one prop of a block, or undefined for a block or prop Heimdall doesn't know. The
// lookups go through hasOwn, so a type such as "constructor" never finds Object's own members.
function ruleOf(type: string, key: string): PropRule | undefined {
  const block = Object.hasOwn(rules, type) ? rules[type] : undefined
  return block !== undefined && Object.hasOwn(block.props, key) ? block.props[key] : undefined
}

// The text cut to the most units, with an ellipsis as the last of them, when it's over. What a
// reader sees as one character, such as an emoji or a letter with its accent, is kept whole or left
// out, so the cut can come out a little shorter. Every Bifrost on the framework baseline has these
// caps, but a client made against a lower baseline, as the same-bundle tests make, may not know
// one, and then the text goes as it is.
function cutText(text: string, most: number | undefined, where: string, onCut: OnCut): string {
  if (most === undefined || text.length <= most) return text
  const characters = new Intl.Segmenter(undefined, { granularity: 'grapheme' }).segment(text)
  const cut = `${text.slice(0, characters.containing(most - 1)?.index)}\u{2026}`
  onCut(where, text.length, cut.length)
  return cut
}

// The text of a node in the block given. It can hold lines, as Heimdall's rule for text nodes lets
// LF and tab in.
export function cleanNodeText(text: string, block: string | null, onCut: OnCut = ignore): string {
  return cutText(cleanText(text, true), limits.longText, `text in ${block}`, onCut)
}

// A copy of the props with each string cleaned by its prop's rule and the string fields of each
// option or card by the shapes above, and with each text that's only shown cut to its cap. Anything
// that isn't a string, such as a number, a handler or a null for a prop that's gone, goes as it is.
// Object.fromEntries makes each key an own property, so a key named __proto__ goes on to Heimdall
// rather than setting the copy's prototype.
export function cleanProps(type: string, props: Props, onCut: OnCut = ignore): Props {
  return Object.fromEntries(
    Object.entries(props).map(([key, value]) => [key, cleanValue(type, key, value, onCut)]),
  )
}

function cleanValue(type: string, key: string, value: unknown, onCut: OnCut): unknown {
  const rule = ruleOf(type, key)
  if (typeof value === 'string') {
    const clean = cleanText(value, rule?.kind === 'text' && rule.lines)
    if (rule?.kind !== 'text' && rule?.kind !== 'line') return clean
    if (!rule.cut) return clean
    if (rule.kind === 'line' && clean.length < rule.min) return '\u{2026}'
    return cutText(clean, limits[rule.limit], `${type} ${key}`, onCut)
  }
  if (rule?.kind === 'options') {
    const label = (text: string) => cutText(text, limits.shortText, `${type} option label`, onCut)
    return cleanEach(value, optionLines, { label })
  }
  if (rule?.kind === 'cards') return cleanEach(value, cardLines)
  // Every other kind goes as it is. A new one doesn't compile until it's named here or handled
  // above.
  void (rule?.kind satisfies WholeKind | undefined)
  return value
}

// Each object of the array with its string fields cleaned, keeping lines only in a field the shape
// says can hold them, so a field the shape doesn't name goes on one line, and then cut by the
// field's own function when it's given one. Something that isn't an
// array of objects goes as it is, for Heimdall to refuse, and so does a __proto__ field, as above.
function cleanEach(
  value: unknown,
  lines: Readonly<Record<string, boolean>>,
  cuts: { readonly label?: (text: string) => string } = {},
): unknown {
  if (!Array.isArray(value)) return value
  return value.map((item: unknown) => {
    if (typeof item !== 'object' || item === null || Array.isArray(item)) return item
    return Object.fromEntries(
      Object.entries(item).map(([key, field]) => {
        if (typeof field !== 'string') return [key, field]
        const clean = cleanText(field, Object.hasOwn(lines, key) && lines[key] === true)
        return [key, key === 'label' && cuts.label ? cuts.label(clean) : clean]
      }),
    )
  })
}
