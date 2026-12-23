// The module framework: the building blocks a module's panels are made of, the renderer that
// draws them in Bifrost with Panels to draw only the open ones, and the client library for its
// calls, signals and hooks. The globals file gives a module's code the types of the few globals
// the host adds, and nothing more.
// biome-ignore-all assist/source/organizeImports: the SDK's modules load in this order
import './globals.ts'

export * from './blocks/generated/blocks.ts'
export type { Option, TextChild } from './blocks/component.ts'
export type { BlockType, IconName } from './blocks/schema.ts'
export { render } from './renderer/renderer.ts'
export { Panels } from './client/panels.ts'
export * from './client/index.ts'
