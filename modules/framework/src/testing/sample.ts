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
import type { Json } from '../client/calls.ts'
import { BifrostCallError } from '../client/calls.ts'
import { limits as ownLimits } from '../client/generated/index.ts'
import { channelOf, readCall } from './call-args.ts'
import { fittedSessions } from './fit.ts'
import { bifrostDataSampleAnswers } from './generated/bifrost-data.ts'
import { callPermissions, refusalTexts } from './generated/index.ts'
import type { AnswerHost } from './inventory.ts'
import { discussSampleAnswers } from './samples/discuss.ts'
import { jobsSampleAnswers } from './samples/jobs.ts'
import { notifySampleAnswers } from './samples/notify.ts'
import { slackSampleAnswers } from './samples/slack.ts'
import { storageSampleAnswers } from './samples/storage.ts'

// Somewhere for an answer to write a line to the run's log, as Bifrost writes one to its Event
// log, the Slack channels the run says the user chose for the module, when it names any
// (RunOptions.slackChannels), and the Bifrost the run plays, which an answer called outside a run
// has none of.
export interface AnswerContext {
  log(text: string): void
  readonly host?: AnswerHost
  readonly slackChannels?: readonly string[]
}

// Bifrost's side of a module's calls in a test: the answer to one call, or a throw of {code,
// message}, such as a BifrostCallError, to turn it down with that code.
export type Answer = (name: string, args: Json, context?: AnswerContext) => Json | Promise<Json>

// The texts Bifrost turns a call down with (CallRefusal.message), from the specs, so a test's own
// answer can turn a call down as Bifrost would, such as with slack-not-connected for Slack being
// disconnected or bifrost-job-cap-reached for the day's cap for all modules being used up.
export { refusalTexts }

type Refusal = keyof typeof refusalTexts

function refuse(code: Refusal): never {
  throw new BifrostCallError(code, refusalTexts[code])
}

// The permission each call needs, and null for storage, which needs none, as a module only ever
// reaches its own (ModuleCall.permission), from the specs.
export { callPermissions }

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

// The data calls' answers as the capability's revision given has them, or the newest's with none.
// The generated answers don't read the revision until an answer has a field that came later.
type DataAnswers = (
  call: Parameters<ReturnType<typeof bifrostDataSampleAnswers>>[0],
  revision?: number,
) => Json

// Answers calls from the sample, which is sample-data.json as JSON.parse gives it. It keeps its
// storage and the time of the last Discuss request between calls, so a run needs one of its own.
// A sample Bifrost wouldn't take throws a SampleDataError with Bifrost's text, as the build does,
// such as a null answer for sessions.list, where only usage.get can answer null.
//
// The run's Bifrost says what an answer holds: its storage cap, how many messages a read gets when
// it doesn't ask for a number, and only the fields its revision of the capability had. Outside a
// run it's all this SDK's own.
export function sampleAnswers(sample: unknown): Answer {
  checkSampleData(sample)
  const copy = structuredClone(sample) as JsonObject
  const calls = (copy.calls ?? {}) as JsonObject
  const storage = storageSampleAnswers((copy.storage ?? {}) as JsonObject)
  const notify = notifySampleAnswers()
  const bifrostData: DataAnswers = bifrostDataSampleAnswers(calls)
  const jobs = jobsSampleAnswers(calls)
  const discuss = discussSampleAnswers()
  const slack = slackSampleAnswers(calls)

  return (name, args, context) => {
    const host = context?.host
    const call = readCall(name, args, host?.limits ?? ownLimits)
    if (call === 'unknown-call' || call === 'bad-input') refuse(call)
    // The channels the user chose: the run's, when it names them, or the sample's own.
    const chosen = context?.slackChannels ?? slack.channels ?? []
    const channel = channelOf(call)
    if (channel !== null && !chosen.includes(channel)) refuse('channel-not-chosen')
    switch (call.name) {
      case 'storage.get':
      case 'storage.set':
        return storage(call, host?.limits.storageBytes)
      case 'notify':
        return notify(call, context)
      // The data calls answer the file's value as Bifrost reads it, from their generated sample,
      // and a session list is cut as Bifrost cuts one.
      case 'sessions.list':
        return fittedSessions(bifrostData(call, host?.revision('bifrost-data')) as readonly Json[])
      case 'usage.get':
      case 'serviceStatus.get':
        return bifrostData(call, host?.revision('bifrost-data'))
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
        const answer = slack.answer(call, chosen, host?.revision('slack'))
        return answer === undefined ? refuse('no-sample-data') : answer
      }
    }
  }
}

// The most bytes a Slack page's answer takes (SlackPage.answerBytes).
export { answerBytes } from './samples/slack.ts'
