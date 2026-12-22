// Sample mode's answer to discuss.json's call (DiscussSamples.swift): a request only goes to the
// run's log, as Bifrost writes it to its Event log, so nothing shows and the module gets null. With
// no desk to hold a module to one request at a time, each request waits discussWait after the last,
// and one that comes sooner is turned down with discuss-too-soon and logs nothing.

import type { Json } from '../../client/calls.ts'
import { BifrostCallError } from '../../client/calls.ts'
import type { DiscussParsedCall } from '../generated/discuss.ts'
import { discussRefusalTexts } from '../generated/discuss.ts'
import { callLimits } from '../generated/index.ts'
import type { AnswerContext } from '../sample.ts'

// A sample run waits this long after one Discuss request before it takes the next, in ms, which
// is discuss.json's discussCooldown (CallLimits.standard.discussCooldown).
export const discussWait = callLimits.discussCooldown

// The answer of one run, which keeps the time of its last request, so a run needs one of its own.
export function discussSampleAnswers(): (call: DiscussParsedCall, context?: AnswerContext) => Json {
  let last: number | null = null
  return (call, context) => {
    const now = context?.now?.() ?? Date.now()
    if (last !== null && now - last < discussWait) {
      throw new BifrostCallError('discuss-too-soon', discussRefusalTexts['discuss-too-soon'])
    }
    last = now
    context?.log(`Sample data: a Discuss request, ${call.title}`)
    return null
  }
}
