// Type tests of useStorage, which tsc checks in the module's own program rather than Node runs. A
// stored value takes its type from the default, widened, so a note that starts as '' can be saved
// as any string and a count that starts at 0 as any number, and an object keeps its shape. A type
// named in the call stays exactly as it's named. Every line marked to expect an error has to fail
// the check, or the test it's in fails.
import { useState } from 'react'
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

// Saving one thing and then another goes by the first one's answer.
test('aSaveSaysWhetherBifrostTookIt', async () => {
  const [, saveNote] = useStorage('note', '')
  const [, setView] = useStorage<'list' | 'grid'>('view', 'list')
  expectTypeOf(await saveNote('A longer note')).toEqualTypeOf<boolean>()
  if (await setView('grid')) await saveNote('')
  const all: boolean[] = await Promise.all([saveNote('a'), setView('list')])
  expectTypeOf(all).toEqualTypeOf<boolean[]>()
})

// In 1.7.0 a save gave a Promise<void>, so a module's own functions can be declared to give one,
// and a save still fits wherever 1.7.0's did.
test('aSaveFitsWhereAPromiseOfNothingIsWanted', () => {
  const stored: [string, (value: string) => Promise<void>, unknown] = useStorage('note', '')
  const [note, save] = useStorage<string>('note', '')
  function returned(value: string): Promise<void> {
    return save(value.trim())
  }
  async function returnedFromAsync(): Promise<void> {
    return save('')
  }
  const either = (): Promise<void> => (note ? save('') : Promise.resolve())
  const chained = (): Promise<void> => save('a').then(() => save('b'))
  const props: {
    readonly onSave: (value: string) => Promise<void>
    readonly onChange: (value: string) => void | Promise<void>
    readonly onPress: () => void
  } = { onSave: save, onChange: value => save(value), onPress: () => save('pressed') }
  expectTypeOf([stored, returned, returnedFromAsync, either, chained, props]).not.toBeAny()
})

// The boolean is there wherever nothing asks for less, however the save gets there.
test('aSaveGivesABooleanWhereNothingAsksForLess', async () => {
  const [, save] = useStorage('note', '')
  const trimmed = (value: string) => save(value.trim())
  expectTypeOf(await trimmed('a')).toEqualTypeOf<boolean>()
  expectTypeOf(await save('a').catch(() => false)).toEqualTypeOf<boolean>()
  expectTypeOf(await Promise.all(['a', 'b'].map(save))).toEqualTypeOf<boolean[]>()
  expectTypeOf(await Promise.all([save('a'), save('b')])).toEqualTypeOf<[boolean, boolean]>()
  const [shown, setShown] = useStorage('shown', false)
  setShown(!shown && (await save('a')))
  const typed: (value: string) => Promise<boolean> = save
  const [, setDone] = useState<boolean | null>(null)
  setDone(await save('a'))
  // @ts-expect-error A save can be refused, so it's never only true.
  const kept: Promise<true> = save('a')
  // @ts-expect-error The same goes for one that's been awaited.
  const taken: true = await save('a')
  const [, setTaken] = useState<true | null>(null)
  // @ts-expect-error And for a state that only holds true.
  setTaken(await save('a'))
  // @ts-expect-error A save never gives a string.
  const text: Promise<string> = save('a')
  expectTypeOf([typed, kept, taken, text]).not.toBeAny()
})
