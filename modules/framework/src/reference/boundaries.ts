// What a module can't do because Bifrost has settled that it can't, rather than because a call is
// missing. `bifrost-module inspect` says a flat no from here and nowhere else, so each one names
// where it was settled, in words inspect-boundaries.test.ts looks for there, and none names
// anything the SDK has. A limit nobody has settled doesn't go here: inspect answers that the SDK
// hasn't got it, which is all it knows.

export interface Boundary {
  readonly id: `boundary.${string}`
  // The names someone would ask for it by, which find reads too.
  readonly names: readonly string[]
  // The words that ask for this rather than for what the SDK does have. Two in one string are both
  // needed, as start on its own is about a great deal else.
  readonly about: readonly string[]
  readonly summary: string
  readonly detail?: string
  readonly instead: string
  readonly related: readonly string[]
  // The file by its path in Bifrost's repo, the heading, and what it says under it.
  readonly settled: { readonly path: string; readonly heading: string; readonly says: string }
}

// When a module runs, which people get wrong more than anything else about one. The panels guide
// and the SDK's AGENTS.md say it in these same words, and agents.test.ts holds them to it.
export const lifetime = {
  rule: 'Bifrost only runs a module while one of its panels is open.',
  detail:
    'It starts your code when the first one opens, and stops it when the last one closes, along ' +
    "with its timers and any call that's still waiting. A minimised panel or one in a back tab " +
    "still counts as open. Nothing tells your module it's about to stop, so save what you want " +
    'to keep as it changes, and expect to start from the top each time.',
}

export const boundaries: readonly Boundary[] = [
  {
    id: 'boundary.slack-search',
    names: ['slack.search', 'slack.searchMessages', 'search.messages', 'useSlackSearch'],
    about: ['search', 'find', 'query'],
    summary: "A module can't search Slack.",
    instead:
      'Filter the messages bifrost.slack.history gives you for the chosen channels, and say in ' +
      'the panel that it only covers those channels and their newest messages.',
    related: ['bifrost.slack.history', 'useSlack', 'useSlackChannels'],
    settled: {
      path: 'modules/framework/guides/slack.md',
      heading: 'Reading Slack',
      says:
        "a module reads the public Slack channels the user ticked for it in Heimdall's channel " +
        'picker, and nothing else in Slack',
    },
  },
  {
    id: 'boundary.slack-post',
    names: ['slack.post', 'slack.send', 'slack.postMessage', 'slack.reply', 'chat.postMessage'],
    about: ['post', 'send', 'write'],
    summary: "A module can't post, send or reply in Slack.",
    instead:
      'Show a SourceLink to the message, so the user can answer in Slack itself, or a Discuss ' +
      'button when it needs a session.',
    related: ['SourceLink', 'DiscussButton'],
    settled: {
      path: 'docs/behaviour/modules.md',
      heading: 'Connecting',
      says:
        'asking for three user scopes and nothing else, `channels:history`, `channels:read` and ' +
        '`users:read`',
    },
  },
  {
    id: 'boundary.slack-direct-messages',
    names: ['slack.dm', 'slack.dms', 'slack.directMessages', 'slack.im', 'slack.conversations'],
    about: ['direct', 'dm', 'private', 'group'],
    summary: "A module can't read or send direct messages, or see private channels, in Slack.",
    instead: 'Read the public channels the user chooses for the module, with useSlackChannels.',
    related: ['useSlackChannels', 'bifrost.slack.channels', 'permission.slack-read'],
    settled: {
      path: 'docs/behaviour/modules.md',
      heading: 'Connecting',
      says: 'Bifrost never reads or sends a direct message.',
    },
  },
  {
    id: 'boundary.network',
    names: ['network', 'http', 'https', 'request', 'download', 'axios'],
    about: ['network', 'http', 'https', 'internet', 'online'],
    summary: "A module can't access the network directly.",
    instead:
      'Use a capability that reads what you need, such as slack, or a SourceLink for the user to ' +
      'open the page.',
    related: ['SourceLink', 'permission.open-links', 'runtime.fetch'],
    settled: {
      path: 'modules/framework/guides/permissions.md',
      heading: 'Permissions',
      says: 'access the network or local files directly',
    },
  },
  {
    id: 'boundary.session-control',
    names: [
      'sessions.start',
      'sessions.create',
      'sessions.send',
      'sessions.messages',
      'transcript',
      'startSession',
      'createSession',
      'sendToSession',
      'useStartSession',
    ],
    about: [
      'start session',
      'create session',
      'launch session',
      'type session',
      'prompt session',
      'stop session',
      'transcript',
    ],
    summary: "A module can't start, read, type into or change a session.",
    detail:
      "With read-sessions it sees each session's name, state, folder and branch, and nothing " +
      "that's said in it.",
    instead: 'Suggest one with a DiscussButton, which the user starts with a prompt of their own.',
    related: ['DiscussButton', 'useDiscuss', 'bifrost.sessions'],
    settled: {
      path: 'modules/framework/guides/permissions.md',
      heading: 'Permissions',
      says: 'start, read, type into or change a session',
    },
  },
  {
    id: 'boundary.clipboard',
    names: ['clipboard', 'pasteboard', 'navigator.clipboard', 'copyToClipboard', 'useClipboard'],
    about: ['clipboard', 'pasteboard', 'copy', 'paste'],
    summary: "A module can't copy to the clipboard or read what's on it.",
    instead:
      'Give the text to a DiscussButton as a card, which has a Copy button for the user, or show ' +
      'it in a TextField they can copy from.',
    related: ['DiscussButton', 'TextField'],
    settled: {
      path: 'modules/framework/guides/permissions.md',
      heading: 'Permissions',
      says: 'access secrets or the clipboard',
    },
  },
  {
    id: 'boundary.closed-panels',
    names: ['background', 'schedule', 'cron', 'daemon', 'runInBackground', 'useSchedule'],
    about: ['background', 'closed', 'schedule', 'cron', 'always'],
    summary: lifetime.rule,
    detail: lifetime.detail,
    instead:
      'Catch up when a panel opens: keep where you got to with useStorage, and read again on ' +
      'Refresh with useRefresh.',
    related: ['useStorage', 'useRefresh', 'usePanels'],
    settled: {
      path: 'docs/behaviour/modules.md',
      heading: "A module's panels",
      says: 'The module starts with its first open panel and stops when its last one closes.',
    },
  },
]
