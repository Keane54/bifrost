import {
  Button,
  ErrorLine,
  Loading,
  Panels,
  render,
  Stack,
  Text,
  useStorage,
} from '@bifrost-modules/module-framework'

function Counter() {
  const [count, setCount, { loading, error }] = useStorage('count', 0)

  if (loading) return <Loading />
  return (
    <Stack align="leading">
      <Text>{`Count: ${count}`}</Text>
      <Button onPress={() => setCount(count + 1)}>Add one</Button>
      {error && <ErrorLine>Couldn't load or save the count.</ErrorLine>}
    </Stack>
  )
}

render(<Panels panels={{ main: () => <Counter /> }} />)
