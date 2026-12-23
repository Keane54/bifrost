// Raising the module's minimum of a capability, as bifrost-module fix --require slack@3 asks: the
// manifest's requires entry for it set to the revision, by changing that entry's value or adding
// one, with every other byte of the manifest as it was. It's only ever what the author asked for,
// and never a change that does nothing: when the module's minimum is already that revision or
// above, whatever set it, the baseline, a permission or requires, there's nothing to change. Only
// a revision the build would take and this SDK supports can be already guaranteed, though: one
// outside the range Bifrost takes fails the build's own manifest check first, 0 among them, and
// one this SDK can't meet goes on to the preview, whose own BF-CAP-002 refuses it, even when the
// module already requires it. The manifest written is exactly the one the preview checks,
// proposedManifest's. With the catalogue's history of Bifrost releases, it names the releases the
// raised minimum leaves behind. Raising ui brings the editor's types along (editor-types.ts), and
// when only they are behind, they're all it changes.
import { dirname } from 'node:path/posix'

import type {
  Catalogue,
  Diagnostics,
  JsonObjectLayout,
  SdkBinding,
} from '../build/compiler/index.ts'
import { proposedManifest } from '../build/compiler/index.ts'
import { buildDefaults } from '../build/files.ts'
import { byCodePoint, checkRequires, parseManifest } from '../build/manifest.ts'
import { editorTypesEdit, editorTypesFile, sureOf } from './editor-types.ts'
import { applyEdits, encode } from './files.ts'
import type { Edit, Remedy, Request } from './index.ts'
import { insertMember, memberOf, replaceValue } from './json-edits.ts'
import { type Look, outsideModule } from './look.ts'
import { canonical } from './plan-id.ts'

export const raiseMinimum: Remedy<Request & { readonly remedy: 'raise-minimum' }> = {
  async propose(look, request, sdk) {
    const { capability, revision } = request
    const { checked } = look
    // The build's own check of the entry asked for, which refuses a revision outside the range
    // Bifrost takes before anything else is worked out.
    checkRequires({ [capability]: revision })
    const minimum = checked.minimums[capability]
    const known = look.catalogue.capabilities.find(each => each.name === capability)
    const supported = known !== undefined && revision <= known.latest
    if (supported && minimum !== undefined && revision <= minimum) {
      const edits = editorTypes(look, capability, minimum, sdk)
      if (edits.length > 0) return { kind: 'change', changes: {}, edits, details: { excludes: [] } }
      const permission = checked.permissions?.[capability]
      return {
        kind: 'unchanged',
        details: {
          reason: 'guaranteed',
          capability,
          revision,
          minimum,
          source: checked.sources[capability],
          ...(permission === undefined ? {} : { permission }),
        },
      }
    }
    // A manifest that's a link to a file outside the module, or into its node_modules, belongs to
    // more than the module, as a tsconfig there does, so it's never written through.
    const real = look.realNameOf(look.manifestFile)
    if (outsideModule(real)) {
      return { kind: 'refused', refusal: 'outside-module', details: { file: real } }
    }
    const { read, manifest } = look.manifest()
    const requires = { [capability]: revision }
    // The build's own check of the manifest the preview checks.
    const proposed = proposedManifest(manifest, requires)
    const layout = await look.compiler.layout(read.text)
    if (layout === undefined) throw new Error('Eir internal error: the manifest has no layout.')
    const after = applyEdits(read.text, [requiresEdit(read.text, layout, capability, revision)])
    // What's written has to be what the preview checks, down to the last value.
    if (canonical(parseManifest(encode(after, read))) !== canonical(proposed)) {
      throw new Error("Eir internal error: the manifest's change isn't the one previewed.")
    }
    return {
      kind: 'change',
      changes: { requires },
      edits: [
        ...editorTypes(look, capability, revision, sdk),
        { file: look.manifestFile, read, after },
      ],
      details: { excludes: excluded(look.catalogue, checked.minimums, capability, revision) },
    }
  },

  // A revision this SDK can't meet, or a capability it doesn't know, is the preview's BF-CAP-002.
  refusal(preview: Diagnostics, request) {
    const unmet = preview.diagnostics.some(
      each => each.code === 'BF-CAP-002' && each.capability === request.capability,
    )
    return unmet ? 'unsupported' : undefined
  },
}

// The change to the editor's types that goes with a minimum of ui, if there is one. A src that's a
// link to somewhere outside the module has none, as nothing there is the module's to write.
function editorTypes(look: Look, capability: string, minimum: number, sdk: SdkBinding): Edit[] {
  const sure = capability === 'ui' ? sureOf(look.catalogue, minimum) : undefined
  if (sure === undefined) return []
  const file = editorTypesFile(look.nameOf(look.module.entry ?? buildDefaults.entry))
  const read = look.find(file)
  const real = look.realNameOf(read === undefined ? dirname(file) : file)
  const edit = outsideModule(real) ? undefined : editorTypesEdit(read?.text, sure, sdk.specifier)
  return edit === undefined ? [] : [{ file, read, after: applyEdits(read?.text ?? '', [edit]) }]
}

// Where the revision goes: in place of the entry's value when requires has one for the capability,
// as a new entry among the others in code point order when it hasn't, and as requires itself, at
// the end of the manifest, when there's none.
function requiresEdit(
  text: string,
  layout: JsonObjectLayout,
  capability: string,
  revision: number,
) {
  const value = String(revision)
  const requires = memberOf(layout, 'requires')?.value.object
  if (requires === undefined) {
    return insertMember(text, layout, 'requires', `{ ${JSON.stringify(capability)}: ${value} }`)
  }
  const entry = memberOf(requires, capability)
  if (entry !== undefined) return replaceValue(entry, value)
  const after = requires.members.findIndex(member => byCodePoint(member.name, capability) > 0)
  return insertMember(text, requires, capability, value, after === -1 ? undefined : after)
}

// The Bifrost releases, oldest first, that run the module now and wouldn't once the minimum is
// raised: each that has every capability at the module's minimum but this one below the revision.
// Without a history of releases in the catalogue there's nothing to say for sure, so it's null.
export function excluded(
  catalogue: Catalogue,
  minimums: Readonly<Record<string, number>>,
  capability: string,
  revision: number,
): string[] | null {
  if (catalogue.releases.length === 0) return null
  return catalogue.releases
    .filter(release =>
      Object.entries(minimums).every(
        ([name, minimum]) => (release.capabilities[name] ?? 0) >= minimum,
      ),
    )
    .filter(release => (release.capabilities[capability] ?? 0) < revision)
    .map(release => release.bifrost)
}
