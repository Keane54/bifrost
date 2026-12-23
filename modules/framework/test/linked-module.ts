// A module in a temporary folder with this framework and the real React linked into it, as pnpm
// links an installed one, and the settings the scaffold gives, for the tests that check or build
// one against the SDK an author has. It reads the built lib/, so pnpm build comes first. The folder
// goes when the test ends.
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'

import type { TestContext } from 'vitest'

import type { ModuleDiagnostic } from '../src/build/compiler/index.ts'
import {
  frameworkAccess,
  frameworkCatalogue,
  frameworkSdk,
  ModuleCompiler,
} from '../src/build/compiler/index.ts'
import { withRealReact } from './module-compiler-fixture.ts'
import { manifest } from './temp-module.ts'

const framework = join(import.meta.dirname, '..')

export interface LinkedModule {
  // Each permission by its id, optional with ? after it.
  readonly permissions?: readonly string[]
  readonly files: Readonly<Record<string, string>>
}

export function linkedModule(
  t: Pick<TestContext, 'onTestFinished'>,
  { permissions = [], files }: LinkedModule,
): string {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-linked-module-')))
  t.onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  const asked = permissions.map(id => ({
    id: id.replace(/\?$/, ''),
    reason: 'For the tests.',
    ...(id.endsWith('?') ? { optional: true } : {}),
  }))
  const dependencies = { react: '*', [frameworkSdk.specifier]: '*' }
  const compilerOptions = {
    strict: true,
    module: 'preserve',
    moduleResolution: 'bundler',
    jsx: 'react-jsx',
    verbatimModuleSyntax: true,
    allowImportingTsExtensions: true,
    noEmit: true,
  }
  const all: Record<string, string> = {
    'package.json': JSON.stringify({ name: 'linked', type: 'module', dependencies }),
    'tsconfig.json': JSON.stringify({
      extends: `${frameworkSdk.specifier}/tsconfig.module.json`,
      compilerOptions,
      include: ['src'],
    }),
    'bifrost-module.json': JSON.stringify(
      manifest(asked.length === 0 ? {} : { permissions: asked }),
    ),
    ...files,
  }
  for (const [name, text] of Object.entries(all)) {
    mkdirSync(dirname(join(root, name)), { recursive: true })
    writeFileSync(join(root, name), text)
  }
  mkdirSync(join(root, 'node_modules', dirname(frameworkSdk.specifier)), { recursive: true })
  symlinkSync(framework, join(root, 'node_modules', frameworkSdk.specifier))
  withRealReact(root)
  return root
}

// What a check of the module finds, against the framework itself, as a build's check does.
export const againstFramework = {
  catalogue: frameworkCatalogue,
  sdk: frameworkSdk,
  access: frameworkAccess,
}

export async function checked(root: string): Promise<readonly ModuleDiagnostic[]> {
  const compiler = new ModuleCompiler(againstFramework)
  try {
    return (await compiler.check({ root })).diagnostics
  } finally {
    compiler.close()
  }
}
