// Builds the test module into dist/, the demo module into dist-demo/ and the Slack demo into
// dist-slack/ with the framework's buildModule, as an author's module builds: each folder gets
// module.js, one script the host runs as it is, and its manifest beside it as bifrost-module.json
// with the SHA-256 of that module.js as codeSha256, so each is a module folder Bifrost can load,
// and install. The two demos also get their sample data as sample-data.json, so Use sample data
// has an answer for every call they make. The build checks each manifest and the sample data as
// Bifrost will.
// Run: node build.ts, once pnpm build in modules has built the framework's lib/, which this takes.
import { relative } from 'node:path'

import { buildModule } from '@bifrost-modules/module-framework/build'

const root = import.meta.dirname

// The test module's script, which the tests bundle the same way.
export const testModule = { entry: 'src/app.tsx', manifest: 'bifrost-module.json', out: 'dist' }

// The Slack demo, which the tests run against its sample data.
export const slackDemo = {
  entry: 'src/slack-demo.tsx',
  manifest: 'slack-demo-module.json',
  sampleData: 'slack-demo-sample-data.json',
  out: 'dist-slack',
}

export const modules = [
  testModule,
  {
    entry: 'src/demo.tsx',
    manifest: 'demo-module.json',
    sampleData: 'demo-sample-data.json',
    out: 'dist-demo',
  },
  slackDemo,
]

// Node says whether a script was run directly from 24.2, and the workspace needs 26.13 or later
// anyway. On an older one this would quietly build nothing and leave an old dist/ in place, so it
// stops instead.
if (import.meta.main === undefined) {
  throw new Error('build.ts needs Node 26.13 or later, which sets import.meta.main.')
}
if (import.meta.main) {
  for (const module of modules) {
    const built = await buildModule({ root, ...module })
    console.log(`${relative(root, built.out)}/module.js: ${built.bytes} bytes`)
  }
}
