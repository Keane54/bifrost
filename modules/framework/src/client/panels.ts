// The module's open panels and the focus moving between them, as hooks over Bifrost's panels and
// focus signals, and Panels, which draws only the panels that are open. The last panels list is
// kept in signals.ts, so a component that mounts after it came starts from it rather than waiting
// for the next one.
import type { ReactNode } from 'react'
import React, { useEffect, useLayoutEffect, useRef, useSyncExternalStore } from 'react'

import { Panel } from '../blocks/blocks.ts'
import { lastPanels, onSignal } from './signals.ts'

const h = React.createElement

// The same function every render, or React would subscribe again each time.
const subscribe = (changed: () => void) => onSignal('panels', changed)

/**
 * The ids of the module's open panels in the manifest's order, minimised ones included, or null
 * until Bifrost sends the first list. A component draws again whenever the list changes. The list
 * is never empty, as the module ends with its last panel.
 */
export function usePanels(): readonly string[] | null {
  return useSyncExternalStore(subscribe, lastPanels)
}

// Runs the listener with a panel's id each time that panel gets the focus, for as long as the
// component is on screen, and the listener from the latest render is the one that runs. A focus
// isn't kept for a component that mounts later, as it's a moment rather than a state. Bifrost's
// first focus comes after the panels list, which is after render returns, and React has run the
// first render's effects by then, so every component in that render already hears it.
export function useFocus(listener: (panel: string) => void): void {
  const current = useRef(listener)
  useLayoutEffect(() => {
    current.current = listener
  })
  useEffect(
    () =>
      onSignal('focus', panel => {
        if (typeof panel === 'string') current.current(panel)
      }),
    [],
  )
}

/**
 * Draws each entry as its own Panel, in the order they're written, while Bifrost has that panel
 * open. Until Bifrost's first list it draws them all, so a Bifrost that never sends one still
 * shows every panel.
 *
 * The module itself only runs while one of its panels is open, minimised ones and back tabs
 * included. When the last one closes Bifrost ends the module without telling it, timers and
 * waiting calls included, and the next one to open starts it again from the top. So nothing can
 * work in the background, and anything to keep goes in storage as it changes.
 */
// Only the record's own keys count, so an open id with no entry draws nothing, even one such as
// "constructor" that every object inherits.
export function Panels({
  panels,
}: {
  panels: Readonly<Record<string, () => ReactNode>>
}): ReactNode {
  const open = usePanels()
  const shown = open === null ? null : new Set(open)
  return Object.keys(panels)
    .filter(id => shown === null || shown.has(id))
    .map(id => h(Panel, { key: id, id }, h(PanelBody, { draw: panels[id] })))
}

// Each entry draws in a component of its own, so any hooks it calls belong to its panel, and
// opening or closing another panel can't change their order.
function PanelBody({ draw }: { draw: () => ReactNode }): ReactNode {
  return draw()
}
