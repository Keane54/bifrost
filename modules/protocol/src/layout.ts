// Laying out generated code within the repo's 100 columns: comments reflowed from a spec's doc
// lines, numbers with their thousands marked, and a long line broken at its first bracket the way
// each language's own code in the repo breaks one.

export const lineMost = 100

// The doc lines as one paragraph, reflowed into lines of up to room columns.
export function reflow(lines: readonly string[], room: number): string[] {
  const words = lines
    .join(' ')
    .split(/\s+/)
    .filter(word => word !== '')
  const out: string[] = []
  let line = ''
  for (const word of words) {
    if (line !== '' && line.length + 1 + word.length > room) {
      out.push(line)
      line = word
    } else {
      line = line === '' ? word : `${line} ${word}`
    }
  }
  if (line !== '') out.push(line)
  return out
}

// The doc lines as comment lines that fit at indent.
export const comment = (lines: readonly string[], indent: string): string[] =>
  reflow(lines, lineMost - indent.length - 3).map(line => `${indent}// ${line}`)

// The doc lines as a TypeScript doc comment at indent, on one line when they fit. Only this kind
// reaches a package's .d.ts, and so an editor's hover and the SDK's reference. The checker keeps
// anything that would end the comment, or read as one of its tags, out of a spec's docs. An empty
// line starts a new paragraph.
export function docComment(lines: readonly string[], indent: string): string[] {
  const [first, ...more] = paragraphs(lines).flatMap(each =>
    reflow(each, lineMost - indent.length - 7),
  )
  if (first === undefined) return []
  if (more.length === 0) return [`${indent}/** ${first} */`]
  const wrapped = paragraphs(lines).flatMap((each, place) => [
    ...(place === 0 ? [] : ['']),
    ...reflow(each, lineMost - indent.length - 3),
  ])
  return [
    `${indent}/**`,
    ...wrapped.map(line => (line === '' ? `${indent} *` : `${indent} * ${line}`)),
    `${indent} */`,
  ]
}

// The lines between each empty one, with none for a run of empty ones.
function paragraphs(lines: readonly string[]): string[][] {
  const found: string[][] = [[]]
  for (const line of lines) {
    if (line.trim() === '') found.push([])
    else found.at(-1)?.push(line)
  }
  return found.filter(each => each.length > 0)
}

// The name with "A" or "An" in front, as a comment that starts with a type's name reads it. A name
// that starts with U takes "A", as Usage does.
export function aOrAn(name: string): string {
  return `${/^[AEIO]/.test(name) ? 'An' : 'A'} ${name}`
}

// A whole number with an underscore between each group of three digits from 1,000, as the repo's
// Swift and TypeScript write them.
export function grouped(number: number): string {
  const text = String(Math.abs(number))
  if (!/^\d+$/.test(text) || text.length < 4) return String(number)
  const groups = text.replace(/\B(?=(\d{3})+(?!\d))/g, '_')
  return number < 0 ? `-${groups}` : groups
}

export type Style = 'swift' | 'ts'

// The line at indent, broken until every part fits. A line that's too long breaks after its first
// bracket that closes on the same line: Swift packs the contents onto the lines after it and keeps
// the closing bracket on the last, and TypeScript puts each item on a line of its own with the
// closing bracket under the line's start, as Prettier does. A string literal that still can't fit
// is split at a space and joined with +.
export function fit(line: string, indent: string, style: Style): string[] {
  if (indent.length + line.length <= lineMost) return [indent + line]
  const open = firstBracket(line)
  if (open === undefined) return splitString(line, indent, style)
  const { at, close } = open
  const head = line.slice(0, at + 1)
  const items = splitTop(line.slice(at + 1, close))
  const tail = line.slice(close)
  const inner = `${indent}${style === 'ts' ? '  ' : '    '}`
  if (items.length === 0) return [indent + line]
  if (style === 'ts') {
    const lines = [indent + head]
    for (const item of items) lines.push(...fit(`${item},`, inner, style))
    lines.push(...fit(tail, indent, style))
    return lines
  }
  // Swift: as many items on each line as fit, the closing bracket and the rest on the last.
  const lines = [indent + head]
  let current = ''
  items.forEach((item, place) => {
    const text = place === items.length - 1 ? `${item}${tail}` : `${item},`
    const joined = current === '' ? text : `${current} ${text}`
    if (inner.length + joined.length <= lineMost) {
      current = joined
      return
    }
    if (current !== '') lines.push(inner + current)
    if (inner.length + text.length <= lineMost) {
      current = text
    } else {
      lines.push(...fit(text, inner, style))
      current = ''
    }
  })
  if (current !== '') lines.push(inner + current)
  return lines
}

