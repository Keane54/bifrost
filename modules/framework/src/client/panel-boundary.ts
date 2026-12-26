// Keeps an error in one panel to that panel. React takes away everything under the nearest boundary
// when a component throws while it draws, and with none that's every panel of the module, with
// whatever the user was typing in the others. So Panels puts one round each entry, which shows a
// line in that panel's place and draws it from the start again on Refresh.
import type { ReactNode } from 'react'
import React from 'react'

import { ErrorLine } from '../blocks/generated/blocks.ts'
import { onSignal } from './signals.ts'

export class PanelBoundary extends React.Component<{ children?: ReactNode }, { failed: boolean }> {
  override state = { failed: false }
  private stopListening = () => {}

  static getDerivedStateFromError() {
    return { failed: true }
  }

  override componentDidMount() {
    this.stopListening = onSignal('refresh', () => {
      if (this.state.failed) this.setState({ failed: false })
    })
  }

  override componentWillUnmount() {
    this.stopListening()
  }

  override render() {
    if (!this.state.failed) return this.props.children
    const text = 'This panel stopped unexpectedly. Refresh to try again.'
    return React.createElement(ErrorLine, null, text)
  }
}
