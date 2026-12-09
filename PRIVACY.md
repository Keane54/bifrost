# Privacy

Bifrost runs on your Mac. There's no Bifrost server and no account, and Bifrost doesn't collect
analytics or send anything about you to its developers.

## Slack

When you connect Slack, Bifrost keeps its Slack token in your Mac's keychain. It reads only the
public channels you pick for each module, and only while a module that uses them is open.

Message text stays in memory and is gone when Bifrost quits. On disk Bifrost keeps only
references, such as channel IDs and message times, so it can fetch messages again later. Names
and profile photos are fetched when they're shown, never stored.

A module can keep its own short notes in a small store on your Mac, which is deleted with the
module. If a module asks the AI tool you already use in Bifrost to summarise messages, that text
goes to the tool's provider under your own account, as anything you send it would.

## Removing your data

Disconnect Slack in Bifrost's Settings to delete the token, or remove a module to delete its
store. You can also remove the app from your Slack workspace's settings at any time.

## Other services

Bifrost talks to GitHub and to your AI tool using your own logins, and checks GitHub for its own
updates.

## Questions

Email ollyfudgey5@gmail.com if you've got a question about any of this.
