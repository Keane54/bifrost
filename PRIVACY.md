# Privacy

Bifrost runs on your Mac. There's no Bifrost server and no account, and Bifrost doesn't collect
analytics or send anything about you to its developers.

## Slack

When you connect Slack in Settings > Modules, Bifrost keeps its two Slack tokens in your Mac's
keychain and nowhere else. It asks Slack for the messages and names of public channels and for
people's names, and nothing more, so it never reads direct messages or private channels.

Bifrost only reads a channel for a module you've allowed to read Slack, only the channels you picked
for that module, and only while one of the module's panels is open. The one time it reads more is
when you pick: the channel picker lists the workspace's public channels so you can choose from them,
and that can happen with no module open.

Message text, channel names and people's names stay in memory only. Messages go a minute after the
module that read them stops, or after 30 minutes with nothing asking for them, names go after an
hour, and Bifrost's own copy of all of it goes when Bifrost quits or you disconnect. A module that's
open can still hold what it's already read until its panels close. On disk Bifrost keeps the
workspace's name, ID and address, your own Slack user ID and, if you use one, your own Slack app's
client ID, and for each module the IDs of the channels you picked. Bifrost itself never writes a
message, or anyone else's name, to disk. A module could copy what it reads into its own notes, so
only give slack-read to a module you trust, and remove the module to delete them.

A module can keep its own short notes in a small store on your Mac, which is deleted with the
module. If a module asks the AI tool you already use in Bifrost to summarise messages, that text
goes to the tool's provider under your own account, as anything you send it would.

## What you've typed and not sent

So a restart doesn't lose it, Bifrost keeps the message you haven't sent to each session, and the
prompt of a New session you haven't started, in `unsent-text.json` in
`~/Library/Application Support/Bifrost`. Only your Mac user can read the file, and its text never
goes into a log. A message goes from it when you send it or delete its session in Bifrost. If the
session went some other way, the message stays there until you delete the file while Bifrost is
closed. If the file was ever damaged, a copy of it called `unsent-text.json.unreadable` stays beside
it until you delete that too.

## Links

A module you've allowed to open links can only open one when you click it. Links to the sites it
named, which the approval showed you, open straight away in your browser, any other link asks first
and shows you the whole address, and one that looks like it holds a token or key isn't opened. A
link carries whatever's in its address to that site, so only allow sites you trust.

## Removing your data

Disconnect Slack in Settings > Modules to cancel Bifrost's tokens at Slack and delete them, and the
workspace, from your Mac, or remove a module to delete its store and the channels you picked for it.
You can also remove the app from your Slack workspace's settings at any time.

## Other services

Bifrost talks to GitHub and to your AI tool using your own logins, and checks GitHub for its own
updates.

## Questions

Email ollyfudgey5@gmail.com if you've got a question about any of this.
