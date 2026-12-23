// A small module to start from: one panel with a note you can save, and a Summarise button that
// asks an AI model for a one-line summary of it as a module job. Bifrost only has the panels
// named in bifrost-module.json, and Panels draws each one while it's open.
import {
  Button,
  Card,
  ErrorLine,
  Loading,
  Panels,
  Row,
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
  const [saved, save, { loading, error }] = useStorage('note', '')
  // What's in the field, which is the saved note until it's edited.
  const [draft, setDraft] = useState<string | null>(null)
  const note = draft ?? saved
  const job = useModuleJob()

  // Saving before the note has loaded would write an empty one over it.
  if (loading) return <Loading label="Loading your note" />
  return (
    <Card title="Note">
      <Stack gap={8}>
        <TextField label="Note" placeholder="Write a note" value={note} onChange={setDraft} />
        <Row gap={8}>
          <Button style="primary" onPress={() => save(note)}>
            Save
          </Button>
          <Button
            onPress={() => job.run({ prompt: 'Summarise this note in one sentence.', input: note })}
          >
            Summarise
          </Button>
        </Row>
        {error !== null && <ErrorLine>Couldn't load or save the note ({error.code}).</ErrorLine>}
        <Text tone="dim">
          Summarise sends your note to an AI model as a short job, and it waits until you press
          Refresh in the title bar.
        </Text>
        {job.loading && <Loading />}
        {job.result !== null && 'text' in job.result && <Text>{job.result.text}</Text>}
        {job.error !== null && (
          <ErrorLine>Couldn't summarise the note ({job.error.code}).</ErrorLine>
        )}
      </Stack>
    </Card>
  )
}

render(<Panels panels={{ main: () => <Notes /> }} />)
