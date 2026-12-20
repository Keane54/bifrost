// Type tests of useStorage, which tsc checks in the module's own program rather than Node runs. A
// stored value takes its type from the default, widened, so a note that starts as '' can be saved
// as any string and a count that starts at 0 as any number, and an object keeps its shape. A type
// named in the call stays exactly as it's named. Every line marked to expect an error has to fail
// the check, or the test it's in fails.
import { expectTypeOf, test } from 'vitest'

import type { Json } from '../src/index.ts'
import { useStorage } from '../src/index.ts'

test('aStoredValueTakesItsTypeFromTheDefaultWidened', () => {
  const [note, saveNote] = useStorage('note', '')
  saveNote('A longer note')
  expectTypeOf(note).toEqualTypeOf<string>()
  const [count, setCount] = useStorage('count', 0)
  setCount(count + 1)
  const [shown, setShown] = useStorage('shown', false)
  setShown(!shown)
  const [prefs, setPrefs] = useStorage('prefs', { size: 2, tags: ['a'], open: true })
  setPrefs({ size: 3, tags: [], open: false })
  // @ts-expect-error The stored object keeps the default's shape, so size stays a number.
  setPrefs({ size: 'big', tags: [], open: false })
  expectTypeOf(prefs.size).toEqualTypeOf<number>()
})

test('aTypeNamedInTheCallStaysAsItsNamed', () => {
  const [view, setView] = useStorage<'list' | 'grid'>('view', 'list')
  setView('grid')
  // @ts-expect-error A union named in the call stays that union.
  setView('table')
  expectTypeOf(view).toEqualTypeOf<'list' | 'grid'>()
})

// A generic hook around useStorage names its type, as TypeScript can't match the widened V to V
// while V is generic.
test('aGenericHookAroundUseStorageNamesItsType', () => {
  // biome-ignore lint/correctness/noComponentHookFactories: tsc only checks it, never runs it
  function useSetting<V extends Json>(key: string, initial: V) {
    const [value, setValue] = useStorage<V>(key, initial)
    const reset = () => setValue(initial)
    return [value, reset] as const
  }
  // biome-ignore lint/correctness/noComponentHookFactories: tsc only checks it, never runs it
  function useUnnamedSetting<V extends Json>(key: string, initial: V) {
    const [value, setValue] = useStorage(key, initial)
    // @ts-expect-error With no type named, the setter takes the widened V, which V isn't.
    const reset = () => setValue(initial)
    return [value, reset] as const
  }
  // Named, the value keeps the hook's own type; unnamed, it's widened.
  expectTypeOf(useSetting('size', 2)[0]).toEqualTypeOf<2>()
  expectTypeOf(useUnnamedSetting('size', 2)[0]).toEqualTypeOf<number>()
})

// An empty array widens to never[], so it needs its type named.
test('anEmptyListNeedsItsTypeNamed', () => {
  const [items, setItems] = useStorage<string[]>('items', [])
  setItems(['a'])
  expectTypeOf(items).toEqualTypeOf<string[]>()
  const [guessed, setGuessed] = useStorage('guessed', [])
  // @ts-expect-error An unnamed empty array is never[], so nothing can go in it.
  setGuessed(['a'])
  expectTypeOf(guessed).toEqualTypeOf<never[]>()
})
