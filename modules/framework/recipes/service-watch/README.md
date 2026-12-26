---
title: Service watch
summary: Lists the services Bifrost checks, opens the details of one, and warns when it gets worse.
uses:
  - useCall
  - bifrost.serviceStatus
  - useNotify
  - useStorage
  - Segmented
  - permission.read-service-status
  - permission.notify
covers:
  - a list whose rows open their details
  - a settings page
  - a check that goes on while settings show
  - a notification for a change, and only once
  - items the user has muted
---

# Service watch

The services Bifrost checks, with how each one is doing. Details opens under a service, with its
incidents and a button to mute it, and Settings has what to show, when to notify you and how often
to check.

**It only watches while its panel is open.** Bifrost stops a module when its last panel closes, so
nothing is checked and no notification comes until you open it again. A minimised panel still counts
as open.

Notifications are optional. If you don't allow them, the list still shows how each service is doing.
