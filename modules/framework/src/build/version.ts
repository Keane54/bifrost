// A module's version as Bifrost reads it (ModuleVersion.parse in ModuleVersion.swift):
// MAJOR.MINOR.PATCH, each up to six digits with no leading zero, then optionally "-" and
// dot-separated pre-release identifiers of ASCII letters, digits and hyphens, 40 characters in all
// and no "+" build part. An identifier can't be empty, and one that's all digits can't have a
// leading zero either, so each version has only one way to be written.

/** A module's version, taken apart. */
export interface Version {
  /** The first number. */
  readonly major: number
  /** The second. */
  readonly minor: number
  /** The third. */
  readonly patch: number
  /** What's after the `-`, split at each dot, and empty for a release. */
  readonly prerelease: readonly string[]
}

// The caps on a version's text, which a test holds to the Swift.
export const versionRules = Object.freeze({ maxLength: 40, maxPartDigits: 6 })

// Digits only, and no leading zero unless it's the one digit 0.
const isNumber = (part: string) => /^(?:0|[1-9][0-9]*)$/.test(part)

/** Takes a version apart, or gives `null` for one Bifrost wouldn't take. */
export function parseVersion(text: string): Version | null {
  // Every character is plain ASCII, so the length is the Swift's byte count.
  if (text.length > versionRules.maxLength || !/^[0-9A-Za-z.-]*$/.test(text)) return null
  const dash = text.indexOf('-')
  const core = (dash < 0 ? text : text.slice(0, dash)).split('.')
  if (core.length !== 3) return null
  const numbers: number[] = []
  for (const part of core) {
    if (part.length > versionRules.maxPartDigits || !isNumber(part)) return null
    numbers.push(Number(part))
  }
  const prerelease = dash < 0 ? [] : text.slice(dash + 1).split('.')
  for (const identifier of prerelease) {
    if (identifier === '' || (/^[0-9]+$/.test(identifier) && !isNumber(identifier))) return null
  }
  const [major = 0, minor = 0, patch = 0] = numbers
  return { major, minor, patch, prerelease }
}

/** Whether a release's tag is the version, with or without a `v` in front. */
// Nothing else will do, which is how Bifrost reads a release's tag (ModuleVersion.fromTag). A
// version has only one way to be written, so that's the same as the tag's version being equal to
// this one.
export function checkTag(tag: string, version: string): boolean {
  return parseVersion(version) !== null && (tag === version || tag === `v${version}`)
}
