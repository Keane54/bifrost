// Moving a tsconfig made before the SDK's module config onto it, as BF-CAP-005 asks when the
// module's settings bring in APIs Bifrost may not have: the config it names goes into extends,
// last, so it wins over anything the tsconfig already extends, and the settings the tsconfig sets
// itself that would still override it come out. Everything else, comments, formatting and unrelated
// settings, stays as it was. A setting that comes from a config it extends is named and left alone,
// as the module config now comes after it, and a tsconfig outside the module's folder is never
// edited. The preview reads the new text in place of the file, so it's checked exactly as it will
// be once it's saved.
import type { Diagnostics, ModuleDiagnostic } from '../build/compiler/index.ts'
import { applyEdits } from './files.ts'
import type { Remedy, Request } from './index.ts'
import { appendElement, insertMember, memberOf, removeMembers, replaceValue } from './json-edits.ts'

type Extends = Extract<ModuleDiagnostic, { code: 'BF-CAP-005' }>

const extendsDiagnostic = (diagnostics: readonly ModuleDiagnostic[]): Extends | undefined =>
  diagnostics.find(
    (each): each is Extends => each.code === 'BF-CAP-005' && each.setting === 'extends',
  )

export const moduleConfig: Remedy<Request & { readonly remedy: 'extend-module-config' }> = {
  async propose(look) {
    const found = extendsDiagnostic(look.checked.diagnostics)
    if (found === undefined || found.extends === undefined) {
      return { kind: 'unchanged', details: { reason: 'extends-module-config' } }
    }
    const { file, extends: config, remove = [] } = found
    if (file.startsWith('../') || file.split('/').includes('node_modules')) {
      return { kind: 'refused', refusal: 'outside-module', details: { file } }
    }
    const read = look.read(file)
    const layout = await look.compiler.layout(read.text)
    if (layout === undefined) throw new Error(`Eir internal error: ${file} has no layout.`)
    const value = JSON.stringify(config)
    const edits = []
    const named = memberOf(layout, 'extends')
    if (named === undefined) {
      edits.push(insertMember(read.text, layout, 'extends', value, 0))
    } else if (named.value.elements !== undefined) {
      edits.push(appendElement(read.text, named, value))
    } else {
      const was = read.text.slice(named.value.start, named.value.end)
      edits.push(replaceValue(named, `[${was}, ${value}]`))
    }
    const options = memberOf(layout, 'compilerOptions')?.value.object
    const removes = remove.filter(setting => options && memberOf(options, setting))
    // Taken out together, as two next to each other share the comma between them.
    if (options !== undefined) edits.push(...removeMembers(read.text, options, removes))
    const after = applyEdits(read.text, edits)
    return {
      kind: 'change',
      changes: { tsconfig: { file, text: after } },
      edits: [{ file, read, after }],
      details: {
        extends: config,
        removes,
        inherited: remove.filter(setting => !removes.includes(setting)),
      },
    }
  },

  // A preview that still says the tsconfig doesn't use the module config hasn't done what the
  // migration is for.
  refusal(preview: Diagnostics) {
    return extendsDiagnostic(preview.diagnostics) === undefined ? undefined : 'unresolved'
  },
}
