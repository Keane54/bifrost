# Permissions

What a module has to ask for, how to ask, and what to do when the answer's no.

A module can draw its panels and keep a small store of its own without asking for anything.
Everything else needs a permission in `bifrost-module.json`, and the user allows it or doesn't when
the module loads or installs:

<!-- permissions -->
| Permission | Kind | What the user is asked to allow |
| --- | --- | --- |
| `notify` | Standard | Show notifications |
| `read-sessions` | Standard | See your session list: names, states, folders and branches |
| `read-usage` | Standard | See your plan usage |
| `read-service-status` | Standard | See the service status Bifrost checks |
| `llm-jobs` | Standard | Send text to an AI model for short jobs. It can't use the web, files or tools. |
| `llm-jobs-auto` | Standard | Run module jobs without waiting for you to press Refresh |
| `discuss` | Standard | Suggest sessions for you to start |
| `slack-read` | Permissive | Read messages in the public Slack channels you choose |
| `open-links` | Permissive | Open links in your browser |
<!-- /permissions -->

`llm-jobs-auto` needs `llm-jobs` beside it. `slack-read` and `open-links` reach past Bifrost, so a
module that asks for either is marked Permissive in what the user sees. They choose the channels for
`slack-read`, and see the hosts `open-links` names. Your module never picks either.

Some things no module can do, whatever it asks for, and every approval lists them: access secrets
or the clipboard, access the network or local files directly, start, read, type into or change a
session, change Bifrost's settings, skills, hooks or repo trust, or give itself more permissions.
With a permission the user allowed, such as `slack-read` or `open-links`, it's Bifrost that reads
Slack or opens the link for the module, and the module's own code still can't reach either.

## Asking

Ask only for what the module uses, and give each one a reason. It's up to 200 characters on one
line, with no quote marks, and it's what the user reads when they decide, so say what they get for
it:

```json
"permissions": [
  { "id": "llm-jobs", "reason": "Summarises your notes." },
  { "id": "slack-read", "reason": "Adds messages from the channels you choose.", "optional": true }
]
```

A later version that asks for more has to be approved again.

`open-links` can name up to 10 hosts, which open straight away. A link to any other asks the user
first:

```json
{ "id": "open-links", "reason": "Opens the pages a message links to.", "hosts": ["example.com"] }
```

Name the exact hosts your links go to. `*.example.org` covers every name under `example.org` but not
`example.org` itself, and trusts everything under it, so keep the list short.

## When the answer's no

If you use something and don't ask for what it needs, a build warns you with `BF-CAP-007`. It only
does that when it can follow the call, the hook or the block from the SDK to code that runs, so no
warning isn't a promise that nothing's missing. Looking one up, with `inspect useSlack`, say, always
tells you what it needs.

The user can turn any permission off later, and the module keeps running and gets `not-allowed` for
those calls. So it should still make sense without each one. `openModule` takes `denied`, to try it.

`inspect` in the module's folder says whether the manifest asks for what a call needs. Whether the
user has allowed it is only known when the module runs.

## An optional permission

A Bifrost that doesn't know a permission the manifest asks for won't start the module, as it can't
tell the user what they'd be allowing. If the module does something useful without it, add
`"optional": true` and that Bifrost runs it all the same. Every permission so far is one that every
Bifrost knows, so it starts to matter with the first that comes later.

That's all it means. The user is still asked, and can turn off any permission, optional or not.
Nothing tells the module what they chose, so the only way to know is to make the call: it answers,
or it's refused with `not-allowed`, or with `not-available-yet` on a Bifrost that hasn't got it.
Draw the rest of the panel either way, and leave out or explain the part that needed it.
