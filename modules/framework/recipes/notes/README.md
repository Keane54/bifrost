---
title: Notes
summary: A note you can save, and a button that asks an AI model to sum it up in a line.
uses:
  - useStorage
  - useModuleJob
  - TextField
  - permission.llm-jobs
covers:
  - text the user types, kept apart from what's saved
  - waiting for the saved note before it can be saved over
  - a load or a save that fails
  - a job while it runs, its answer and its refusal
---

# Notes

A note you can save, and a Summarise button that asks an AI model for a one-line summary of it as a
module job.

It asks for `llm-jobs` and not `llm-jobs-auto`, so a Summarise waits until you press Refresh in the
panel's title bar.
