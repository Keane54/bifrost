// Checks one module and previews two changes to it in a process of its own, for the test that
// shows the module compiler writes nothing anywhere, and prints the results as JSON.
//
// Usage: node test/module-compiler-run.ts <module folder>
import { ModuleCompiler } from '../src/build/compiler/index.ts'
import { catalogue, sdk } from './module-compiler-fixture.ts'

const [root = ''] = process.argv.slice(2)
const compiler = new ModuleCompiler({ catalogue, sdk })
try {
  const checked = await compiler.check({ root })
  const raised = await compiler.simulate({ root }, { requires: { slack: 3 } })
  const lowered = await compiler.simulate({ root }, { requires: { slack: 1 } })
  console.log(JSON.stringify({ checked, raised, lowered }))
} finally {
  compiler.close()
}
