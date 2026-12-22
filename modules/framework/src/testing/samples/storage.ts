// Sample mode's answers for storage.json's calls (StorageSamples.swift): a storage in memory that
// starts from the sample's top-level storage values and lasts for the run, so nothing reaches the
// module's real storage. It keeps the real storage's cap, measured the same way, so a module that
// fills its storage here fills it for real too.
import { Buffer } from 'node:buffer'
import type { Json } from '../../client/calls.ts'
import { BifrostCallError } from '../../client/calls.ts'
import { storageLimits } from '../../client/generated/storage.ts'
import type { StorageParsedCall } from '../generated/storage.ts'
import { storageRefusalTexts } from '../generated/storage.ts'

type JsonObject = { [key: string]: Json }

// The answers of one run, from the sample's storage values as the sample check took them. A get
// gives the stored value or null, and a set that would take the values past the cap, storageBytes
// unless the run plays a Bifrost with another, throws storage-full and changes nothing.
export function storageSampleAnswers(
  values: JsonObject,
): (call: StorageParsedCall, cap?: number) => Json {
  const storage = new SampleStorage(values)
  return (call, cap = storageLimits.storageBytes) => {
    if (call.name === 'storage.get') return storage.get(call.key)
    if (!storage.set(call.key, call.value, cap)) {
      throw new BifrostCallError('storage-full', storageRefusalTexts['storage-full'])
    }
    return null
  }
}

// The run's storage, measured as Bifrost measures the real one: each entry is its key and value as
// compact JSON with a colon between, and the values together are those entries inside braces with
// a comma between each, which can't go over the cap.
class SampleStorage {
  private readonly values = new Map<string, Json>()
  private readonly sizes = new Map<string, number>()
  private entryBytes = 0

  constructor(values: JsonObject) {
    for (const [key, value] of Object.entries(values)) {
      if (value !== null) this.put(key, value, entrySize(key, value))
    }
  }

  get(key: string): Json {
    return this.values.get(key) ?? null
  }

  // A null value removes the key. A value that would take the values past the cap changes
  // nothing, and gives false.
  set(key: string, value: Json, cap: number): boolean {
    const old = this.sizes.get(key)
    if (value === null) {
      if (old !== undefined) {
        this.values.delete(key)
        this.sizes.delete(key)
        this.entryBytes -= old
      }
      return true
    }
    const size = entrySize(key, value)
    const count = this.values.size + (old === undefined ? 1 : 0)
    const total = totalBytes(this.entryBytes - (old ?? 0) + size, count)
    if (total > cap) return false
    this.entryBytes -= old ?? 0
    this.put(key, value, size)
    return true
  }

  private put(key: string, value: Json, size: number) {
    this.values.set(key, value)
    this.sizes.set(key, size)
    this.entryBytes += size
  }
}

const bytes = (value: Json) => Buffer.byteLength(JSON.stringify(value), 'utf8')

function entrySize(key: string, value: Json): number {
  return bytes(key) + 1 + bytes(value)
}

function totalBytes(entries: number, count: number): number {
  return 2 + entries + Math.max(0, count - 1)
}
