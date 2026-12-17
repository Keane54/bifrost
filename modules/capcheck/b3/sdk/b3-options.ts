// B3 prototype: the types the argument-level candidates share. A later option, one a call took
// after it came in, is typed Unavailable wherever the module can't count on it, so nothing can be
// passed for it, inline or through a variable, while leaving it out is always fine. It plays the
// part `cursor?: never` was first tried for, and names what it stands for, so TypeScript's own
// error reads "Type 'string' is not assignable to type 'Unavailable<"slack.history", "cursor",
// 2>'" and the module compiler can say which call, option and revision it's about.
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
