// Cleans what the renderer sends the way Heimdall checks it, so a hidden character a module passes
// on from a session name, a job's answer or a field never reaches the host, where it would pause
// the module. Each string goes through cleanText by its block's rule: a text node and a text prop
// with lines keep LF and tab, and every other string goes on one line. Heimdall still checks the
// rest, such as caps and choices, and it still refuses an unknown block or prop, which is cleaned
// here as one line.

import type { BlockRule, PropRule } from '../blocks/schema.ts'
import { blocks } from '../blocks/schema.ts'
import { cleanText } from '../text.ts'

type Props = Record<string, unknown>

// Whether each string field of a DiscussButton card, and of a Segmented or Select option, keeps
// LF and tab. PropRule has no shape for either, so they're written out here: a card as
// discuss.json's DiscussCard takes it, with a label on one line and a text that can hold lines, and
// an option as the options check in Blocks.swift takes it, with its value and label on one line.
// Tests hold the first to the spec and the second to that Swift.
export const cardLines: Readonly<Record<string, boolean>> = Object.freeze({
  label: false,
  text: true,
})
export const optionLines: Readonly<Record<string, boolean>> = Object.freeze({
  value: false,
  label: false,
})

const rules: Readonly<Record<string, BlockRule>> = blocks

// The rule of one prop of a block, or undefined for a block or prop Heimdall doesn't know. The
// lookups go through hasOwn, so a type such as "constructor" never finds Object's own members.
function ruleOf(type: string, key: string): PropRule | undefined {
  const block = Object.hasOwn(rules, type) ? rules[type] : undefined
  return block !== undefined && Object.hasOwn(block.props, key) ? block.props[key] : undefined
}

// A text node can hold lines, as Heimdall's rule for text nodes lets LF and tab in.
export function cleanNodeText(text: string): string {
  return cleanText(text, true)
}

// A copy of the props with each string cleaned by its prop's rule, and the string fields of each
// option or card by the shapes above. Anything that isn't a string, such as a number, a handler
// or a null for a prop that's gone, goes as it is. Object.fromEntries makes each key an own
// property, so a key named __proto__ goes on to Heimdall rather than setting the copy's prototype.
export function cleanProps(type: string, props: Props): Props {
  return Object.fromEntries(
    Object.entries(props).map(([key, value]) => [key, cleanValue(ruleOf(type, key), value)]),
  )
}

function cleanValue(rule: PropRule | undefined, value: unknown): unknown {
  if (typeof value === 'string') return cleanText(value, rule?.kind === 'text' && rule.lines)
  if (rule?.kind === 'options') return cleanEach(value, optionLines)
  if (rule?.kind === 'cards') return cleanEach(value, cardLines)
  return value
}

// Each object of the array with its string fields cleaned, keeping lines only in a field the shape
// says can hold them, so a field the shape doesn't name goes on one line. Something that isn't an
// array of objects goes as it is, for Heimdall to refuse, and so does a __proto__ field, as above.
function cleanEach(value: unknown, lines: Readonly<Record<string, boolean>>): unknown {
  if (!Array.isArray(value)) return value
  return value.map((item: unknown) => {
    if (typeof item !== 'object' || item === null || Array.isArray(item)) return item
    return Object.fromEntries(
      Object.entries(item).map(([key, field]) => {
        const keepsLines = Object.hasOwn(lines, key) && lines[key] === true
        return [key, typeof field === 'string' ? cleanText(field, keepsLines) : field]
      }),
    )
  })
}
