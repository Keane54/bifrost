// B3 prototype: the gate the supports and atRevision candidates kept from the comparison. A later
// option, one a call took after it came in, is typed Unavailable wherever the module can't count
// on it, so nothing can be passed for it, inline or through a variable, while leaving it out is
// always fine. It names what it stands for, so TypeScript's own error reads "Type 'string' is not
// assignable to type 'Unavailable<"slack.history", "cursor", 2>'", which the prototype's compiler
// layer reads the option from. withOptions, the chosen candidate, moved to never (its Gated is in
// b3-with-options.ts), as Unavailable stops its result fitting where the baseline's is asked for.
declare const unavailable: unique symbol

export interface Unavailable<Call extends string, Option extends string, Since extends number> {
  readonly [unavailable]: readonly [Call, Option, Since]
}

// A call's options O, with each later option in L that isn't one of P taking no value.
export type Gated<Call extends string, O, L, P extends keyof L> = {
  readonly [K in keyof O]?: K extends keyof L
    ? K extends P
      ? O[K]
      : Unavailable<Call, K & string, L[K] & number>
    : O[K]
}
