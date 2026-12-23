// A lab proof of TypeScript 7.1's public compiler API, pinned in this package on its own so the
// proof doesn't depend on the workspace's compiler. Each test drives the real compiler through one
// of the public entry points, typescript/sync, typescript/async, typescript/fs and typescript/ast,
// and the test files only type-check if the package's declarations match what they use. 7.0.2 had
// the same pieces under typescript/unstable/*, with a single latest snapshot and filesystem
// callbacks fixed when the client started, where 7.1 builds snapshots from each other and takes a
// filesystem with each request.
import assert from 'node:assert/strict'
import { mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  getTouchingPropertyName,
  isCallExpression,
  isPropertyAccessExpression,
} from 'typescript/ast'
import { API as AsyncAPI } from 'typescript/async'
import type { FileSystemCallbacks } from 'typescript/fs'
import { createFileSystemLayer, createFileSystemWithLib, serverFS } from 'typescript/fs'
import type { Diagnostic, Program, SyntheticProjectId } from 'typescript/sync'
import { API } from 'typescript/sync'
import type { TestContext } from 'vitest'
import { test } from 'vitest'

const pin = '7.1.2'

// A client whose two optional methods differ only in whether search is there yet, and a file that
// calls search unguarded next to an ordinary type error.
const client = (searchIsOptional: boolean) =>
  [
    'export interface Slack {',
    '  history(channel: string): Promise<string[]>',
    `  search${searchIsOptional ? '?' : ''}(query: string): Promise<string[]>`,
    '}',
    'export declare const slack: Slack',
    '',
  ].join('\n')
const caller = [
  "import { slack } from './client.ts'",
  "void slack.search('x')",
  "const count: number = 'one'",
  'export {}',
  '',
].join('\n')
const options = {
  strict: true,
  lib: ['es2022'],
  types: [],
  noEmit: true,
  module: 199 as const, // NodeNext, as the ModuleKind enum numbers it
  allowImportingTsExtensions: true,
}

// Every read goes to the operating system, as an unset callback would, but a write or a removal
// stops the compiler, which proves a check never writes.
const readOnly: FileSystemCallbacks = {
  directoryExists: serverFS.useOS,
  fileExists: serverFS.useOS,
  getAccessibleEntries: serverFS.useOS,
  readFile: serverFS.useOS,
  realpath: serverFS.useOS,
  stat: serverFS.useOS,
  writeFile: serverFS.error,
  removeFile: serverFS.error,
}

function codes(diagnostics: readonly Diagnostic[]): number[] {
  return diagnostics.map(each => each.code)
}

// The program the snapshot made, as its created programs are a tuple of the ones asked for.
function only(programs: readonly Program<SyntheticProjectId>[]): Program<SyntheticProjectId> {
  assert.equal(programs.length, 1)
  return programs[0] as Program<SyntheticProjectId>
}

function tempFolder(t: TestContext): string {
  const folder = mkdtempSync(join(tmpdir(), 'bifrost-capcheck-'))
  t.onTestFinished(() => rmSync(folder, { recursive: true, force: true }))
  return folder
}

test('thePublicEntryPointsAreThereAndTheUnstableOnesAreGone', async () => {
  const require = createRequire(import.meta.url)
  const manifest = JSON.parse(readFileSync(require.resolve('typescript/package.json'), 'utf8'))
  assert.equal(manifest.version, pin)
  // Node's own resolver finds each entry, as an import here goes through Vitest's loader, which
  // refuses a path the package doesn't export without Node's error code.
  for (const entry of ['sync', 'async', 'fs', 'ast', 'path', 'proto']) {
    assert.ok(manifest.exports[`./${entry}`], entry)
    await import(import.meta.resolve(`typescript/${entry}`))
  }
  for (const entry of ['unstable/sync', 'unstable/async', 'unstable/fs', 'unstable/ast']) {
    assert.throws(() => import.meta.resolve(`typescript/${entry}`), {
      code: 'ERR_PACKAGE_PATH_NOT_EXPORTED',
    })
  }
})

