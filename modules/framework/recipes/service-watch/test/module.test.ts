import { type OpenOptions, openModule, refuse } from '@bifrost-modules/module-framework/testing'
import { expect, test } from 'vitest'

type Run = Awaited<ReturnType<typeof openModule>>
type Levels = Record<string, 'none' | 'minor' | 'major' | 'critical' | 'maintenance' | 'unknown'>

const minute = 60_000

// Starts the module with a Bifrost whose services the test can change as it goes, each a name with
// its level, or 'failing' to refuse the check. A service's id is its name in capitals.
const watch = async (levels: Levels, options: OpenOptions = { sample: { version: 1 } }) => {
  const bifrost: { levels: Levels | 'failing' } = { levels }
  const run = await openModule({
    ...options,
    answers: {
      'serviceStatus.get': (_args, context) => {
        if (bifrost.levels === 'failing') return refuse('call-failed')
        return Object.entries(bifrost.levels).map(([name, level]) => ({
          id: name.toUpperCase(),
          name,
          level,
          since: null,
          checkedAt: context.now(),
          incidents: [{ name: 'Slow', impact: 'minor', status: 'identified', startedAt: null }],
        }))
      },
      ...options.answers,
    },
  })
  // The next check, five minutes on unless the test picks another setting.
  const next = async (levels: Levels | 'failing', minutes = 5) => {
    bifrost.levels = levels
    await run.advance(minutes * minute)
  }
  return { run, bifrost, next }
}

const press = async (run: Run, button: string) => {
  run.press(run.find('Button', button))
  await run.settle()
}
const pick = async (run: Run, setting: string, value: string) => {
  run.press(run.find('Segmented', setting), 'onChange', value)
  await run.settle()
}
const args = (run: Run, call: string) =>
  run.calls.filter(({ name }) => name === call).map(each => each.args)
const told = (run: Run) => args(run, 'notify').map(each => (each as { title: string }).title)

test('shows the sample', async () => {
  const run = await openModule()
  for (const words of ['Major outage', 'Operational', 'Maintenance']) run.find('Badge', words)
  run.find('Text', 'Muted')
  expect(run.refusals).toEqual([])
})

test('opens the details under a service, and closes them with the same button', async () => {
  const run = await openModule()
  expect(() => run.find('Card')).toThrow()
  await press(run, 'Details, Example API')
  run.find('Card', 'Requests are timing out')
  run.find('Text', 'investigating, since ')
  await press(run, 'Close, Example API')
  expect(() => run.find('Card')).toThrow()
  expect(run.refusals).toEqual([])
})

test('goes on checking while the settings show', async () => {
  const { run, next } = await watch({ api: 'none' })
  await press(run, 'Settings')
  expect(() => run.find('Badge')).toThrow()
  await next({ api: 'major' })
  expect(told(run)).toEqual(['api: Major outage'])

  await press(run, 'Close')
  run.find('Badge', 'Major outage')
  expect(args(run, 'serviceStatus.get')).toHaveLength(2)
})

test('notifies once when a service gets worse and reaches the level', async () => {
  const { run, next } = await watch({ api: 'none', web: 'none' })
  await next({ api: 'minor', web: 'none' })
  expect(told(run)).toEqual([])
  await next({ api: 'major', web: 'none' })
  await next({ api: 'major', web: 'none' })
  expect(args(run, 'notify')).toEqual([{ title: 'api: Major outage', body: 'Slow' }])

  // Better isn't news, and worse again is.
  await next({ api: 'minor', web: 'critical' })
  await next({ api: 'critical', web: 'critical' })
  expect(told(run).slice(1)).toEqual(['web: Critical outage', 'api: Critical outage'])
})

test('says nothing again about an outage after a check with no data', async () => {
  const { run, next } = await watch({ api: 'none' })
  await next({ api: 'major' })
  await next({ api: 'unknown' })
  await next({ api: 'major' })
  expect(told(run)).toEqual(['api: Major outage'])
})

