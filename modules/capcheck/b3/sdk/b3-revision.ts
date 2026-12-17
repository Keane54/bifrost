// B3 prototype for the revision candidate, bifrost.slack.atRevision(2). A capability's client
// hands itself back, typed as that revision's client, when the host has at least that revision,
// and undefined otherwise. Revisions are cumulative, so every call and option the revision
// brought is there on such a host.
import { revision } from './b3-support.ts'

export function atRevision<T>(
  capability: string,
  client: () => T,
): (wanted: unknown) => T | undefined {
  return wanted =>
    typeof wanted === 'number' && (revision(capability) ?? 0) >= wanted ? client() : undefined
}
