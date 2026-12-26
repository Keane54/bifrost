import { type OpenOptions, openModule, refuse } from '@bifrost-modules/module-framework/testing'
import { expect, test } from 'vitest'

const minute = 60_000

// Starts the module with a Bifrost whose usage the test can change as it goes: a percentage for the
// 5-hour window, null for none read yet, or 'failing' to refuse the call.
const watch = async (used: number | null | 'failing', options: OpenOptions = {}) => {
  const bifrost = { used, resetsAt: null as number | null }
  const run = await openModule({
    answers: {
      'usage.get': (_args, context) => {
        if (bifrost.used === 'failing') return refuse('call-failed')
        if (bifrost.used === null) return null
        return {
          source: 'account',
          updatedAt: context.now(),
          fiveHour: { usedPercent: bifrost.used, resetsAt: bifrost.resetsAt },
          sevenDay: null,
        }
      },
    },
    ...options,
  })
  const count = (name: string) => run.calls.filter(call => call.name === name).length
  return { run, bifrost, count }
}

test('shows the sample', async () => {
  const run = await openModule()
  expect(run.find('Stat', '5-hour usage').props.value).toBe('42%')
  expect(run.find('Stat', '7-day usage').props.value).toBe('86%')
  run.find('Badge', 'Reached 80%')
  expect(run.refusals).toEqual([])
})

test('checks every minute while the panel is open, and never after it closes', async () => {
  const { run, bifrost, count } = await watch(10)
  bifrost.used = 20
  await run.advance(minute)
  expect(run.find('Stat').props.value).toBe('20%')
  expect(count('usage.get')).toBe(2)

  run.signal('panels', [])
  await expect(run.advance(60 * minute)).rejects.toThrow('its last panel closed')
  expect(count('usage.get')).toBe(2)
  expect(run.tree()).toEqual([])
})

test('notifies once when usage reaches the level', async () => {
  const { run, bifrost, count } = await watch(70)
  bifrost.used = 82
  await run.advance(3 * minute)
  expect(run.calls.filter(({ name }) => name === 'notify')).toEqual([
    {
      name: 'notify',
      args: { title: '5-hour usage is at 82%', body: 'You asked to know at 80%.' },
    },
  ])
  run.find('Badge', 'Reached 80%')

  // The window starts again and fills up once more.
  bifrost.used = 5
  await run.advance(minute)
  bifrost.used = 90
  await run.advance(minute)
  expect(count('notify')).toBe(2)
})

// Bifrost shows an older reading while it can't get a new one, and then the new one comes back.
test('says nothing again about a level in the same window', async () => {
  const { run, bifrost, count } = await watch(70)
  const read = async (used: number, resetsAt: number) => {
    Object.assign(bifrost, { used, resetsAt })
    await run.advance(minute)
  }
  const ends = 1_800_000_000_000
  await read(82, ends)
  expect(count('notify')).toBe(1)
  await read(74, ends - minute)
  await read(83, ends + minute)
  expect(count('notify')).toBe(1)

  // Another level is news, and so is the next window.
  run.press(run.find('Segmented'), 'onChange', '95')
  await read(96, ends)
  expect(count('notify')).toBe(2)
  await read(3, ends + 300 * minute)
  await read(97, ends + 300 * minute)
  expect(count('notify')).toBe(3)
})

test('stays quiet when it opens past the level, or the user picks a lower one', async () => {
  const { run, count } = await watch(82)
  run.press(run.find('Segmented'), 'onChange', '50')
  await run.advance(minute)
  run.find('Badge', 'Reached 50%')
  expect(count('notify')).toBe(0)
})

test('keeps the level the user picks', async () => {
  const first = await openModule()
  first.press(first.find('Segmented'), 'onChange', '95')
  await first.settle()

  const second = await openModule({ after: first })
  expect(second.find('Segmented').props.value).toBe('95')
})

test('works without notifications', async () => {
  const { run, bifrost } = await watch(70, { denied: ['notify'] })
  bifrost.used = 82
  await run.advance(minute)
  run.find('Badge', 'Reached 80%')
  expect(run.errors).toEqual([])
  bifrost.used = 83
  await run.advance(minute)
  expect(run.find('Stat').props.value).toBe('83%')
})

test('carries on after a failed check', async () => {
  const { run, bifrost } = await watch('failing')
  run.find('ErrorLine', "Couldn't check your usage")

  bifrost.used = 30
  await run.advance(minute)
  expect(run.find('Stat').props.value).toBe('30%')
  expect(() => run.find('ErrorLine')).toThrow()

  bifrost.used = 'failing'
  await run.advance(minute)
  run.find('ErrorLine', "Couldn't check your usage")
  expect(run.find('Stat').props.value).toBe('30%')

  bifrost.used = 31
  run.press(run.find('Button', 'Try now'))
  await run.settle()
  expect(run.find('Stat').props.value).toBe('31%')
})

test("says when it's loading, and when there's no usage yet", async () => {
  const waiting = await openModule({ answers: { 'usage.get': () => new Promise(() => {}) } })
  waiting.find('Loading')

  const { run, bifrost } = await watch(null)
  run.find('EmptyState', 'No usage to show yet')
  bifrost.used = 10
  await run.advance(minute)
  run.find('Stat', '5-hour usage')
})

test("says when it isn't allowed to read usage", async () => {
  const { run } = await watch(10, { denied: ['read-usage'] })
  run.find('EmptyState', "isn't allowed to see your plan usage")
})
