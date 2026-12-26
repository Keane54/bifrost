// A list whose rows open their details, with settings in the same panel and a check that goes on
// whichever of them shows. ServiceWatch holds everything that lasts, and the rest only draws.
import {
  Badge,
  type BadgeProps,
  Button,
  bifrost,
  Card,
  EmptyState,
  ErrorLine,
  List,
  Loading,
  limits,
  Panels,
  Row,
  render,
  Segmented,
  type ServiceStatus,
  Stack,
  Text,
  Toolbar,
  useCall,
  useNotify,
  useStorage,
} from '@bifrost-modules/module-framework'
import { useEffect, useRef, useState } from 'react'

const states: Record<ServiceStatus['level'], { words: string; tone: BadgeProps['tone'] }> = {
  none: { words: 'Operational', tone: 'success' },
  minor: { words: 'Minor issue', tone: 'warning' },
  major: { words: 'Major outage', tone: 'danger' },
  critical: { words: 'Critical outage', tone: 'danger' },
  maintenance: { words: 'Maintenance', tone: 'accent' },
  unknown: { words: 'No data', tone: 'neutral' },
}

// Minor is 1, major 2 and critical 3. Anything else is 0, as there's no outage to speak of.
const rank = (level: string) => ['minor', 'major', 'critical'].indexOf(level) + 1

function ServiceWatch() {
  // A key for each setting, so one that's added later starts with its default.
  const [show, setShow, showSaved] = useStorage('show', 'all')
  const [notifyAt, setNotifyAt, notifyAtSaved] = useStorage('notify-at', 'major')
  const [minutes, setMinutes, minutesSaved] = useStorage('check-every', '5')
  // The ids and not the names, as a name can change.
  const [muted, setMuted, mutedSaved] = useStorage<string[]>('muted', [])
  const saved = [showSaved, notifyAtSaved, minutesSaved, mutedSaved]

  const [settings, setSettings] = useState(false)
  const [opened, setOpened] = useState<string | null>(null)

  // Above the views, or the checks would stop while Settings shows.
  const check = useCall(bifrost.serviceStatus, { every: Number(minutes) * 60_000 })
  const loaded = saved.every(({ loading, error }) => !loading && error === null)
  useNotifyWhenWorse(check.value, { loaded, notifyAt, muted })

  if (check.error?.code === 'not-allowed') {
    return (
      <EmptyState
        icon="info"
        title="Service status not allowed"
        detail="Allow it in Settings > Modules."
      />
    )
  }
  // A press before the saved settings are in would save over them.
  if (saved.some(({ loading }) => loading)) return <Loading />

  const services = check.value?.filter(({ level }) => show === 'all' || level !== 'none')
  const mute = (id: string) =>
    setMuted(muted.includes(id) ? muted.filter(each => each !== id) : [...muted, id])

  return (
    <Stack gap={12}>
      <Toolbar>
        <Button onPress={() => setSettings(!settings)}>{settings ? 'Close' : 'Settings'}</Button>
      </Toolbar>
      {saved.some(({ error }) => error) && (
        <ErrorLine>Couldn't load or save settings. Refresh, then try again.</ErrorLine>
      )}
      {settings ? (
        <Stack>
          <Setting
            label="Show"
            options={{ all: 'All', problems: 'Problems' }}
            value={show}
            onChange={setShow}
          />
          <Setting
            label="Notify at"
            options={{ minor: 'Minor', major: 'Major', critical: 'Critical' }}
            value={notifyAt}
            onChange={setNotifyAt}
          />
          <Setting
            label="Check every"
            options={{ 1: '1 min', 5: '5 min', 15: '15 min' }}
            value={minutes}
            onChange={setMinutes}
          />
        </Stack>
      ) : (
        <>
          {check.error && !check.loading && (
            <Stack>
              <ErrorLine>{`Couldn't check services, retrying in ${minutes} min.`}</ErrorLine>
              <Button onPress={check.reload}>Retry now</Button>
            </Stack>
          )}
          {!services && check.loading && <Loading label="Checking services" />}
          {services?.length === 0 && (
            <EmptyState
              icon="check"
              title={check.value?.length ? 'All operational' : 'No services'}
            />
          )}
          <List gap={12}>
            {services?.map(service => (
              <Service
                key={service.id}
                service={service}
                open={service.id === opened}
                muted={muted.includes(service.id)}
                onOpen={() => setOpened(service.id === opened ? null : service.id)}
                onMute={() => mute(service.id)}
              />
            ))}
          </List>
        </>
      )}
    </Stack>
  )
}

