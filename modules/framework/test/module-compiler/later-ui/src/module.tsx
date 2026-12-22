// A module that draws every piece, for a test to run on Bifrosts of each revision. The counter is
// inside a Card with a later prop, so it shows React keeps what's in one when it draws it again.
import { Button, Card, ifSupported, Panels, render, Stack } from '@bifrost-modules/module-framework'
import { useState } from 'react'

import { Between, type Build, Builds, Others, Section, State, Summary } from './pieces'

const builds: Build[] = [{ name: 'Main', when: 'today', state: 'running' }]

function Counter() {
  const [count, setCount] = useState(0)
  return <Button label={`Pressed ${count}`} onPress={() => setCount(count + 1)} />
}

function Main() {
  const [again, setAgain] = useState(0)
  return (
    <Stack>
      <Summary when="today" />
      <Between />
      <State state="running" />
      <Builds builds={builds} fold={state => console.log(`Folded ${state}`)} />
      <Section title="Section" motto="mine" />
      <Section title="Without" />
      <Others />
      <Card title="Counter" {...ifSupported(Card, { motto: `Drawn ${again}` })}>
        <Counter />
      </Card>
      <Button label="Again" onPress={() => setAgain(again + 1)} />
    </Stack>
  )
}

render(<Panels panels={{ main: Main }} />)
