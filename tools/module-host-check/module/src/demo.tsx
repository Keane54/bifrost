// The demo module: one panel that makes every call a module has, through the client library, so a
// hands-on run can try each permission and see its refusal once it's removed. Every text the user
// sees here, and the reasons in demo-module.json, is demo text that only this module shows.
import { useEffect, useState } from 'react'

import {
  bifrost,
  limits,
  useDiscuss,
  useModuleJob,
  useNotify,
  useRefresh,
  useStorage,
} from './client/index.ts'
import type {
  BifrostCallError,
  DiscussCard,
  JobAnswer,
  ServiceLevel,
  SessionState,
  UsageWindow,
} from './client/index.ts'
import { render } from './renderer.ts'

// The host draws these by name, so here they're only strings.
const Panel = 'Panel'
const Stack = 'Stack'
const Row = 'Row'
const Card = 'Card'
const Text = 'Text'
const Badge = 'Badge'
const Stat = 'Stat'
const Button = 'Button'
const Segmented = 'Segmented'
const TextField = 'TextField'
const Loading = 'Loading'
const EmptyState = 'EmptyState'
const ErrorLine = 'ErrorLine'
const DiscussButton = 'DiscussButton'

type Tone = 'neutral' | 'accent' | 'success' | 'warning' | 'danger'

// The characters Bifrost refuses in a block's text (isUnsafeInText), apart from LF and tab. A
// folder, a job's answer or anything else from outside the module can hold one, and a batch with
// one in it pauses the module, so they come out before anything shows.
const HIDDEN = new RegExp(
  '[\\u0000-\\u0008\\u000B-\\u001F\\u007F-\\u009F\\u00AD\\u034F\\u061C\\u115F\\u1160' +
    '\\u17B4\\u17B5\\u180E\\u200B\\u200E\\u200F\\u2028-\\u202E\\u2060-\\u206F\\u3164\\uFEFF' +
    '\\uFFA0\\uFFF9-\\uFFFB\\u{1BCA0}-\\u{1BCA3}\\u{1D173}-\\u{1D17A}\\u{E0000}-\\u{E007F}]',
  'gu',
)

// Text that's safe to show: hidden characters out, on one line unless lines lets LF and tab stay,
// and cut to max UTF-16 units, never through the middle of a pair.
function shown(text: string, max: number, lines = false): string {
  let clean = text.replace(HIDDEN, '')
  if (!lines) clean = clean.replace(/[\n\t]/g, ' ')
  if (clean.length <= max) return clean
  let cut = clean.slice(0, max - 1)
  if (/[\uD800-\uDBFF]$/.test(cut)) cut = cut.slice(0, -1)
  return cut + '\u2026'
}

function Refusal({ error }: { error: BifrostCallError | null }) {
  return error === null ? null : <ErrorLine>{shown(error.message, 300)}</ErrorLine>
}

// One read of Bifrost's data, made when the panel opens and again each time round goes up.
function useRead<T>(read: () => Promise<T>, round: number) {
  const [state, setState] = useState<{
    value: T | null
    loading: boolean
    error: BifrostCallError | null
  }>({ value: null, loading: true, error: null })
  useEffect(() => {
    let live = true
    setState(now => ({ ...now, loading: true }))
    read().then(
      value => live && setState({ value, loading: false, error: null }),
      error => live && setState({ value: null, loading: false, error }),
    )
    return () => {
      live = false
    }
  }, [read, round])
  return state
}

function Counter() {
  const [count, setCount, { loading, error }] = useStorage<number>('count', 0)
  return (
    <Card title="Counter">
      <Stack gap={8}>
        {loading ? (
          <Loading label="Loading the count" />
        ) : (
          <Stat label="Count" value={`${count}`} />
        )}
        <Text tone="dim">It's kept in the module's storage, so it survives a Reload.</Text>
        {/* Off until the count has loaded, so a press can't write over the stored one. */}
        <Row>
          <Button
            label="Add one"
            icon="plus"
            disabled={loading}
            onPress={() => setCount(count + 1)}
          >
            Add one
          </Button>
        </Row>
        <Refusal error={error} />
      </Stack>
    </Card>
  )
}

function Notify() {
  const notify = useNotify()
  const [error, setError] = useState<BifrostCallError | null>(null)
  const press = () => {
    setError(null)
    notify('A test notification', 'You pressed Notify in the demo panel.').catch(setError)
  }
  return (
    <Card title="Notifications">
      <Stack gap={8}>
        <Row>
          <Button label="Notify" icon="info" onPress={press}>
            Notify
          </Button>
        </Row>
        <Refusal error={error} />
      </Stack>
    </Card>
  )
}

const STATES: Record<SessionState, [string, Tone]> = {
  working: ['Working', 'accent'],
  'needs-you': ['Needs you', 'warning'],
  error: ['Error', 'danger'],
  idle: ['Idle', 'neutral'],
  parked: ['Parked', 'neutral'],
}
const ROWS = 10

function Sessions({ round }: { round: number }) {
  const { value, error } = useRead(bifrost.sessions, round)
  let body
  if (error !== null) body = <Refusal error={error} />
  else if (value === null) body = <Loading label="Loading your sessions" />
  else if (value.length === 0) body = <EmptyState title="No sessions yet" icon="list" />
  else {
    body = (
      <Stack gap={4}>
        {value.slice(0, ROWS).map((session, index) => {
          const [label, tone] = STATES[session.state] ?? ['Unknown', 'neutral']
          return (
            <Row key={index} gap={8}>
              <Badge tone={tone}>{label}</Badge>
              <Text>{shown(session.name, 200)}</Text>
              {session.branch === null ? null : (
                <Text tone="dim">{shown(session.branch, 200)}</Text>
              )}
            </Row>
          )
        })}
        {value.length > ROWS ? <Text tone="dim">And {value.length - ROWS} more</Text> : null}
      </Stack>
    )
  }
  return <Card title="Sessions">{body}</Card>
}

