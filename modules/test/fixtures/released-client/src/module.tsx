// The module scripts/keep-release.ts builds with each SDK it keeps, so every later Bifrost can be
// held to what that one's modules were told. It makes each call, some of them through their hooks,
// and logs a line for each saying what came back, which the tests read from the log. A line
// only holds what this module asked about, as a later Bifrost can add a field to an answer, and
// nothing that changes from one Bifrost to the next, such as a revision.
import type { Json, SlackRef } from '@bifrost-modules/module-framework'
import {
  BifrostCallError,
  bifrost,
  limits,
  Panels,
  render,
  SourceLink,
  Stack,
  slackText,
  Text,
  useCall,
  useDiscuss,
  useModuleJob,
  useSlack,
  useSlackChannels,
  useSlackUser,
  useStorage,
} from '@bifrost-modules/module-framework'
import { useEffect, useRef, useState } from 'react'

type Fields = Record<string, Json>

// The channel sample-data.json lists as chosen, and one it doesn't.
const channel = 'C0123ABCD'
const notChosen = 'C0999ZZZZ'

// How long the panel waits for a name before it does without, in ms.
const nameWait = 3_000

function report(step: string, fields: Fields = {}): void {
  console.log(`old-client ${JSON.stringify({ step, ...fields })}`)
}

// What a call gave, or the code a module would branch on when it's refused.
async function attempt(step: string, run: () => Promise<Json>): Promise<void> {
  try {
    report(step, { ok: true, value: await run() })
  } catch (error) {
    report(step, { ok: false, code: error instanceof BifrostCallError ? error.code : null })
  }
}

async function calls(): Promise<void> {
  await attempt('host', async () => ({
    storage: (bifrost.host.revision('storage') ?? 0) >= 1,
    room: limits.callArgsBytes >= 32_768 && limits.storageBytes >= 1_048_576,
  }))
  await attempt('storage', async () => {
    const before = await bifrost.storage.get('never-set')
    await bifrost.storage.set('list', ['a', 1, null])
    return { before, after: await bifrost.storage.get('list') }
  })
  await attempt('bad-key', () => bifrost.storage.get('Not a key'))
  await attempt('usage', async () => {
    const usage = await bifrost.usage()
    if (usage === null) return null
    const { source, updatedAt, fiveHour, sevenDay } = usage
    const { usedPercent = null, resetsAt = null } = fiveHour ?? {}
    return { source, updatedAt, fiveHour: { usedPercent, resetsAt }, sevenDay: sevenDay === null }
  })
  await attempt('service-status', async () => {
    const services = await bifrost.serviceStatus()
    return services.map(({ id, name, level, since }) => ({ id, name, level, since }))
  })
  await attempt('notify', async () => {
    await bifrost.notify('Kept release', 'A line of it.')
    return null
  })
}

// The Slack reads, and the newest message for the panel to link to.
async function slack(): Promise<SlackRef | null> {
  let newest: SlackRef | null = null
  await attempt('slack-channels', async () => {
    const channels = await bifrost.slack.channels()
    return channels.map(({ id, name }) => ({ id, name }))
  })
  await attempt('slack-history', async () => {
    const { messages, pending } = await bifrost.slack.history(channel, { limit: 1 })
    for (const { ts, threadTs } of messages) newest ??= { channel, ts, thread: threadTs }
    const told = messages.map(({ ts, user, text, replies }) => ({ ts, user, text, replies }))
    return { messages: told, pending }
  })
  await attempt('slack-thread', async () => {
    const { messages } = await bifrost.slack.thread(channel, '1765101600.000100')
    return messages.map(({ text }) => text)
  })
  await attempt('slack-user', async () => (await bifrost.slack.user('U0123ABCD'))?.name ?? null)
  await attempt('slack-not-chosen', async () => {
    const { messages } = await bifrost.slack.history(notChosen)
    return messages.length
  })
  return newest
}

// The newest message of the first channel through the Slack hooks, as a panel would draw it, or
// null while they're reading. It logs what they hold each time they've finished, so an update that
// has them read again gives another line. useSlackUser gives no name and no error when a lookup is
// refused or finds nobody, so after nameWait it goes on without one.
function useNewest(): string | null {
  const { channels, loading, error } = useSlackChannels()
  const [channel] = channels
  const read = useSlack(channel?.id ?? null, { limit: 1 })
  const [message] = read.page?.messages ?? []
  const name = useSlackUser(message?.user ?? null)
  const names = channels.map(each => each.name).join(' ')
  const text = message === undefined ? null : slackText(message.text)
  const listCode = error?.code ?? null
  const readCode = read.error?.code ?? null
  const unnamed = typeof message?.user === 'string' && name === null
  const [waited, setWaited] = useState(false)
  const settled = !loading && !read.loading && (!unnamed || waited)

  useEffect(() => {
    if (!unnamed) return
    const timer = setTimeout(() => setWaited(true), nameWait)
    return () => {
      clearTimeout(timer)
      setWaited(false)
    }
  }, [unnamed])
  useEffect(() => {
    if (!settled) return
    const codes = [listCode, readCode]
    report('hook-slack', { channels: names === '' ? [] : names.split(' '), text, name, codes })
  }, [settled, names, text, name, listCode, readCode])
  if (!settled) return null
  if (channel === undefined || text === null) return 'nothing'
  return `${name ?? 'Someone'} in #${channel.name}: ${text}`
}

function Checks() {
  const [kept, keep, { loading }] = useStorage('kept', 'nothing yet')
  const sessions = useCall(bifrost.sessions)
  const job = useModuleJob()
  const discuss = useDiscuss()
  const newestText = useNewest()
  const [newest, setNewest] = useState<SlackRef | null>(null)
  const [called, setCalled] = useState(false)
  const began = useRef(false)
  const finished = useRef(false)

  // Once both hooks have read, the rest goes one step at a time. Whatever goes wrong on the way, it
  // still gets to done, so a later Bifrost's fault shows as the steps it cost.
  useEffect(() => {
    if (loading || sessions.loading || began.current) return
    began.current = true
    const run = async () => {
      report('hook-storage', { read: kept, took: await keep('from the hook') })
      const named = sessions.value?.map(({ name, state, branch }) => ({ name, state, branch }))
      report('hook-call', { sessions: named ?? null })
      await calls()
      setNewest(await slack())
      await discuss.request('Kept release', [{ label: 'Card', text: 'One line\nand another' }])
      await job.run({ prompt: 'What colour is the sky?' })
    }
    run()
      .catch(error => report('stopped', { why: String(error) }))
      .finally(() => setCalled(true))
  }, [loading, sessions, kept, keep, job, discuss])

  // The last line goes once everything has been drawn, so its batch is already with Bifrost.
  useEffect(() => {
    if (!called || newestText === null || finished.current) return
    finished.current = true
    report('hook-job', { answer: job.result !== null && 'text' in job.result })
    report('hook-discuss', { code: discuss.error?.code ?? null })
    report('done')
  }, [called, newestText, job, discuss])

  return (
    <Stack gap={8}>
      <Text>{`Storage: ${kept}`}</Text>
      <Text>{`Sessions: ${sessions.value?.length ?? 'none'}`}</Text>
      {job.result !== null && 'text' in job.result && <Text>{`Job: ${job.result.text}`}</Text>}
      {newestText !== null && <Text>{`Slack: ${newestText}`}</Text>}
      {newest !== null && <SourceLink label="The newest message" slack={newest} />}
      <SourceLink label="A web page" href="https://example.com/" />
    </Stack>
  )
}

render(<Panels panels={{ main: () => <Checks /> }} />)
