import {
  ErrorLine,
  Panels,
  render,
  Select,
  useSlackChannels,
} from '@bifrost-modules/module-framework'

function Reader() {
  const { channels, error } = useSlackChannels()
  if (error !== null) return <ErrorLine>{error.message}</ErrorLine>
  return <Select options={channels.map(({ id, name }) => ({ value: id, label: name }))} />
}

render(<Panels panels={{ main: Reader }} />)
