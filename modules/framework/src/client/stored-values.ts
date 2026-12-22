// What useStorage shows, one value for each key, which every component that uses the key reads and
// saves through, so they never disagree. A key's value is loaded when the first component shows it
// and let go once the last has gone, so the next one loads it afresh, which also picks up a set the
// module made with bifrost.storage itself in between. A load Bifrost turned away is asked for
// again, as until one is answered nobody knows what a save would replace.
import type { BifrostCallError, Json } from './calls.ts'
import { bifrost } from './calls.ts'
import { retryWait, wasUnasked } from './refusals.ts'
import { onSignal } from './signals.ts'

export interface StoredValue {
  // undefined when there's nothing stored, or nothing yet, where each caller has its own initial.
  readonly value: Json | undefined
  readonly loading: boolean
  readonly error: BifrostCallError | null
}

const nothingYet: StoredValue = { value: undefined, loading: true, error: null }

class StoredKey {
  now: StoredValue = nothingYet
  // Whether the value is known or a load is on its way.
  private loaded = false
  // Stops a refused load being asked for again, which Refresh does, and after some refusals time.
  stop = () => {}
  // Each load and save takes the next number. taken is what Bifrost holds as far as we know, from
  // the newest call that said so, which takenBy numbers, so a late answer to an older one never
  // replaces it.
  private latest = 0
  // The newest save's own number, as a load since then takes the next one.
  private newestSave = 0
  private taken: Json | undefined
  private takenBy = 0
  // The saves Bifrost hasn't answered, oldest first, by their numbers.
  private readonly saving = new Map<number, Json>()
  private readonly listeners = new Set<() => void>()
  private readonly key: string

  constructor(key: string) {
    this.key = key
  }

  get idle() {
    return this.listeners.size === 0 && this.saving.size === 0
  }

  subscribe(changed: () => void): () => void {
    this.listeners.add(changed)
    if (!this.loaded) this.load()
    return () => {
      this.listeners.delete(changed)
      // Another component can take over in the same turn, such as one with a new React key, and it
      // carries on with the value.
      Promise.resolve().then(() => forget(this.key, this))
    }
  }

  private readonly load = () => {
    this.stop()
    this.loaded = true
    const mine = ++this.latest
    if (!this.now.loading) this.show({ loading: true, error: null })
    bifrost.storage.get(this.key).then(
      found => {
        this.take(mine, found ?? undefined)
        this.show({ loading: false })
      },
      error => {
        // A save Bifrost has taken since says what's stored.
        if (mine < this.takenBy) return
        this.loaded = false
        // The next component to show the key loads it.
        if (!this.listeners.size) return
        const off = onSignal('refresh', this.load)
        const timer = wasUnasked(error) ? setTimeout(this.load, retryWait) : undefined
        this.stop = () => {
          off()
          clearTimeout(timer)
        }
        if (timer === undefined) this.show({ loading: false, error })
      },
    )
  }

  // Shows the value at once, and says whether Bifrost took this save, whatever a newer one has done
  // since. Only the newest save's refusal goes in error, as an older one's has been saved over
  // anyway.
  async save(value: Json): Promise<boolean> {
    const mine = ++this.latest
    this.newestSave = mine
    this.saving.set(mine, value)
    this.show({ error: null })
    let took = true
    try {
      await bifrost.storage.set(this.key, value)
      this.saving.delete(mine)
      this.take(mine, value)
      this.stop()
      this.loaded = true
      this.show({ loading: false })
    } catch (error) {
      took = false
      this.saving.delete(mine)
      this.show(mine === this.newestSave ? { error: error as BifrostCallError } : {})
    }
    forget(this.key, this)
    return took
  }

  private take(mine: number, value: Json | undefined) {
    if (mine < this.takenBy) return
    this.taken = value
    this.takenBy = mine
  }

  // Tells every component when something has changed. The value is the newest save still on its
  // way, unless Bifrost has already taken a newer one, and otherwise what Bifrost holds.
  private show(change: Partial<StoredValue>) {
    let value = this.taken
    for (const [mine, saving] of this.saving) if (mine > this.takenBy) value = saving
    const last = this.now
    this.now = { ...last, ...change, value }
    const same =
      Object.is(last.value, value) &&
      last.loading === this.now.loading &&
      last.error === this.now.error
    if (same) this.now = last
    else for (const changed of [...this.listeners]) changed()
  }
}

const keys = new Map<string, StoredKey>()

function keyOf(key: string): StoredKey {
  const held = keys.get(key) ?? new StoredKey(key)
  keys.set(key, held)
  return held
}

// Lets a key go once nothing shows it and no save is on its way.
function forget(key: string, held: StoredKey) {
  if (!held.idle) return
  held.stop()
  if (keys.get(key) === held) keys.delete(key)
}

export const storedValue = (key: string): StoredValue => keys.get(key)?.now ?? nothingYet

export const watchStored = (key: string, changed: () => void): (() => void) =>
  keyOf(key).subscribe(changed)

export const saveStored = (key: string, value: Json): Promise<boolean> => keyOf(key).save(value)
