# What the other programs say

Each file here is one answer of Claude Code, `gh` or Slack, in the form it comes out, and
`AnswersTests` puts it through the parser that reads it in the app. `index.json` says where each
one came from and what Bifrost should make of it. `how` says how far to trust it:

- **recorded** is a real answer with its names and IDs changed.
- **shape** follows what a real one looked like, with made-up values and only the fields we kept.
- **stand-in** is only what our own fakes answer, so it can't tell you that the real one still looks
  like that.

To add an answer of another version, save it beside the old one with the version after an `@`, such
as `claude-agents@2.1.400.json`, and give it a line in the index. The part before the `@` picks the
parser. Keep the old file for as long as Bifrost takes that version. Nobody's names, folders, IDs
or tokens belong in here, as the repo is public: a token becomes `ACCESS-TOKEN` or `REFRESH-TOKEN`,
and the state of a Slack sign-in becomes `STATE`.
