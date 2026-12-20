// Changes to a JSON or JSONC text made where the compiler's layout says things are, so every byte
// a remedy doesn't mean to change, comments, key order and spacing included, stays as it was. A new
// member takes the spacing of the members around it: on a line of its own at their indentation
// when they're on lines of their own, with the line break the text already uses, and after a space
// when they share a line.
import type { JsonMemberLayout, JsonObjectLayout, JsonRange } from '../build/compiler/index.ts'
import type { TextEdit } from './files.ts'

// The last member of the name, as JSON.parse keeps the last of two.
export function memberOf(object: JsonObjectLayout, name: string): JsonMemberLayout | undefined {
  return object.members.findLast(member => member.name === name)
}

// The edit that puts a value in place of a member's.
export function replaceValue(member: JsonMemberLayout, value: string): TextEdit {
  return { start: member.value.start, end: member.value.end, text: value }
}

// The edits that take out every member with one of the names. Each member's own removal reaches
// the comma before it when it's the last, which is the comma after the member before, so when that
// member goes too the two overlap, and they're joined into one. When the members at the end all go,
// the comma after the last member that stays goes as well, unless the object had a trailing comma,
// which it keeps. Two stretches with only spaces between them on one line go as one, so no gap of
// two spaces is left where a member was.
export function removeMembers(
  text: string,
  object: JsonObjectLayout,
  names: readonly string[],
): TextEdit[] {
  const { members } = object
  const gone = members.map(member => names.includes(member.name))
  const ranges: JsonRange[] = members.flatMap((member, index) =>
    gone[index] === true ? member.removal : [],
  )
  if (ranges.length === 0) return []
  let kept = members.length
  while (kept > 0 && gone[kept - 1] === true) kept -= 1
  const last = members[members.length - 1]
  const before = members[kept - 1]
  if (kept < members.length && last?.comma === undefined && before?.comma !== undefined) {
    ranges.push({ start: before.comma, end: before.comma + 1 })
  }
  ranges.sort((one, other) => one.start - other.start || one.end - other.end)
  const joined: JsonRange[] = []
  for (const range of ranges) {
    const previous = joined[joined.length - 1]
    const between = previous === undefined ? '\n' : text.slice(previous.end, range.start)
    if (previous !== undefined && (range.start <= previous.end || /^[ \t]+$/.test(between))) {
      joined[joined.length - 1] = { start: previous.start, end: Math.max(previous.end, range.end) }
    } else {
      joined.push(range)
    }
  }
  return joined.map(({ start, end }) => ({ start, end, text: '' }))
}

// The edit that adds a member to an object, before the member at index or after the last.
export function insertMember(
  text: string,
  object: JsonObjectLayout,
  name: string,
  value: string,
  index = object.members.length,
): TextEdit {
  const member = `${JSON.stringify(name)}: ${value}`
  const { members } = object
  if (members.length === 0) {
    return { start: object.start + 1, end: object.end - 1, text: ` ${member} ` }
  }
  const separator = separatorIn(text, object)
  const before = members[index]
  if (before !== undefined) {
    return { start: before.start, end: before.start, text: `${member},${separator}` }
  }
  const last = members[members.length - 1]
  const at = last === undefined ? object.start + 1 : last.end
  return { start: at, end: at, text: `,${separator}${member}` }
}

// The edit that adds an element to the end of an array value.
export function appendElement(text: string, member: JsonMemberLayout, value: string): TextEdit {
  const { elements = [] } = member.value
  const last = elements[elements.length - 1]
  if (last === undefined) {
    return { start: member.value.start + 1, end: member.value.end - 1, text: value }
  }
  const first = elements[0] ?? last
  const multiline = text.slice(member.value.start, first.start).includes('\n')
  const separator = multiline ? `${lineBreakIn(text)}${indentOf(text, first.start)}` : ' '
  return { start: last.end, end: last.end, text: `,${separator}${value}` }
}

// What goes between two members: a line break and their indentation when the first member sits on
// a line of its own, or else a space.
function separatorIn(text: string, object: JsonObjectLayout): string {
  const first = object.members[0]
  if (first === undefined) return ' '
  const onItsOwnLine = text.slice(object.start, first.start).includes('\n')
  return onItsOwnLine ? `${lineBreakIn(text)}${indentOf(text, first.start)}` : ' '
}

// The line break a text uses, going by its first, so a new line in a CRLF file gets CRLF.
function lineBreakIn(text: string): string {
  const at = text.indexOf('\n')
  return at > 0 && text[at - 1] === '\r' ? '\r\n' : '\n'
}

// The space before a position on its line.
function indentOf(text: string, at: number): string {
  const lineStart = text.lastIndexOf('\n', at - 1) + 1
  return /^[ \t]*/.exec(text.slice(lineStart, at))?.[0] ?? ''
}
