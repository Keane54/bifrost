// Answers a module's calls the way Bifrost does while Use sample data is on (CallPolicy.sample and
// CapabilityServices.samples), so a test can run a module against its own sample-data.json. Storage
// lives in memory, starting from the sample's values and keeping the real storage's cap, a
// notification and a Discuss request only go to the log, and the calls that read Bifrost's data get
// the sample's answer, a session list cut to the rows Bifrost would give, or are turned down with
// no-sample-data. Each call is read first as Bifrost reads it, so args it would turn down are
// turned down here too. runModule checks the module's permissions before a call gets here, as
// Bifrost does, and Bifrost also checks how fast it calls, which these answers don't.
//
// The channels the sample's slack.channels lists are the ones the module counts as having chosen,
// unless the run names others, and a page was never read from Slack, so its fetchedAt is null and
// it's never pending. Bifrost would never send a sample run an update.
import type { PermissionId } from '../build/manifest.ts'
import { checkSampleData } from '../build/sample-data.ts'
import { BifrostCallError } from '../client/calls.ts'
import type { Json } from '../client/calls.ts'
import { channelOf, parseCall } from './call-args.ts'
import { fittedSessions } from './fit.ts'
import { bifrostDataSampleAnswers } from './generated/bifrost-data.ts'
import { discussSampleAnswers } from './samples/discuss.ts'
import { jobsSampleAnswers } from './samples/jobs.ts'
import { notifySampleAnswers } from './samples/notify.ts'
import { slackSampleAnswers } from './samples/slack.ts'
import { storageSampleAnswers } from './samples/storage.ts'

// Somewhere for an answer to write a line to the run's log, as Bifrost writes one to its Event
// log, and the Slack channels the run says the user chose for the module, when it names any
// (RunOptions.slackChannels).
export interface AnswerContext {
  log(text: string): void
  readonly slackChannels?: readonly string[]
}

// Bifrost's side of a module's calls in a test: the answer to one call, or a throw of {code,
// message}, such as a BifrostCallError, to turn it down with that code.
export type Answer = (name: string, args: Json, context?: AnswerContext) => Json | Promise<Json>

// The texts Bifrost turns a call down with (CallRefusal.message), for the codes these answers use,
// plus slack-not-connected and bifrost-job-cap-reached, so a test's own answer can stand for Slack
// being disconnected or for the day's cap for all modules being used up.
export const refusalTexts = Object.freeze({
  'not-allowed': "This module doesn't have the permission this call needs.",
  'unknown-call': "Bifrost doesn't know this call.",
  'bad-input': "This call's args aren't in the shape it needs.",
  'storage-full': "This module's storage can't go over 1 MB.",
  'bifrost-job-cap-reached': 'Daily module job cap reached.',
  'discuss-too-soon': 'Wait a moment before you ask again.',
  'no-sample-data': 'sample-data.json has no answer for this call.',
  'slack-not-connected':
    "Slack isn't connected, so ask the user to connect it in Settings > Modules.",
  'channel-not-chosen': "The user hasn't chosen this channel for this module.",
})

type Refusal = keyof typeof refusalTexts

function refuse(code: Refusal): never {
  throw new BifrostCallError(code, refusalTexts[code])
}

// The permission each call needs, and null for storage, which needs none, as a module only ever
// reaches its own (ModuleCall.Name.permission).
export const callPermissions = Object.freeze({
  'storage.get': null,
  'storage.set': null,
  notify: 'notify',
  'sessions.list': 'read-sessions',
  'usage.get': 'read-usage',
  'serviceStatus.get': 'read-service-status',
  'llm.job': 'llm-jobs',
  'discuss.request': 'discuss',
  'slack.channels': 'slack-read',
  'slack.history': 'slack-read',
  'slack.thread': 'slack-read',
  'slack.user': 'slack-read',
} satisfies Record<string, PermissionId | null>)

// The permission a call needs, or null for one that needs none or a name Bifrost doesn't know,
// which is turned down as unknown-call instead.
export function permissionFor(name: string): PermissionId | null {
  return Object.hasOwn(callPermissions, name)
    ? callPermissions[name as keyof typeof callPermissions]
    : null
}

// A sample run waits this long after one Discuss request before it takes the next, in ms
// (CallLimits.standard.discussCooldown).
export { discussWait } from './samples/discuss.ts'

type JsonObject = { [key: string]: Json }

// Answers calls from the sample, which is sample-data.json as JSON.parse gives it. It keeps its
// storage and the time of the last Discuss request between calls, so a run needs one of its own.
// A sample Bifrost wouldn't take throws a SampleDataError with Bifrost's text, as the build does,
// such as a null answer for sessions.list, where only usage.get can answer null.
export function sampleAnswers(sample: unknown): Answer {
  checkSampleData(sample)
  const copy = structuredClone(sample) as JsonObject
  const calls = (copy.calls ?? {}) as JsonObject
  const storage = storageSampleAnswers((copy.storage ?? {}) as JsonObject)
  const notify = notifySampleAnswers()
  const bifrostData = bifrostDataSampleAnswers(calls)
  const jobs = jobsSampleAnswers(calls)
  const discuss = discussSampleAnswers()
  const slack = slackSampleAnswers(calls)

  return (name, args, context) => {
    const call = parseCall(name, args)
    if (call === 'unknown-call' || call === 'bad-input') refuse(call)
    // The channels the user chose: the run's, when it names them, or the sample's own.
    const chosen = context?.slackChannels ?? slack.channels ?? []
    const channel = channelOf(call)
    if (channel !== null && !chosen.includes(channel)) refuse('channel-not-chosen')
    switch (call.name) {
      case 'storage.get':
      case 'storage.set':
        return storage(call)
      case 'notify':
        return notify(call, context)
      // The data calls answer the file's value as Bifrost reads it, from their generated sample,
      // and a session list is cut as Bifrost cuts one.
      case 'sessions.list':
        return fittedSessions(bifrostData(call) as readonly Json[])
      case 'usage.get':
      case 'serviceStatus.get':
        return bifrostData(call)
      // A text job and a JSON job each want their own answer, and a null JSON answer is one.
      case 'llm.job':
        return jobs(call) ?? refuse('no-sample-data')
      // A request only goes to the log, and waits discussWait after the last one.
      case 'discuss.request':
        return discuss(call, context)
      // Slack's answers come from the sample as Bifrost reads it, each page cut to fit the
      // host's line, and a user the sample doesn't name is null.
      case 'slack.channels':
      case 'slack.history':
      case 'slack.thread':
      case 'slack.user': {
        const answer = slack.answer(call, chosen)
        return answer === undefined ? refuse('no-sample-data') : answer
      }
    }
  }
}

// The most bytes a Slack page's answer takes (SlackPage.answerBytes).
export { answerBytes } from './samples/slack.ts'
