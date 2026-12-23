// The client an editor and a plain tsc see, with every call there. The module compiler swaps this
// file for one made from the module's minimums.
import type { SlackChannel, SlackPage } from './types.js'

export interface ModuleClient {
  readonly slack: SlackClient
}

export interface SlackClient {
  readonly channels: () => Promise<SlackChannel[]>
  readonly history: (channel: string) => Promise<SlackPage>
  readonly thread: (channel: string, ts: string) => Promise<SlackPage>
  readonly search: (query: string) => Promise<SlackPage>
}
