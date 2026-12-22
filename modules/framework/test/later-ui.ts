// The SDK an author would install once some blocks, props, choices and icons had come later than
// the framework baseline: this framework's own source with the files the generator makes of the
// protocol's made-up ui 2 and 3 (protocol/test/later-ui.ts), and nothing else of it changed. So
// what it exports, how its types behave and what its harness refuses all come from the generator.
import { laterUIFiles } from '../../protocol/test/later-ui.ts'
import { blocks } from '../src/blocks/generated/rules.ts'
import { sdkWorkspace } from './later-options.ts'

const source = 'modules/framework/src/'

// The file beside the fixture that has what an author listed of a block (raising.tsx): all that the
// real one takes, so the day a real prop or tone comes it's in there too.
const named = (names: readonly string[], value: unknown) =>
  JSON.stringify(Object.fromEntries(names.map(name => [name, value])))
const cardProps = named([...Object.keys(blocks.Card.props), 'children'], true)
const colours = named(blocks.Badge.props.tone.values, '')
export const today = {
  'src/today.ts':
    `export const cardProps = ${cardProps} as const\n` + `export const colours = ${colours}\n`,
}

// Builds it in a new temporary folder and gives the folder, for the caller to remove.
export const laterUIWorkspace = (files = laterUIFiles()): string =>
  sdkWorkspace(
    Object.fromEntries(
      [...files].flatMap(([path, text]) =>
        path.startsWith(source) ? [[path.slice(source.length), text]] : [],
      ),
    ),
    ['tsconfig.build.json', 'tsconfig.build-node.json'],
  )
