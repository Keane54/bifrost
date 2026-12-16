// Sample mode's answer to notify.json's call (NotifySamples.swift): a notification only goes to the
// run's log, as Bifrost writes it to its Event log, so nothing shows and the module gets null.
import type { Json } from '../../client/calls.ts'
import type { NotifyParsedCall } from '../generated/notify.ts'
import type { AnswerContext } from '../sample.ts'

// The answer of one run, which writes the notification's line to the run's log when it has one.
export function notifySampleAnswers(): (call: NotifyParsedCall, context?: AnswerContext) => Json {
  return (call, context) => {
    context?.log(`Sample data: a notification, ${call.title}`)
    return null
  }
}
