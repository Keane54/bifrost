// A file other than StartTrust.swift checks the folder of a New session that claude refused, on one
// line and over several lines.
let run = await TrustRuns.check(refused: folder)
let other = await TrustRuns
    .check(
        refused: folder)
