// What the SDK does with Bifrost that the generated catalogue can't say: which calls each hook
// makes, and which permission a block needs before a press of it does anything, as a block makes no
// call. It's data and nothing else. The catalogue stays the one place that says which permission a
// call needs, so nothing here repeats that. The reference reads this for `bifrost-module inspect`,
// and it isn't exported from index.ts, so a module's bundle never holds it. access.test.ts holds
// the hooks to the calls they really make and the blocks to Bifrost's own Swift.
import type { BlockType } from '../blocks/schema.ts'
import type { SdkPath } from './generated/catalogue.ts'

// Each hook by name, with every call it can make, or none for one that only listens to Bifrost. A
// hook that's handed the call to make, as useCall will be, needs whatever that call needs, so it
// goes in a list of its own beside this one rather than in here with a guess.
export const hookCalls = {
  useDiscuss: ['bifrost.discuss'],
  useFocus: [],
  useModuleJob: ['bifrost.job'],
  useNotify: ['bifrost.notify'],
  usePanels: [],
  useRefresh: [],
  useSlack: ['bifrost.slack.history'],
  useSlackChannels: ['bifrost.slack.channels'],
  useSlackUser: ['bifrost.slack.user'],
  useStorage: ['bifrost.storage.get', 'bifrost.storage.set'],
} as const satisfies Readonly<Record<string, readonly SdkPath[]>>

// A permission a block needs, with the prop that brings the need, or no prop when the block always
// has it.
export interface BlockAccess {
  readonly permission: string
  readonly prop?: string
}

// Each block that needs one. Bifrost draws it off without the permission, and reads the permission
// again when the user presses it. Every other block only draws, or tells the module about a press.
export const blockAccess: { readonly [block in BlockType]?: readonly BlockAccess[] } = {
  DiscussButton: [{ permission: 'discuss' }],
  SourceLink: [
    { permission: 'open-links', prop: 'href' },
    { permission: 'slack-read', prop: 'slack' },
  ],
}
