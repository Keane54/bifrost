// The safe pattern grammar formats are written in. A pattern is a run of atoms, each one ASCII
// character (with a backslash before punctuation a regex treats as special) or a class of ASCII
// ranges and characters, and each with an optional count: {n}, {n,m} or {limit}, where limit is
// a range limit of the spec. Nothing else is taken, so there's no ".", "|", "\d", "*", "+", "?",
// anchor or group, and the Swift emitter can match a string's UTF-8 bytes against the atoms while
// JavaScript's RegExp gives the same answer.

// How many times an atom repeats: a fixed range, or a range limit's.
export type PatternCount = { min: number; max: number } | { limit: string }

// The characters an atom matches, as inclusive ranges of ASCII codes, so a plain character is one
// range of one code.
export interface PatternAtom {
  ranges: [number, number][]
  count: PatternCount
}

// Outside a class these mean something to a regex, so each needs a backslash to be a character.
const special = new Set(['\\', '^', '$', '.', '|', '?', '*', '+', '(', ')', '[', ']', '{', '}'])

const printable = (code: number) => code >= 0x20 && code <= 0x7e
const punctuation = (char: string) => printable(char.charCodeAt(0)) && !/[A-Za-z0-9 ]/.test(char)

// How a character shows in a problem, with anything outside printable ASCII as its code point.
function shown(char: string): string {
  const code = char.codePointAt(0) ?? 0
  return printable(code) ? `"${char}"` : `U+${code.toString(16).toUpperCase().padStart(4, '0')}`
}

class PatternProblem extends Error {}

// Reads a pattern into its atoms, or says what's outside the grammar. limits holds the names of
// the range limits a count can name.
export function parsePattern(
  pattern: string,
  limits: ReadonlySet<string>,
): { atoms: PatternAtom[] } | { problem: string } {
  try {
    return { atoms: new PatternReader(pattern, limits).atoms() }
  } catch (error) {
    if (error instanceof PatternProblem) return { problem: error.message }
    throw error
  }
}

export function isSafePattern(pattern: string, limits: ReadonlySet<string>): boolean {
  return 'atoms' in parsePattern(pattern, limits)
}

class PatternReader {
  private readonly pattern: string
  private readonly limits: ReadonlySet<string>
  private at = 0

  constructor(pattern: string, limits: ReadonlySet<string>) {
    this.pattern = pattern
    this.limits = limits
  }

  atoms(): PatternAtom[] {
    if (this.pattern === '') throw new PatternProblem('a pattern needs at least one character')
    const atoms: PatternAtom[] = []
    while (this.at < this.pattern.length) {
      const ranges = this.atom()
      atoms.push({ ranges, count: this.count() })
    }
    return atoms
  }

  private peek(ahead = 0): string | undefined {
    return this.pattern[this.at + ahead]
  }

  // One character, with any backslash before it, checked as printable ASCII.
  private character(): string {
    const char = this.peek()
    if (char === undefined) throw new PatternProblem('the pattern ends partway through')
    if (!printable(char.charCodeAt(0))) {
      throw new PatternProblem(`${shown(char)} isn't printable ASCII`)
    }
    this.at += 1
    if (char !== '\\') return char
    const escaped = this.peek()
    if (escaped === undefined) throw new PatternProblem('the pattern ends in a backslash')
    if (!punctuation(escaped)) {
      throw new PatternProblem(`"\\${escaped}" isn't taken, as only punctuation can be escaped`)
    }
    this.at += 1
    return escaped
  }

  private atom(): [number, number][] {
    const char = this.peek() ?? ''
    if (char === '[') return this.characterClass()
    if (char === '{') throw new PatternProblem('a count needs a character or class before it')
    if (char !== '\\' && special.has(char)) {
      throw new PatternProblem(`${shown(char)} isn't in the grammar`)
    }
    const code = this.character().charCodeAt(0)
    return [[code, code]]
  }

  // A class of ranges and characters. It can't be negated, hold another class or use Swift's
  // set operators (&& and ~~), and a dash is a character only first or last, so no engine reads
  // it differently.
  private characterClass(): [number, number][] {
    this.at += 1
    if (this.peek() === '^') throw new PatternProblem('a class can\'t be negated with "^"')
    const ranges: [number, number][] = []
    let first = true
    while (this.peek() !== ']') {
      const char = this.peek()
      if (char === undefined) throw new PatternProblem('a class is never closed with "]"')
      if (char === '[') throw new PatternProblem('a class can\'t hold "[" without a backslash')
      if ((char === '&' || char === '~') && this.peek(1) === char) {
        throw new PatternProblem(`a class can't hold "${char}${char}" without a backslash`)
      }
      if (char === '-' && !first && this.peek(1) !== ']') {
        throw new PatternProblem('a dash inside a class needs a backslash unless it comes first, ' +
          'comes last or makes a range')
      }
      const low = this.character().charCodeAt(0)
      let high = low
      if (this.peek() === '-' && this.peek(1) !== undefined && this.peek(1) !== ']') {
        if (char === '-' || this.peek(1) === '-') {
          throw new PatternProblem('a range can\'t start or end with a dash without a backslash')
        }
        this.at += 1
        high = this.character().charCodeAt(0)
        if (high < low) {
          const range = `${String.fromCharCode(low)}-${String.fromCharCode(high)}`
          throw new PatternProblem(`the range "${range}" runs backwards`)
        }
      }
      ranges.push([low, high])
      first = false
    }
    this.at += 1
    if (ranges.length === 0) throw new PatternProblem('a class needs at least one character')
    return ranges
  }

  private count(): PatternCount {
    if (this.peek() !== '{') return { min: 1, max: 1 }
    const end = this.pattern.indexOf('}', this.at)
    if (end === -1) throw new PatternProblem('a count is never closed with "}"')
    const body = this.pattern.slice(this.at + 1, end)
    this.at = end + 1
    if (/^[a-z][A-Za-z0-9]*$/.test(body)) {
      if (!this.limits.has(body)) throw new PatternProblem(`{${body}} doesn't name a range limit`)
      return { limit: body }
    }
    const numbers = /^(\d+)(?:,(\d+))?$/.exec(body)
    if (numbers === null) throw new PatternProblem(`{${body}} isn't a count`)
    const min = Number(numbers[1])
    const max = Number(numbers[2] ?? numbers[1])
    if (!Number.isSafeInteger(max) || max < 1 || min > max) {
      throw new PatternProblem(`{${body}} isn't a count from a lowest to a highest of 1 or more`)
    }
    return { min, max }
  }
}
