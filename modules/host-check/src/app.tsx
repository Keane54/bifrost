// The test module of the host check: one panel with a text field, a line that shows the filter and
// 50 cards with a button each, which makes a first tree of about 800 nodes. As it starts it also
// logs the lines of checks.ts, which the check app reads to prove what the host gives a module and
// what it leaves out.
import {
  Badge,
  Button,
  Card,
  Heading,
  Panel,
  Row,
  Stack,
  Text,
  TextField,
  render,
} from '@bifrost-modules/module-framework'
import { useState } from 'react'

import { start } from './checks.ts'

const EFFORT = ['low', 'medium', 'high']

function OpportunityCard({ index }: { index: number }) {
  const [likes, setLikes] = useState(0)
  return (
    <Card>
      <Heading>Opportunity {index + 1}</Heading>
      <Text>
        Move job {index + 1} to a cheaper model. Saves about {((index * 7) % 40) + 5} minutes each
        day.
      </Text>
      <Row>
        <Badge tone="neutral">{EFFORT[index % 3]}</Badge>
        <Button label="Discuss" onPress={() => setLikes(n => n + 1)}>
          Liked {likes}
        </Button>
      </Row>
    </Card>
  )
}

// The root takes only panels, and "main" is the one panel in bifrost-module.json.
function CardsApp() {
  const [filter, setFilter] = useState('')
  return (
    <Panel id="main">
      <Stack gap={8}>
        <TextField
          label="Filter"
          value={filter}
          onChange={text => setFilter(text)}
        />
        <Text>Filter: {filter}</Text>
        {Array.from({ length: 50 }, (_, index) => (
          // biome-ignore lint/suspicious/noArrayIndexKey: the 50 cards never move
          <OpportunityCard key={index} index={index} />
        ))}
      </Stack>
    </Panel>
  )
}

start(() => render(<CardsApp />))
