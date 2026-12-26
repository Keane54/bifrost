// A small module to start from: one panel with a note that saves as you type, and a Summarise
// button that asks an AI model for a one-line summary of it as a module job. Bifrost only has the
// panels named in bifrost-module.json, and Panels draws each one while it's open.
import {
  Button,
  Card,
  ErrorLine,
  Loading,
  Panels,
  render,
  Stack,
  Text,
  TextField,
  useModuleJob,
  useStorage,
} from '@bifrost-modules/module-framework'
import { useState } from 'react'

function Notes() {
  // Storage is for what the module works out itself, plus links and ids, and this note is fine
  // as it's the user's own. Don't keep a copy of something someone wrote elsewhere (a close
  // paraphrase counts), or anyone's name. Keep a link or an id instead, and fetch the text when
  // you show it.
  //
  // Nothing says when the panel closes, so the field saves each change rather than wait for a
  // button, which would lose whatever wasn't saved by then.
  const [note, setNote, { loading, error }] = useStorage('note', '')
  const job = useModuleJob()
  // The note the last job was given, as its summary says nothing about one that's changed since.
  const [asked, setAsked] = useState('')

  // Saving before the note has loaded would write over it.
  if (loading) return <Loading label="Loading your note" />

  const summarise = () => {
    setAsked(note)
    job.run({ prompt: 'Summarise this note in one sentence.', input: note })
  }
  // The last answer stays in result while a newer job runs, and after one that fails.
  const answered = !job.loading && job.error === null && note === asked
  return (
    <Card title="Note">
      <Stack gap={8}>
        <TextField label="Note" placeholder="Write a note" value={note} onChange={setNote} />
        {/* Each press is a job of its own, which counts against the user's plan. */}
        <Button onPress={summarise} disabled={job.loading || note.trim() === ''}>
          Summarise
        </Button>
        {error !== null && <ErrorLine>Couldn't load or save the note ({error.code}).</ErrorLine>}
        <Text tone="dim">
          Summarise sends your note to an AI model as a short job, and it waits until you press
          Refresh in the title bar.
        </Text>
        {job.loading && <Loading />}
        {answered && job.result !== null && 'text' in job.result && <Text>{job.result.text}</Text>}
        {job.error !== null && (
          <ErrorLine>Couldn't summarise the note ({job.error.code}).</ErrorLine>
        )}
      </Stack>
    </Card>
  )
}

render(<Panels panels={{ main: () => <Notes /> }} />)
