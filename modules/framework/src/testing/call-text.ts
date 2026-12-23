// The checks of text a module gives Bifrost to show, as CallArgs.swift's callText and
// hasStackedMarks make them, which each spec's generated parse calls. They're apart from
// call-args.ts, which imports the generated files, so a generated file can import them without
// importing itself back before it's ready.
import { isHidden } from '../text.ts'

// The most combining marks (Mn and Me) one character can carry in a text a module gives Bifrost to
// show (maxMarksPerCharacter).
export const maxMarksPerCharacter = 4

const marks = /[\p{Mn}\p{Me}]/gu
const characters = new Intl.Segmenter(undefined, { granularity: 'grapheme' })

// True when a character of the text carries more marks than maxMarksPerCharacter, where a
// character is what Intl.Segmenter takes as one, as Swift's Character is.
export function hasStackedMarks(text: string): boolean {
  for (const { segment } of characters.segment(text)) {
    if ((segment.match(marks)?.length ?? 0) > maxMarksPerCharacter) return true
  }
  return false
}

// The string when it holds min to max UTF-16 units, no hidden character apart from the allowed
// ones and no character piled with marks, and null otherwise (callText). Text outside a job is
// turned down rather than cleaned, so what Bifrost shows is exactly what the module sent.
export function callText(
  value: unknown,
  min: number,
  max: number,
  allowed: readonly number[] = [],
): string | null {
  if (typeof value !== 'string' || value.length < min || value.length > max) return null
  for (const character of value) {
    const code = character.codePointAt(0) ?? 0
    if (isHidden(code) && !allowed.includes(code)) return null
  }
  return hasStackedMarks(value) ? null : value
}
