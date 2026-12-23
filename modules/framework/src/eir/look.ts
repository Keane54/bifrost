// A fresh look at the module, which every plan starts from: the compiler's check of it as it is
// now, with a fingerprint of everything the check read, and the files a remedy changes, each read
// once after the check and held to what the check read, so a plan can't rest on a file that moved
// on in between.
import { existsSync, realpathSync } from 'node:fs'
import { relative, resolve, sep } from 'node:path'

import type {
  Catalogue,
  Diagnostics,
  Fingerprint,
  ModuleCompiler,
  ModuleInput,
} from '../build/compiler/index.ts'
import { buildDefaults } from '../build/files.ts'
import type { Manifest } from '../build/manifest.ts'
import { parseManifest } from '../build/manifest.ts'
import type { Read } from './files.ts'
import { readFile } from './files.ts'

// A file that isn't what the check read any more, as an author saved it in between, which a plan
// can't be made from.
export class Changed extends Error {
  readonly file: string

  constructor(file: string) {
    super(`Eir: ${file} changed while the module was checked.`)
    this.name = 'Changed'
    this.file = file
  }
}

export class Look {
  readonly module: ModuleInput
  readonly compiler: ModuleCompiler
  // The catalogue the compiler judged the module against.
  readonly catalogue: Catalogue
  readonly checked: Diagnostics & { readonly fingerprint: Fingerprint }
  readonly #files = new Map<string, Read>()

  private constructor(
    module: ModuleInput,
    compiler: ModuleCompiler,
    catalogue: Catalogue,
    checked: Diagnostics & { readonly fingerprint: Fingerprint },
  ) {
    this.module = module
    this.compiler = compiler
    this.catalogue = catalogue
    this.checked = checked
  }

  static async take(
    compiler: ModuleCompiler,
    catalogue: Catalogue,
    module: ModuleInput,
  ): Promise<Look> {
    const checked = await compiler.check(module, { fingerprint: true, files: true })
    const { fingerprint } = checked
    if (fingerprint === undefined)
      throw new Error('Eir internal error: the check has no fingerprint.')
    return new Look(module, compiler, catalogue, { ...checked, fingerprint })
  }

  // The manifest's name from the module's folder.
  get manifestFile(): string {
    return this.nameOf(this.module.manifest ?? buildDefaults.manifest)
  }

  // The module's own tsconfig's name from its folder.
  get tsconfigFile(): string {
    return this.nameOf(this.module.tsconfig ?? buildDefaults.tsconfig)
  }

  // A file as it's named from the module's folder, with / between folders, however it was given.
  nameOf(file: string): string {
    return relative(resolve(this.module.root), this.pathOf(file)).split(sep).join('/')
  }

  // A file's full path, which is the one Eir reads and the one it writes.
  pathOf(file: string): string {
    return resolve(this.module.root, file)
  }

  // Where a file really is once links are followed, from the module's own folder, with / between
  // folders, as the compiler names a file, or its name as given when it isn't there.
  realNameOf(file: string): string {
    try {
      const real = relative(
        realpathSync(resolve(this.module.root)),
        realpathSync(this.pathOf(file)),
      )
      return real.split(sep).join('/')
    } catch {
      return this.nameOf(file)
    }
  }

  // A file by its name from the module's folder, read once, which has to be the content the check
  // read when the check read it.
  read(file: string): Read {
    const name = this.nameOf(file)
    const kept = this.#files.get(name)
    if (kept !== undefined) return kept
    const read = readFile(this.pathOf(name))
    const input = this.checked.fingerprint.inputs.find(each => each.name === name)
    if (input !== undefined && input.sha256 !== read.sha256) throw new Changed(name)
    this.#files.set(name, read)
    return read
  }

  // The same for a file that may not be there, which it has to be if the check read one.
  find(file: string): Read | undefined {
    const name = this.nameOf(file)
    if (existsSync(this.pathOf(name))) return this.read(name)
    if (this.checked.fingerprint.inputs.some(each => each.name === name)) throw new Changed(name)
    return undefined
  }

  // The manifest as the build reads it, from the bytes the check read.
  manifest(): { readonly read: Read; readonly manifest: Manifest } {
    const read = this.read(this.manifestFile)
    return { read, manifest: parseManifest(read.bytes) }
  }
}

// Whether a file, named from the module's folder once links are followed, belongs to more than the
// module: one outside its folder, or one in its node_modules. Eir never edits one.
export function outsideModule(name: string): boolean {
  return name === '..' || name.startsWith('../') || name.split('/').includes('node_modules')
}
