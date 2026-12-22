---
title: Slack reader
summary: The newest messages from a channel the user picks, with a line for each way it can fail.
uses:
  - useSlackChannels
  - useSlack
  - Select
  - ErrorLine
covers:
  - no channels chosen
  - slack-not-connected, not-allowed and call-failed
---

# Slack reader

A small recipe for the tests of `bifrost-module inspect recipe`. It isn't one the SDK ships.
