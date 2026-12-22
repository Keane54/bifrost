// What an arg holds of the things a spec's permissions target, such as a Slack channel, which the
// checker goes by to ask for a target and the plan to say which one an arg skips.
export interface HeldTarget {
  permission: string
  format: string
}

type Permissions = ReadonlyMap<string, { target?: unknown }>
type Types = ReadonlyMap<string, Record<string, unknown>>

const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

// The permission whose target's format the arg holds. The one the call needs goes first, as its
// choices are the ones to check, then any other in the spec, so a call that needs none, or one with
// no target, can't take a channel without a word.
export function heldTarget(
  permissions: Permissions,
  types: Types,
  needed: unknown,
  form: unknown,
): HeldTarget | undefined {
  const others = [...permissions.keys()].filter(id => id !== needed)
  for (const permission of [needed as string, ...others]) {
    const target = permissions.get(permission)?.target
    const format = isObject(target) ? target.format : undefined
    if (typeof format === 'string' && holdsFormat(types, form, format)) {
      return { permission, format }
    }
  }
  return undefined
}

// Whether a form is the format or has it anywhere inside, through a list, a nullable, a map's key
// or value, or a type's fields.
function holdsFormat(types: Types, form: unknown, format: string, seen = new Set()): boolean {
  if (typeof form === 'string') {
    if (form === format) return true
    if (seen.has(form)) return false
    seen.add(form)
    const fields = Object.values(types.get(form) ?? {})
    return fields.some(field => holdsFormat(types, field, format, seen))
  }
  if (!isObject(form)) return false
  const { map } = form
  return (
    [form.format, form.type, form.list, form.nullable].some(inner =>
      holdsFormat(types, inner, format, seen),
    ) ||
    (isObject(map) &&
      ((typeof map.key === 'string' && map.key.split('/').includes(format)) ||
        holdsFormat(types, map.value, format, seen)))
  )
}
