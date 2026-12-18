import { bifrost } from '@bifrost-modules/module-framework'

import { label } from '~/label'

export async function find(query: string) {
  return bifrost.slack.search(query)
}

export const count: number = label

export const view = <text>{label}</text>
