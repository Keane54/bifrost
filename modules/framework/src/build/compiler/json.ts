// Where things are in a JSON or JSONC text, such as a module's manifest or its own tsconfig, as the
// compiler's own parser finds them, comments and trailing commas included, so a caller that
// changes one setting can leave every other byte as it was without a JSON reader of its own.
// Offsets count UTF-16 code units, as JavaScript's strings do, into the text without any byte
// order mark it was saved with.

export interface JsonRange {
  readonly start: number
  readonly end: number
}

// An object, from its { to just past its }, with its members in the order they're written.
export interface JsonObjectLayout extends JsonRange {
  readonly members: readonly JsonMemberLayout[]
}

// A member, from its name to the end of its value.
export interface JsonMemberLayout extends JsonRange {
  readonly name: string
  readonly value: JsonValueLayout
  // Where the comma after it is, when one follows it, past any space and comments.
  readonly comma?: number
  // What taking the member out on its own removes: the member, the comma that separates it from
  // the member after it or, for the last, before it, and its line when nothing else is on it, so
  // the members around it, and every comment, stay as they were. Taking out several is a matter of
  // their removals together and, when the last ones all go, the comma after the last that stays.
  readonly removal: readonly JsonRange[]
}

// A value, with what's in it when it's an object or an array.
export interface JsonValueLayout extends JsonRange {
  readonly object?: JsonObjectLayout
  readonly elements?: readonly JsonRange[]
}