const percent = (window: UsageWindow | null) =>
  window === null ? 'Not known' : `${window.usedPercent}%`

function PlanUsage({ round }: { round: number }) {
  const { value, loading, error } = useRead(bifrost.usage, round)
  let body
  if (error !== null) body = <Refusal error={error} />
  else if (value === null && loading) body = <Loading label="Loading your usage" />
  else if (value === null) body = <EmptyState title="No usage yet" icon="gauge" />
  else {
    body = (
      <Row gap={16}>
        <Stat label="Five hours" value={percent(value.fiveHour)} />
        <Stat label="Seven days" value={percent(value.sevenDay)} />
      </Row>
    )
  }
  return <Card title="Plan usage">{body}</Card>
}

// The texts of Bifrost's own Service status panel, so the two read the same.
const LEVELS: Record<ServiceLevel, [string, Tone]> = {
  none: ['Operational', 'success'],
  minor: ['Minor issue', 'warning'],
  major: ['Major outage', 'danger'],
  critical: ['Critical outage', 'danger'],
  maintenance: ['Maintenance', 'neutral'],
  unknown: ['No data', 'neutral'],
}

function Status({ round }: { round: number }) {
  const { value, error } = useRead(bifrost.serviceStatus, round)
  let body
  if (error !== null) body = <Refusal error={error} />
  else if (value === null) body = <Loading label="Loading the status" />
  else if (value.length === 0) body = <EmptyState title="Nothing checked yet" icon="activity" />
  else {
    body = (
      <Stack gap={4}>
        {value.map(service => {
          const [label, tone] = LEVELS[service.level] ?? LEVELS.unknown
          return (
            <Stack key={service.id} gap={2}>
              <Row gap={8}>
                <Badge tone={tone}>{label}</Badge>
                <Text>{shown(service.name, 200)}</Text>
              </Row>
              {service.incidents.map((incident, index) => (
                <Text key={index} tone="dim">
                  {shown(incident.name, 200)}
                </Text>
              ))}
            </Stack>
          )
        })}
      </Stack>
    )
  }
  return <Card title="Service status">{body}</Card>
}

const MODES = [
  { value: 'text', label: 'Text' },
  { value: 'json', label: 'JSON' },
]

const answerText = (answer: JobAnswer) =>
  'text' in answer ? answer.text : JSON.stringify(answer.json, null, 2)

function Job() {
  const { run, result, loading, error } = useModuleJob()
  const [prompt, setPrompt] = useState('')
  const [mode, setMode] = useState('text')
  // The button and Enter in the field both come here, so neither starts a job while one runs.
  const start = (text: string) => {
    if (loading || text.trim() === '') return
    void run({ prompt: text, json: mode === 'json' })
  }
  return (
    <Card title="Module job">
      <Stack gap={8}>
        <TextField
          label="Prompt"
          placeholder="Ask for something short"
          maxLength={limits.jobPrompt}
          onChange={(text: unknown) => setPrompt(String(text))}
          onSubmit={(text: unknown) => start(String(text))}
        />
        <Row gap={8}>
          <Segmented
            label="Answer as"
            options={MODES}
            value={mode}
            onChange={(value: unknown) => setMode(String(value))}
          />
          <Button
            label="Run job"
            icon="activity"
            disabled={loading || prompt.trim() === ''}
            onPress={() => start(prompt)}
          >
            Run job
          </Button>
        </Row>
        <Text tone="dim">
          A job waits for Refresh in the title bar, unless you've let this module run jobs
          without it. Refresh also reads the sessions, usage and status again.
        </Text>
        {loading ? <Loading label="Waiting for the answer" /> : null}
        <Refusal error={error} />
        {result === null ? null : <Text>{shown(answerText(result), 4000, true)}</Text>}
      </Stack>
    </Card>
  )
}

const CARDS: DiscussCard[] = [
  {
    label: 'About the demo',
    text: 'This card came from the Heimdall demo.\nCopy it into your prompt if it helps.',
  },
  {
    label: 'A prompt to try',
    text: 'Look through this folder and tell me what each file is for.',
  },
]
const DISCUSS_TITLE = 'Try a session from the demo'

// The DiscussButton goes straight to Bifrost and never to the module, and the other button makes
// the same request through a call.
function Discuss() {
  const { request, error } = useDiscuss()
  return (
    <Card title="Discuss">
      <Stack gap={8}>
        <Row gap={8}>
          <DiscussButton title={DISCUSS_TITLE} cards={CARDS} />
          <Button
            label="Ask through a call"
            icon="message-square"
            onPress={() => void request(DISCUSS_TITLE, CARDS)}
          >
            Ask through a call
          </Button>
        </Row>
        <Refusal error={error} />
      </Stack>
    </Card>
  )
}

// Refresh in the title bar reads Bifrost's data again. Bifrost lets the module's waiting jobs
// start at the same moment, so the listener doesn't start a job of its own, which would only wait
// for the next Refresh.
function Demo() {
  const [round, setRound] = useState(0)
  useRefresh(() => setRound(now => now + 1))
  return (
    <Panel id="main">
      <Stack gap={12}>
        <Counter />
        <Notify />
        <Sessions round={round} />
        <PlanUsage round={round} />
        <Status round={round} />
        <Job />
        <Discuss />
      </Stack>
    </Panel>
  )
}

render(<Demo />)
