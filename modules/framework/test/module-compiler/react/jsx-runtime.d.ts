export namespace JSX {
  interface Element {
    readonly type: string
  }
  interface IntrinsicElements {
    text: { readonly children?: unknown }
  }
}

export declare function jsx(type: unknown, props: unknown): JSX.Element
export declare function jsxs(type: unknown, props: unknown): JSX.Element
export declare const Fragment: unique symbol