test('aVirtualFileSystemWithTheLibsChecksAProgramInMemory', () => {
  const api = new API({ cwd: '/lab', fs: readOnly })
  try {
    const files = [
      ['/lab/client.ts', client(true)],
      ['/lab/caller.ts', caller],
    ] as const
    const snapshot = api.createSnapshot({
      fileSystem: createFileSystemWithLib(files),
      createPrograms: [{ rootFiles: ['/lab/caller.ts'], compilerOptions: options }],
    })
    const program = only(snapshot.operation.createdPrograms)
    const diagnostics = program.getSemanticDiagnostics()
    assert.deepEqual(codes(diagnostics), [2722, 2322])
    // Lines and characters count from zero, and the call's error covers its callee.
    assert.deepEqual(diagnostics[0]?.startPosition, { line: 1, character: 5 })
    assert.equal(caller.slice(diagnostics[0]?.pos, diagnostics[0]?.end), 'slack.search')
    // Besides the two files, the program holds only the compiler's own libraries, which the
    // filesystem mounts from the compiler's package.
    const names = program.getSourceFileNames()
    assert.deepEqual(names.filter(name => name.startsWith('/lab/')).sort(), [
      '/lab/caller.ts',
      '/lab/client.ts',
    ])
    for (const name of names.filter(name => !name.startsWith('/lab/'))) {
      assert.match(name, /\/lib\.[\w.]+\.d\.ts$/)
    }
    snapshot.dispose()
  } finally {
    api.close()
  }
})

// A layer on its own marks a synthetic program's project dirty without rebuilding it, and the
// derived snapshot hands back the old program, so it gives the old answer both ways round: an
// optional search made required keeps its error, and a required one made optional never gets one.
// A change notification or invalidateAll doesn't help, with incremental on or off. Ensuring the
// program, or reconfiguring it with the same id and options, rebuilds it.
for (const incremental of [false, true]) {
  for (const [from, to] of [
    [true, false],
    [false, true],
  ] as const) {
    const direction = from ? 'OptionalToRequired' : 'RequiredToOptional'
    const name = `aDerivedSnapshotSeesALayerOnlyOnceItsProgramIsRebuilt${direction}`
    test(incremental ? `${name}Incremental` : name, () => {
      const compilerOptions = { ...options, incremental }
      const before = from ? [2722, 2322] : [2322]
      const after = to ? [2722, 2322] : [2322]
      const api = new API({ cwd: '/lab', fs: readOnly })
      try {
        const base = api.createSnapshot({
          fileSystem: createFileSystemWithLib([
            ['/lab/client.ts', client(from)],
            ['/lab/caller.ts', caller],
          ]),
          createPrograms: [{ rootFiles: ['/lab/caller.ts'], compilerOptions }],
        })
        const program = only(base.operation.createdPrograms)
        assert.deepEqual(codes(program.getSemanticDiagnostics()), before)
        assert.equal(base.getProject(program.id)?.dirty, false)

        const layer = () => createFileSystemLayer([['/lab/client.ts', client(to)]])
        for (const fileNotifications of [
          undefined,
          { changed: ['/lab/client.ts'] },
          { invalidateAll: true },
        ]) {
          const stale = base.update({ fileSystem: layer(), fileNotifications })
          assert.equal(stale.getProject(program.id)?.dirty, true)
          const old = stale.getProgram(program.id)
          assert.deepEqual(codes(old?.getSemanticDiagnostics() ?? []), before)
          stale.dispose()
        }

        const rebuilds = [
          { ensurePrograms: [program.id] },
          {
            reconfigurePrograms: [
              { id: program.id, rootFiles: ['/lab/caller.ts'], compilerOptions },
            ],
          },
        ]
        for (const rebuild of rebuilds) {
          const derived = base.update({ fileSystem: layer(), ...rebuild })
          assert.equal(derived.getProject(program.id)?.dirty, false)
          const rebuilt = derived.getProgram(program.id)
          assert.ok(rebuilt !== undefined && rebuilt !== program)
          assert.deepEqual(codes(rebuilt.getSemanticDiagnostics()), after)
          derived.dispose()
          assert.equal(derived.isDisposed(), true)
        }
        // The base keeps its own answer throughout, so a preview can hold both.
        assert.deepEqual(codes(program.getSemanticDiagnostics()), before)
        assert.equal(base.isDisposed(), false)
        base.dispose()
        assert.equal(base.isDisposed(), true)
        assert.throws(() => program.getSemanticDiagnostics())
      } finally {
        api.close()
      }
    })
  }
}

