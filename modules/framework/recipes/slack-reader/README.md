---
title: Slack reader
summary: The ten newest messages in a Slack channel the user picks, with a link to each one.
uses:
  - useSlackChannels
  - useSlack
  - useSlackUser
  - slackText
  - SourceLink
  - permission.slack-read
covers:
  - a channel picker that remembers the choice
  - no channels chosen
  - a page that's still pending
  - a channel with no messages
  - slack-not-connected and not-allowed
  - call-failed, with a way to try again
---

# Slack reader

The ten newest messages in a Slack channel, each with who wrote it, when, and a link that opens it
in Slack. It starts on the first channel you've chosen for it and remembers the one you pick.

It only keeps the channel's id. The messages and names stay in Slack and are read again each time.

Nothing watches Slack while the panel is open, so press Refresh to see newer messages.
