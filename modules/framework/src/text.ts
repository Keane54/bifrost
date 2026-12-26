// The characters Heimdall refuses in any text a module sends (isUnsafeInText in Bifrost): C0 and
// C1 with DEL, the line and paragraph separators, the bidi controls and marks, and the
// default-ignorable characters that show nothing. LF and tab are in C0, but a text that can hold
// lines keeps them. The ranges are in the order the Swift lists them, each from and to a code
// point, both included.
export const hiddenRanges: readonly (readonly [number, number])[] = [
  [0x00, 0x1f],
  [0x7f, 0x9f],
  [0x00ad, 0x00ad],
  [0x034f, 0x034f],
  [0x061c, 0x061c],
  [0x115f, 0x115f],
  [0x1160, 0x1160],
  [0x17b4, 0x17b5],
  [0x180e, 0x180e],
  [0x200b, 0x200b],
  [0x200e, 0x200f],
  [0x2028, 0x2029],
  [0x202a, 0x202e],
  [0x2060, 0x206f],
  [0x3164, 0x3164],
  [0xfeff, 0xfeff],
  [0xffa0, 0xffa0],
  [0xfff9, 0xfffb],
  [0x1bca0, 0x1bca3],
  [0x1d173, 0x1d17a],
  [0xe0000, 0xe007f],
]

export function isHidden(codePoint: number): boolean {
  return hiddenRanges.some(([from, to]) => codePoint >= from && codePoint <= to)
}

const LF = 0x0a
const TAB = 0x09
const REPLACEMENT = '\u{FFFD}'

// The text with every hidden character taken out. LF and tab stay when lines is true, and
// otherwise each becomes a space, so two words on either side of a line break stay two words.
// Bifrost's own cleanText (HiddenCharacters.swift) drops them instead, and that's on purpose, as
// the plan asks for the space here, so please don't bring this one in line with it.
//
// A lone surrogate becomes U+FFFD, as toWellFormed would make it. JSON.stringify writes one as a
// \u escape that Bifrost's JSON decoder refuses, which would lose the whole batch, and U+FFFD is
// one UTF-16 unit too, so a text cut to its cap stays within it. A Swift string can't hold a lone
// surrogate at all, which is why Bifrost's cleanText has nothing like this.
export function cleanText(text: string, lines: boolean): string {
  let clean = ''
  // The string iterator yields a pair as one character, so a surrogate it yields on its own is a
  // lone one.
  for (const character of text) {
    const code = character.codePointAt(0) ?? 0
    if (code === LF || code === TAB) clean += lines ? character : ' '
    else if (code >= 0xd800 && code <= 0xdfff) clean += REPLACEMENT
    else if (!isHidden(code)) clean += character
  }
  return clean
}
