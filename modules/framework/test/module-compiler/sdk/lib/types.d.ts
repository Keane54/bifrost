export interface SlackChannel {
  readonly id: string
  readonly name: string
}

export interface SlackPage {
  readonly messages: readonly string[]
}
