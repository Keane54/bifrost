// The module's open panels and the focus moving between them, as hooks over Bifrost's panels and
// focus signals, and Panels, which draws only the panels that are open. The last panels list is
// kept in signals.ts, so a component that mounts after it came starts from it rather than waiting
// for the next one.
import type { ReactNode } from 'react'
import React, { useEffect, useLayoutEffect, useRef, useSyncExternalStore } from 'react'

import { Panel } from '../blocks/generated/blocks.ts'
import { PanelBoundary } from './panel-boundary.ts'
import { lastPanels, onSignal } from './signals.ts'

const h = React.createElement

// The same function every render, or React would subscribe again each time.
const subscribe = (changed: () => void) => onSignal('panels', changed)

/**
 * Which of the module's panels are open: their ids in the manifest's order, minimised ones
 * included, or null until Bifrost sends the first list. A component draws again whenever the list
 * changes. The list is never empty, as the module ends with its last panel. `Panels` already draws
 * only the open ones, so this is for when you'd rather decide yourself. Needs no permission.
 */
export function usePanels(): readonly string[] | null {
  return useSyncExternalStore(subscribe, lastPanels)
}

/**
 * Tells you when one of the module's panels gets the keyboard focus, with its id:
 * `useFocus(setFocused)`. That's when the user clicks in it, its tab comes to the front or the
 * window comes back to it. Needs no permission.
 *
 * Nothing says when a panel loses the focus, and a component that appears later never hears one
 * that's gone. So listen above `Panels`, in a component that's always there, and keep the id in
 * state.
 */
// The listener from the latest render is the one that runs. Bifrost's first focus comes after the
// panels list, which is after render returns, and React has run the first render's effects by
// then, so every component in that render already hears it. So does one in a panel, as the host
// lets React draw the list's panels before it reads the line the focus comes on.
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
 * Draws the module's panels, each entry named by its id in bifrost-module.json: `render(<Panels
 * panels={{ main: () => <Notes /> }} />)`. An entry is only drawn while that panel is open, and
 * it's a component of its own, so it can use hooks. Bifrost says which are open straight after the
 * code runs, and nothing's drawn before that.
 *
 * The module itself only runs while one of its panels is open, minimised ones and back tabs
 * included. When the last one closes Bifrost ends the module without telling it, timers and
 * waiting calls included, and the next one to open starts it again from the top. So nothing can
 * work in the background, and anything to keep goes in storage as it changes.
 *
 * When a component throws while it draws, only its panel goes. The panel says it stopped, the error
 * goes in the log, and Refresh draws the panel from the start again.
 */
// Only the record's own keys count, so an open id with no entry draws nothing, even one such as
// "constructor" that every object inherits. Drawing them all until the first list would run a
// closed panel's effects, and send the calls in them, before Bifrost has said it's closed.
export function Panels({
  panels,
}: {
  panels: Readonly<Record<string, () => ReactNode>>
}): ReactNode {
  const open = usePanels()
  return Object.keys(panels)
    .filter(id => open?.includes(id))
    .map(id =>
      h(Panel, { key: id, id }, h(PanelBoundary, null, h(PanelBody, { draw: panels[id] }))),
    )
}

// Each entry draws in a component of its own, so any hooks it calls belong to its panel, and
// opening or closing another panel can't change their order.
function PanelBody({ draw }: { draw: () => ReactNode }): ReactNode {
  return draw()
}
