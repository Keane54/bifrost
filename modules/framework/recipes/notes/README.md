---
title: Notes
summary: A note that saves as you type, and a button that asks an AI model to sum it up in a line.
uses:
  - useStorage
  - useModuleJob
  - TextField
  - permission.llm-jobs
covers:
  - text that's saved as the user types it
  - waiting for the saved note before it can be saved over
  - a load or a save that fails
  - a job while it runs, its answer and its refusal
  - an answer that goes once what it was about has changed
---

# Notes

A note that saves as you type, and a Summarise button that asks an AI model for a one-line summary
of it as a module job. The summary goes once you change the note, as it's about the old one.

It asks for `llm-jobs` and not `llm-jobs-auto`, so a Summarise waits until you press Refresh in the
panel's title bar.
