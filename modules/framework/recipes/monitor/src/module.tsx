import {
  Badge,
  Button,
  bifrost,
  Card,
  EmptyState,
  ErrorLine,
  Loading,
  Panels,
  Row,
  render,
  Segmented,
  Stack,
  Stat,
  Text,
  type UsageWindow,
  useCall,
  useNotify,
  useStorage,
} from '@bifrost-modules/module-framework'
import { useEffect, useRef } from 'react'

const minute = 60_000

function UsageMonitor() {
  const { value: usage, loading, error, reload } = useCall(bifrost.usage, { every: minute })
  const [level, setLevel, saved] = useStorage('level', '80')

  if (error?.code === 'not-allowed') {
    return (
      <EmptyState
        icon="info"
        title="This module isn't allowed to see your plan usage"
        detail="You can allow it in Settings > Modules."
      />
    )
  }
  const problem = error && !loading && (
    <Stack align="leading">
      <ErrorLine>Couldn't check your usage. This panel tries again every minute.</ErrorLine>
      <Button onPress={reload}>Try now</Button>
    </Stack>
  )
  if (!usage?.fiveHour && !usage?.sevenDay) {
    if (problem) return problem
    if (loading) return <Loading label="Checking your usage" />
    return (
      <EmptyState
        icon="gauge"
        title="No usage to show yet"
        detail="Bifrost hasn't read your plan usage. This panel looks again every minute."
      />
    )
  }
  // It's the default until the saved one loads, so there's nothing to measure against yet.
  if (saved.loading) return <Loading label="Checking your usage" />

  return (
    <Stack gap={12}>
      {problem}
      <Row>
        <Text>Warn me at</Text>
        <Segmented
          label="Warn me at"
          options={['50', '80', '95'].map(value => ({ value, label: `${value}%` }))}
          value={level}
          onChange={setLevel}
        />
      </Row>
      {saved.error && <ErrorLine>Couldn't load or save that level.</ErrorLine>}
      {usage.fiveHour && <Meter name="5-hour usage" {...usage.fiveHour} level={Number(level)} />}
      {usage.sevenDay && <Meter name="7-day usage" {...usage.sevenDay} level={Number(level)} />}
      <Text tone="dim">
        Last read {time(usage.updatedAt)}. This panel checks every minute, but only while it's open.
      </Text>
    </Stack>
  )
}

function Meter({
  name,
  usedPercent,
  resetsAt,
  level,
}: UsageWindow & { name: string; level: number }) {
  const notify = useNotify()
  const last = useRef(usedPercent)
  const told = useRef<{ level: number; resetsAt: number | null } | null>(null)

  // Only a new reading that reaches the level counts, not opening the panel or picking a lower one.
  // Bifrost can fall back to an older reading for a while, so the usage can go down and come back
  // up with nothing new to say. It's only a new window when it ends a good deal later, as two
  // readings of the same one can be a few minutes apart.
  useEffect(() => {
    const before = last.current
    last.current = usedPercent
    if (before >= level || usedPercent < level) return
    const until = told.current?.level === level ? told.current.resetsAt : null
    if (until !== null && resetsAt !== null && resetsAt <= until + 15 * minute) return
    told.current = { level, resetsAt }
    // The badge says it too, so nothing's lost when the user doesn't allow notifications.
    notify(`${name} is at ${usedPercent}%`, `You asked to know at ${level}%.`).catch(() => {})
  }, [name, usedPercent, resetsAt, level, notify])

  return (
    <Card>
      <Row>
        <Stat label={name} value={`${usedPercent}%`} />
        {usedPercent >= level && <Badge tone="warning">{`Reached ${level}%`}</Badge>}
      </Row>
      {resetsAt !== null && <Text tone="dim">{`Starts again ${time(resetsAt)}`}</Text>}
    </Card>
  )
}

const time = (at: number) =>
  new Date(at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })

render(<Panels panels={{ main: () => <UsageMonitor /> }} />)
