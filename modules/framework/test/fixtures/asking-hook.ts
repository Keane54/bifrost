// Has a check ask the main thread a question as it starts and wait for the answer, so a test can
// tell whether that thread is free while the check runs without timing anything. A free thread
// answers, however long a busy Mac takes to wake it. One the check itself is holding can't.
//
// dev.test.ts loads this into the check's worker with NODE_OPTIONS, where it wraps ModuleCompiler,
// and calls ask itself for a check on its own thread.
import { registerHooks } from 'node:module'
import { BroadcastChannel, isMainThread } from 'node:worker_threads'

export const channelName = 'bifrost-test-question'
export const answers = { none: 0, answered: 1, gaveUp: 2 } as const

// Whoever hears the question sets the first number and wakes the asker, unless it's given up.
export function ask(patience: number): void {
  const answer = new Int32Array(new SharedArrayBuffer(4))
  const channel = new BroadcastChannel(channelName)
  channel.postMessage(answer)
  Atomics.wait(answer, 0, answers.none, patience)
  Atomics.compareExchange(answer, 0, answers.none, answers.gaveUp)
  channel.close()
}

if (!isMainThread) {
  const real = '?bifrost-real'
  registerHooks({
    load(url, context, nextLoad) {
      if (!/\/build\/compiler\/index\.ts$/.test(url)) return nextLoad(url, context)
      const from = JSON.stringify(`${url}${real}`)
      const source = [
        `import { ModuleCompiler as Shared } from ${from}`,
        `import { ask } from ${JSON.stringify(import.meta.url)}`,
        `export * from ${from}`,
        'export class ModuleCompiler extends Shared {',
        '  async check(module, options) {',
        // Only there to stop a hang, inside the 30 seconds the test has.
        '    ask(20_000)',
        '    return super.check(module, options)',
        '  }',
        '}',
        '',
      ].join('\n')
      return { format: 'module', source, shortCircuit: true }
    },
  })
}
