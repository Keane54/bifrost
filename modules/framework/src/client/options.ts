// withOptions, which a generated call gets when some of its options came after it, so a Bifrost
// that has the call may not take them. The call's own type leaves out the ones the framework
// baseline doesn't have yet, and call.withOptions('cursor') hands back the same call typed to take
// cursor when the host's inventory lists it for that call, or undefined when it doesn't, so a
// module tests for an option the way it tests for a call. It names every option that came after
// the call, whatever the baseline, so a guard a module wrote keeps compiling, and keeps working,
// once the baseline has the option, when every host takes it and the call takes it directly too.
// Each generated call closes over its own wire name and the host's support, so there's no
// registry, and asking makes no call. Like everything else in the client it's advice: Heimdall
// checks every call again.

// A call's options O, with each option in G, the later ones the baseline doesn't have yet, that
// isn't one of P typed never, so nothing can be passed for it, inline or through a variable, while
// leaving it out is always fine. never is what lets the call withOptions hands back fit wherever
// the call's own type is asked for: an options type that takes nothing for cursor goes into one
// that takes a string for it, so a call that takes cursor can stand in for one that doesn't, and a
// named type in its place would refuse that. Each option keeps whether it's needed, so a call's
// { } group with a needed member still needs it. The generated call's type is an intersection of
// the call and its withOptions, rather than an interface, as TypeScript compares two instances of
// one interface, or one plain alias, by P alone, which would refuse 'cursor' where never is asked
// for.
export type Gated<O, G extends PropertyKey, P extends PropertyKey> = {
  readonly [K in keyof O]: K extends G ? (K extends P ? O[K] : never) : O[K]
}

// The later options every branch of A certainly asks for, each as one literal, so a name typed
// 'cursor' | 'since', a union of tuples or a plain string[] never unlocks more than all of them
// ask for.
export type Requested<L extends string, A extends readonly L[]> = {
  [K in L]: (
    A extends unknown
      ? true extends { [I in keyof A]: [A[I]] extends [K] ? true : false }[number]
        ? true
        : false
      : never
  ) extends true
    ? K
    : never
}[L]

// Gives made, a generated call, its withOptions, typed as T. takes says whether the host takes an
// option on this call. withOptions hands back the same function, so the call it gives sends
// exactly the args it's given, once, and can be asked again for another option.
export function withOptions<T extends (...args: never[]) => unknown>(
  made: (...args: Parameters<T>) => ReturnType<T>,
  takes: (option: string) => boolean,
): T {
  const options = (...names: unknown[]) =>
    names.every(name => typeof name === 'string' && takes(name)) ? withMember : undefined
  const withMember: object = Object.assign(made, { withOptions: options })
  return Object.freeze(withMember) as T
}
