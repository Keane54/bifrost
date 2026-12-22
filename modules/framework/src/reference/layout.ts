// How inspect's answers are laid out as text: rows of a label and what it says, wrapped at a
// hundred columns, in ASCII whatever a doc holds.
const wide = 100

export function wrap(text: string, indent: string, first = indent): string {
  const lines: string[] = []
  let line = first
  let bare = true
  // Names in a row have two spaces between them, which stay as they are.
  for (const [, space = '', word = ''] of text.matchAll(/(\s*)(\S+)/g)) {
    const gap = space === '  ' ? space : ' '
    if (!bare && line.length + gap.length + word.length > wide) {
      lines.push(line)
      line = indent
      bare = true
    }
    line += bare ? word : `${gap}${word}`
    bare = false
  }
  // A word longer than a line, such as a type with no spaces in it, is cut where the line ends.
  return [...lines, line]
    .flatMap(each => each.match(new RegExp(`.{1,${wide}}`, 'g')) ?? [])
    .join('\n')
}

export type Row = readonly [string, string | readonly string[]]

// Rows under one label width. A row with several values has one to a line, under the label once.
export function rows(all: readonly Row[], least = 8): string {
  const width = Math.max(least, ...all.map(([label]) => label.length)) + 2
  return all
    .flatMap(([label, value]) =>
      (typeof value === 'string' ? [value] : value).map((each, index) =>
        wrap(each, ' '.repeat(width), (index === 0 ? label : '').padEnd(width)),
      ),
    )
    .join('\n')
}

// Columns as wide as their longest cell, with the last one wrapped under itself.
export function table(cells: readonly (readonly string[])[]): string {
  const count = Math.max(0, ...cells.map(row => row.length))
  const widths = Array.from({ length: count - 1 }, (_, column) =>
    Math.max(...cells.map(row => row[column]?.length ?? 0)),
  )
  return cells
    .map(row => {
      const start = widths.map((width, column) => `${(row[column] ?? '').padEnd(width)}  `).join('')
      return wrap(row[count - 1] ?? '', ' '.repeat(start.length), start).trimEnd()
    })
    .join('\n')
}

// Names as a sentence has them: a, b and c.
export function listed(names: readonly string[], last = 'and'): string {
  if (names.length < 2) return names.join('')
  return `${names.slice(0, -1).join(', ')} ${last} ${names.at(-1)}`
}

export const ascii = (text: string) =>
  text.replace(/[^\n -~]/g, char => `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`)
