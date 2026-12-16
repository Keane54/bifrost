// The cut Bifrost makes to a session list so it fits the host's line (CapabilityFit.sessions in
// CapabilityFit.swift), which a sample's list gets too, so a module sees the same rows in its
// tests as in Bifrost.
import { Buffer } from 'node:buffer'

import type { Json } from '../client/calls.ts'

// sessions.list gives at most this many rows (SessionSummary.listRows, the spec's most).
export const sessionRows = 200

// The most bytes those rows take once encoded: the host's 64 KiB line, less a KiB for the rest of
// the result line (SessionSummary.listBytes).
export const sessionBytes = 64 * 1024 - 1_024

// The rows in the order they come, up to sessionRows of them, with the rest dropped from the end
// until what's left fits sessionBytes, so a long list comes back cut short rather than refused
// (SessionSummary.fitted).
export function fittedSessions(rows: readonly Json[]): Json[] {
  // The brackets, then each row and the comma before every row but the first.
  let size = 2
  const kept: Json[] = []
  for (const row of rows.slice(0, sessionRows)) {
    size += Buffer.byteLength(JSON.stringify(row), 'utf8') + (kept.length === 0 ? 0 : 1)
    if (size > sessionBytes) break
    kept.push(row)
  }
  return kept
}
