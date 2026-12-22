// What `bifrost-module inspect` says of React: each name it tells an author a module can use is
// drawn here by the module's own renderer, against a stand-in for the host, so none is there from
// memory. The names it says nothing about either way are listed too, so a new React with another
// export has to be tried or put with those. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/inspect-react.test.ts, from modules/.
import assert from 'node:assert/strict'
import type { ReactNode } from 'react'
import * as React from 'react'
import { describe, onTestFinished, test } from 'vitest'

import { inModules, untried } from '../src/reference/react.ts'
import { createRoot } from '../src/renderer/renderer.ts'
import type { Shown } from '../src/testing/replay.ts'
import { replay } from '../src/testing/replay.ts'
import { record, settle, waitFor } from './harness.ts'

const h = React.createElement
const text = (value: ReactNode) => h('Text', null, value)

const Theme = React.createContext('not this')
const never = () => () => {}

// A state that changes once React has drawn, through the setter or wrapper a trial gives.
function useOnce(change: () => void) {
  const { current } = React.useRef({ change })
  React.useEffect(() => current.change(), [current])
}

const ReadWithUse = () => text(React.use(Theme))
const ReadWithContext = () => text(React.useContext(Theme))
const Late = ({ said }: { said: Promise<string> }) => text(React.use(said))
const Handle = ({ to }: { to: React.Ref<string> }) => {
  React.useImperativeHandle(to, () => 'works')
  return null
}
const Lazy = React.lazy(async () => ({ default: () => text('works') }))
const late = new Promise<string>(done => setTimeout(done, 5, 'works'))

// Each name in something that only draws "works" when it did its part.
const trials: Readonly<Record<string, () => ReactNode>> = {
  Activity: () => [
    h(React.Activity, { key: 1, mode: 'visible', children: text('works') }),
    h(React.Activity, { key: 2, mode: 'hidden', children: text('hidden') }),
  ],
  Children: () => text(React.Children.count(['a', 'b']) === 2 ? 'works' : 'no'),
  Component: () =>
    h(
      class extends React.Component {
        override state = { said: 'no' }
        override componentDidMount() {
          this.setState({ said: 'works' })
        }
        override render() {
          return text(this.state.said)
        }
      },
    ),
  Fragment: () => h(React.Fragment, null, text('works')),
  Profiler: () => h(React.Profiler, { id: 'a', onRender: () => {} }, text('works')),
  PureComponent: () =>
    h(
      class extends React.PureComponent {
        override render() {
          return text('works')
        }
      },
    ),
  StrictMode: () => h(React.StrictMode, null, text('works')),
  Suspense: () => h(React.Suspense, { fallback: text('waiting') }, h(Late, { said: late })),
  cloneElement: () => React.cloneElement(text('no'), {}, 'works'),
  createContext: () => h(Theme.Provider, { value: 'works' }, h(ReadWithUse)),
  createElement: () => text('works'),
  createRef: () => text(React.createRef().current === null ? 'works' : 'no'),
  forwardRef: () => h(React.forwardRef(() => text('works'))),
  isValidElement: () => text(React.isValidElement(text('')) ? 'works' : 'no'),
  lazy: () => h(React.Suspense, { fallback: text('waiting') }, h(Lazy)),
  memo: () => h(React.memo(() => text('works'))),
  startTransition: () => {
    const [said, set] = React.useState('no')
    useOnce(() => React.startTransition(() => set('works')))
    return text(said)
  },
  use: () => text(React.use(Theme) === 'not this' ? 'works' : 'no'),
  useActionState: () => {
    const [said, act] = React.useActionState(async () => 'works', 'no')
    useOnce(() => React.startTransition(() => act()))
    return text(said)
  },
  useCallback: () => text(React.useCallback(() => 'works', [])()),
  useContext: () => h(Theme.Provider, { value: 'works' }, h(ReadWithContext)),
  useDebugValue: () => {
    React.useDebugValue('a')
    return text('works')
  },
  useDeferredValue: () => {
    const [said, set] = React.useState('no')
    useOnce(() => set('works'))
    return text(React.useDeferredValue(said))
  },
  useEffect: () => {
    const [said, set] = React.useState('no')
    React.useEffect(() => set('works'), [])
    return text(said)
  },
  useEffectEvent: () => {
    const [said, set] = React.useState('no')
    const event = React.useEffectEvent(() => set('works'))
    React.useEffect(() => event(), [])
    return text(said)
  },
  useId: () => text(React.useId() === '' ? 'no' : 'works'),
  useImperativeHandle: () => {
    const [said, set] = React.useState('no')
    const ref = React.useRef<string>(null)
    useOnce(() => set(ref.current ?? 'no'))
    return [text(said), h(Handle, { key: 1, to: ref })]
  },
  useInsertionEffect: () => {
    const ran = React.useRef(false)
    const [said, set] = React.useState('no')
    React.useInsertionEffect(() => {
      ran.current = true
    }, [])
    useOnce(() => set(ran.current ? 'works' : 'no'))
    return text(said)
  },
  useLayoutEffect: () => {
    const [said, set] = React.useState('no')
    React.useLayoutEffect(() => set('works'), [])
    return text(said)
  },
  useMemo: () => text(React.useMemo(() => 'works', [])),
  useOptimistic: () => {
    const [said, set] = React.useOptimistic('no')
    useOnce(() =>
      React.startTransition(async () => {
        set('works')
        await new Promise(done => setTimeout(done, 500))
      }),
    )
    return text(said)
  },
  useReducer: () => {
    const [said, send] = React.useReducer(() => 'works', 'no')
    useOnce(send)
    return text(said)
  },
  useRef: () => text(React.useRef('works').current),
  useState: () => {
    const [said, set] = React.useState('no')
    useOnce(() => set('works'))
    return text(said)
  },
  useSyncExternalStore: () => text(React.useSyncExternalStore(never, () => 'works')),
  useTransition: () => {
    const [said, set] = React.useState('no')
    const [, start] = React.useTransition()
    useOnce(() => start(() => set('works')))
    return text(said)
  },
}

const words = (shown: readonly Shown[]): string[] =>
  shown.flatMap(each => (typeof each === 'string' ? [each] : words(each.children)))

describe('eachNameItOffersIsDrawnByTheRenderer', () => {
  test.each([...inModules])('%s', async name => {
    const trial = trials[name]
    assert.ok(trial !== undefined, `${name} has no trial`)
    const batches = record()
    const root = createRoot()
    // Taken down before the next, as every root sends to the one host and React can still commit
    // something of this one's late, such as what a hidden Activity holds.
    onTestFinished(async () => {
      root.render(null)
      await settle()
    })
    root.render(h(trial))
    const drawn = () => words(replay(batches)).join()
    await waitFor(() => drawn() === 'works', `${name} to draw, which drew ${drawn()}`)
  })
})

test('everyNameReactExportsIsTriedOrListedAsNot', () => {
  const exports = Object.keys(React).filter(
    name => !/^(?:__|unstable_|default$|module\.exports$)/.test(name),
  )
  assert.deepEqual([...inModules, ...untried].sort(), exports.sort())
  assert.deepEqual([...inModules].sort(), Object.keys(trials).sort())
})