test('theCheckerAndTheTreeFindWhereACalleeWasDeclared', () => {
  const api = new API({ cwd: '/lab', fs: readOnly })
  try {
    const snapshot = api.createSnapshot({
      fileSystem: createFileSystemWithLib([
        ['/lab/client.ts', client(true)],
        ['/lab/caller.ts', caller],
      ]),
      createPrograms: [{ rootFiles: ['/lab/caller.ts'], compilerOptions: options }],
    })
    const program = only(snapshot.operation.createdPrograms)
    const [unguarded] = program.getSemanticDiagnostics()
    assert.ok(unguarded !== undefined)
    const { checker } = program.getProject()

    const symbol = checker.getSymbolAtPosition('/lab/caller.ts', unguarded.end - 1)
    assert.equal(symbol?.name, 'search')
    assert.equal(symbol?.getParent()?.name, 'Slack')
    assert.deepEqual(
      symbol?.declarations.map(each => each.path),
      ['/lab/client.ts'],
    )
    assert.equal(checker.getFullyQualifiedName(symbol), '"/lab/client".Slack.search')

    // The same name through the tree: the touching name sits in a property access that's the
    // callee of a call.
    const file = program.getSourceFile('/lab/caller.ts')
    assert.ok(file !== undefined)
    const name = getTouchingPropertyName(file, unguarded.end - 1)
    const access = name.parent
    assert.ok(isPropertyAccessExpression(access) && isCallExpression(access.parent))
    assert.equal(access.getText(file), 'slack.search')
    assert.equal(checker.getSymbolAtLocation(access.name)?.name, 'search')
    snapshot.dispose()
  } finally {
    api.close()
  }
})

test('theAsyncClientGivesTheSameAnswer', async () => {
  const api = new AsyncAPI({ cwd: '/lab', fs: readOnly })
  try {
    const snapshot = await api.createSnapshot({
      fileSystem: createFileSystemWithLib([
        ['/lab/client.ts', client(true)],
        ['/lab/caller.ts', caller],
      ]),
      createPrograms: [{ rootFiles: ['/lab/caller.ts'], compilerOptions: options }],
    })
    const [program] = snapshot.operation.createdPrograms
    assert.ok(program !== undefined)
    assert.deepEqual(codes(await program.getSemanticDiagnostics()), [2722, 2322])
    await snapshot.dispose()
  } finally {
    await api.close()
  }
})

test('aLayerOverTheRealDiskReplacesOneFileAndWritesNothing', t => {
  const folder = tempFolder(t)
  writeFileSync(join(folder, 'client.ts'), client(true))
  writeFileSync(join(folder, 'caller.ts'), caller)
  const before = listing(folder)

  const api = new API({ cwd: folder, fs: readOnly })
  try {
    const snapshot = api.createSnapshot({
      fileSystem: createFileSystemLayer([[join(folder, 'client.ts'), client(false)]]),
      createPrograms: [{ rootFiles: [join(folder, 'caller.ts')], compilerOptions: options }],
    })
    const program = only(snapshot.operation.createdPrograms)
    // The caller came from the disk, the client from the layer, and the libraries from the
    // compiler, which a layer reaches through the host's filesystem.
    assert.deepEqual(codes(program.getSemanticDiagnostics()), [2322])
    snapshot.dispose()
  } finally {
    api.close()
  }
  assert.deepEqual(listing(folder), before)
  assert.equal(readFileSync(join(folder, 'client.ts'), 'utf8'), client(true))
})

// Every file under a folder with its size and modification time, to show nothing was written.
function listing(folder: string): string[] {
  return readdirSync(folder, { recursive: true })
    .map(String)
    .sort()
    .map(path => {
      const { size, mtimeMs } = statSync(join(folder, path))
      return `${path} ${size} ${mtimeMs}`
    })
}