// Where a string, character or comment-free piece of code is, so brackets and commas inside a
// string literal don't count.
function scan(line: string, visit: (char: string, at: number, depth: number) => boolean): void {
  let depth = 0
  let quote: string | undefined
  for (let at = 0; at < line.length; at += 1) {
    const char = line[at]
    if (quote !== undefined) {
      if (char === '\\') at += 1
      else if (char === quote) quote = undefined
      continue
    }
    if (char === '"' || char === "'" || char === '`') {
      quote = char
      continue
    }
    if (visit(char, at, depth)) return
    if ('([{'.includes(char)) depth += 1
    else if (')]}'.includes(char)) depth -= 1
  }
}

// The first opening bracket at the top level whose closing bracket is on the line, as long as
// there's something between them.
function firstBracket(line: string): { at: number; close: number } | undefined {
  let found: { at: number; close: number } | undefined
  let start: number | undefined
  scan(line, (char, at, depth) => {
    if (depth === 0 && '([{'.includes(char) && start === undefined) start = at
    if (start !== undefined && depth === 1 && ')]}'.includes(char)) {
      if (at > start + 1) found = { at: start, close: at }
      else start = undefined
      return found !== undefined
    }
    return false
  })
  return found
}

// The parts of a bracket's contents between its top-level commas.
function splitTop(text: string): string[] {
  const parts: string[] = []
  let last = 0
  scan(text, (char, at, depth) => {
    if (char === ',' && depth === 0) {
      parts.push(text.slice(last, at).trim())
      last = at + 1
    }
    return false
  })
  const end = text.slice(last).trim()
  if (end !== '') parts.push(end)
  return parts
}

// A line that is, or ends in, one string literal too long for the room, split at spaces into
// literals joined with +. Anything else is left as it is for the line check to report.
function splitString(line: string, indent: string, style: Style): string[] {
  const match = /^(.*?)(["'])((?:\\.|(?!\2).)*)\2([,)]*)$/.exec(line)
  if (match === null) return [indent + line]
  const [, before, quote, body, after] = match
  const step = style === 'ts' ? '  ' : '    '
  const first = before.trim() === '' ? indent : `${indent}${step}`
  const literal = (text: string) => `${quote}${text}${quote}`
  const room = 100 - first.length - step.length - after.length - 6
  const pieces: string[] = []
  let piece = ''
  for (const word of body.split(/(?<= )/)) {
    if (piece !== '' && piece.length + word.length > room) {
      pieces.push(piece)
      piece = word
    } else {
      piece += word
    }
  }
  pieces.push(piece)
  const lines = before.trim() === '' ? [] : [indent + before.trimEnd()]
  if (pieces.length === 1) {
    return lines.length === 0 ? [indent + line] : [...lines, first + literal(body) + after]
  }
  if (style === 'swift') {
    lines.push(first + literal(pieces[0]))
    pieces.slice(1).forEach((text, place) => {
      const end = place === pieces.length - 2 ? after : ''
      lines.push(`${first}${step}+ ${literal(text)}${end}`)
    })
  } else {
    pieces.forEach((text, place) => {
      const end = place === pieces.length - 1 ? after : ' +'
      lines.push(`${place === 0 ? first : `${first}${step}`}${literal(text)}${end}`)
    })
  }
  return lines
}
