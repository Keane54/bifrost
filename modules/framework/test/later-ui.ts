// The SDK an author would install once some blocks, props, choices and icons had come later than
// the framework baseline: this framework's own source with the files the generator makes of the
// protocol's made-up ui 2 and 3 (protocol/test/later-ui.ts), and nothing else of it changed. So
// what it exports, how its types behave and what its harness refuses all come from the generator.
import { laterUIFiles } from '../../protocol/test/later-ui.ts'
import { sdkWorkspace } from './later-options.ts'

const source = 'modules/framework/src/'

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
