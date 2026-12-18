// The expectations a B3 case file writes beside its lines, as "// expect: BF-CAP-001 cursor,
// TS2345", and the same short form of what the compiler found, so a test can hold one to the
// other line by line.
import type { B3Diagnostic } from './compiler.ts'

export function expectations(text: string): Map<number, string[]> {
  const found = new Map<number, string[]>()
  text.split('\n').forEach((line, place) => {
    const match = /\/\/ expect: (.+)$/.exec(line)
    if (match !== null)
      found.set(
        place + 1,
        (match[1] ?? '').split(', ').map(each => each.trim()),
      )
  })
  return found
}

export function shortForm(each: B3Diagnostic): string {
  return 'option' in each ? `${each.code} ${each.option}` : each.code
}

// What a check found in one file, in the same form.
export function foundIn(diagnostics: readonly B3Diagnostic[], file: string): Map<number, string[]> {
  const found = new Map<number, string[]>()
  for (const each of diagnostics) {
    if (each.file !== file || each.line === null) continue
    found.set(each.line, [...(found.get(each.line) ?? []), shortForm(each)])
  }
  return found
}