// Notifies once for each service that gets worse and reaches the level the user picked.
function useNotifyWhenWorse(
  services: readonly ServiceStatus[] | null,
  { loaded, notifyAt, muted }: { loaded: boolean; notifyAt: string; muted: readonly string[] },
) {
  const notify = useNotify()
  // Each service's level at the last check. There are none until the saved settings are in, as
  // muted is empty until then and a muted service would get through.
  const last = useRef<Map<string, string> | null>(null)

  useEffect(() => {
    if (!services || (!last.current && !loaded)) return
    const levels = new Map(last.current)
    for (const { id, name, level, incidents } of services) {
      // No data only means there was no answer, so the level from before it still counts.
      // Otherwise an outage would be news again after each gap.
      if (level === 'unknown') continue
      const before = levels.get(id)
      levels.set(id, level)
      // Nothing to compare with when the panel has just opened, or the service is new.
      if (before === undefined || muted.includes(id)) continue
      if (rank(level) <= rank(before) || rank(level) < rank(notifyAt)) continue
      const about = incidents[0]?.name.slice(0, limits.notifyBody)
      // The list shows it too, so nothing's lost when the user doesn't allow notifications.
      notify(`${name}: ${states[level].words}`, about).catch(() => {})
    }
    last.current = levels
  }, [services, loaded, notifyAt, muted, notify])
}

interface ServiceProps {
  service: ServiceStatus
  open: boolean
  muted: boolean
  onOpen: () => void
  onMute: () => void
}

function Service({ service, open, muted, onOpen, onMute }: ServiceProps) {
  const { name, level, incidents, checkedAt } = service
  const toggle = open ? 'Close' : 'Details'
  return (
    <Stack>
      <Row>
        {/* A Stack takes the room that's left, so the badge and the button go to the right. */}
        <Stack gap={2}>
          <Text>{name}</Text>
          {muted && <Text tone="dim">Muted</Text>}
        </Stack>
        <Badge tone={states[level].tone}>{states[level].words}</Badge>
        <Button label={`${toggle}, ${name}`} onPress={onOpen}>
          {toggle}
        </Button>
      </Row>
      {open && (
        <Card>
          {incidents.map(incident => (
            <Stack key={`${incident.name} ${incident.startedAt}`} gap={2}>
              <Text>{incident.name}</Text>
              <Text tone="dim">
                {incident.status}
                {incident.startedAt !== null && `, since ${time(incident.startedAt)}`}
              </Text>
            </Stack>
          ))}
          {checkedAt !== null && <Text tone="dim">{`Last checked ${time(checkedAt)}`}</Text>}
          <Button onPress={onMute}>{muted ? 'Unmute' : 'Mute'}</Button>
        </Card>
      )}
    </Stack>
  )
}

interface SettingProps {
  label: string
  options: Record<string, string>
  value: string
  onChange: (value: string) => void
}

function Setting({ label, options, value, onChange }: SettingProps) {
  return (
    <Row>
      <Text>{label}</Text>
      <Segmented
        label={label}
        options={Object.entries(options).map(([value, label]) => ({ value, label }))}
        value={value}
        onChange={onChange}
      />
    </Row>
  )
}

const time = (at: number) =>
  new Date(at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })

render(<Panels panels={{ main: () => <ServiceWatch /> }} />)
