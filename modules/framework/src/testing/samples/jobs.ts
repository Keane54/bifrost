// Sample mode's answer to jobs.json's call (JobsSamples.swift): a job answers at once with the
// sample's text for a text job and its JSON for a JSON one, as each wants its own. The JSON can be
// any value, null included, as a real JSON job's can.
import type { Json } from '../../client/calls.ts'
import type { JobsParsedCall } from '../generated/jobs.ts'

type JsonObject = { [key: string]: Json }

// The answers of one run, from the sample's calls as the sample check took them. A job the sample
// has no answer of its kind for gives undefined, which the caller turns down with no-sample-data.
export function jobsSampleAnswers(calls: {
  readonly [key: string]: unknown
}): (call: JobsParsedCall) => Json | undefined {
  const answers = (Object.hasOwn(calls, 'llm.job') ? calls['llm.job'] : {}) as JsonObject
  return call => {
    const kind = call.json ? 'json' : 'text'
    return Object.hasOwn(answers, kind) ? { [kind]: answers[kind] ?? null } : undefined
  }
}
