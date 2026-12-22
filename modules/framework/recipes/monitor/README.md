---
title: Usage monitor
summary: Checks plan usage every minute while its panel is open, and warns at a level the user picks.
uses:
  - useCall
  - bifrost.usage
  - useNotify
  - useStorage
  - permission.read-usage
  - permission.notify
covers:
  - polling that stops when the panel closes
  - an optional permission the user said no to
  - a setting that's saved
  - a failed check that puts itself right
  - loading, and nothing to show yet
---

# Usage monitor

How much of your plan you've used, checked every minute, with a warning once it reaches the level
you pick.

**It only watches while its panel is open.** Bifrost stops a module when its last panel closes, so
nothing is checked and no notification comes until you open it again. A minimised panel still counts
as open.

Notifications are optional. If you don't allow them, the panel still shows the warning.