test('stays quiet about what it has nothing to compare with', async () => {
  const { run, next } = await watch({ api: 'critical', web: 'unknown' })
  await next({ api: 'critical', web: 'major', docs: 'critical' })
  expect(told(run)).toEqual([])
})

test('stays quiet when the user picks a lower level', async () => {
  const { run } = await watch({ api: 'minor' })
  await press(run, 'Settings')
  await pick(run, 'Notify at', 'minor')
  expect(told(run)).toEqual([])
})

// Until the saved ones load nothing is muted, so a muted service would get through.
test('stays quiet until the saved settings are in', async () => {
  let failing = true
  const { run, next } = await watch(
    { api: 'none' },
    {
      sample: { version: 1, storage: { muted: ['API'] } },
      answers: {
        'storage.get': (_args, _context, fromSample) =>
          failing ? refuse('call-failed') : fromSample(),
      },
    },
  )
  run.find('ErrorLine', "Couldn't load or save settings.")
  await next({ api: 'critical' })
  failing = false
  run.signal('refresh', null)
  await run.settle()
  run.find('Text', 'Muted')
  expect(told(run)).toEqual([])
})

test('mutes a service, and has it muted the next time too', async () => {
  const first = await watch({ api: 'none' })
  await press(first.run, 'Details')
  await press(first.run, 'Mute')
  expect(args(first.run, 'storage.set')).toEqual([{ key: 'muted', value: ['API'] }])
  await first.next({ api: 'critical' })
  expect(told(first.run)).toEqual([])

  const { run, next } = await watch({ api: 'none' }, { after: first.run })
  run.find('Text', 'Muted')
  await press(run, 'Details')
  await press(run, 'Unmute')
  expect(() => run.find('Text', 'Muted')).toThrow()
  await next({ api: 'critical' })
  expect(told(run)).toEqual(['api: Critical outage'])
})

test('keeps each setting for the next time', async () => {
  const levels = { api: 'none', web: 'maintenance', docs: 'unknown' } as const
  const first = await watch(levels)
  await press(first.run, 'Settings')
  await pick(first.run, 'Show', 'problems')
  await pick(first.run, 'Notify at', 'minor')
  await pick(first.run, 'Check every', '1')

  const { run, next } = await watch(levels, { after: first.run })
  // Anything that isn't Operational is a problem, so Maintenance and No data stay.
  run.find('Badge', 'Maintenance')
  run.find('Badge', 'No data')
  expect(() => run.find('Text', 'api')).toThrow()
  await next({ api: 'minor' }, 1)
  expect(told(run)).toEqual(['api: Minor issue'])
})

test('works without notifications', async () => {
  const { run, next } = await watch({ api: 'none' }, { denied: ['notify'] })
  await next({ api: 'critical' })
  run.find('Badge', 'Critical outage')
  expect(run.errors).toEqual([])
})

test('keeps the services on screen when a check fails', async () => {
  const { run, bifrost, next } = await watch({ api: 'minor' })
  await next('failing')
  run.find('ErrorLine', "Couldn't check services, retrying in 5 min.")
  run.find('Badge', 'Minor issue')

  bifrost.levels = { api: 'none' }
  await press(run, 'Retry now')
  run.find('Badge', 'Operational')
  expect(() => run.find('ErrorLine')).toThrow()
})

test('says when it is loading, has nothing to list or is not allowed', async () => {
  const waiting = await openModule({
    answers: { 'serviceStatus.get': () => new Promise(() => {}) },
  })
  waiting.find('Loading', 'Checking services')

  const sample = { version: 1, storage: { show: 'problems' } }
  const { run, next } = await watch({ api: 'none' }, { sample })
  run.find('EmptyState', 'All operational')
  await next({})
  run.find('EmptyState', 'No services')

  const denied = await watch({ api: 'none' }, { denied: ['read-service-status'] })
  denied.run.find('EmptyState', 'Service status not allowed')
})
