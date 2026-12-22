# What the build checks

What stops a build, what each code means, and what to do about it.

`pnpm build` checks the manifest and the sample data the way Bifrost will, type checks the module,
bundles it into `module.js` and checks that Bifrost can run it. If anything stops it, `dist` stays
as it was. Each thing it finds reads `<file>:<line>:<column> - <code>: <message>`, with what to do
about it underneath.

`inspect` explains any of them. Give it the code, or paste the line in quotes:

```sh
pnpm exec bifrost-module inspect BF-CAP-001
```

A `TS` code is TypeScript's own, and any other that doesn't start with BF- comes from the bundler.

With more than one, `inspect project` picks where to start:

```sh
pnpm exec bifrost-module inspect project --check
```

It says what the module asks for and which Bifrost it needs, runs the build's type check without
building anything, and shows the one thing to fix first, with the calls, hooks and blocks it could
see the module use. Without `--check` it only reads the manifest, so it can't tell you whether the
code is right.

## The codes

<!-- codes -->
| Code | What it's about |
| --- | --- |
| BF-CAP-001 | An optional call or block, which an older Bifrost may not have, used without testing for it. |
| BF-CAP-002 | Something in the manifest's requires that this version of the framework can't meet. |
| BF-CAP-003 | A setting the capability checks can't do without, turned off in the tsconfig. |
| BF-CAP-004 | A file the type check couldn't look at, so nothing in it has been checked. It builds with `--allow-unchecked`. |
| BF-CAP-005 | Types for APIs that Bifrost may not have, brought in by a package or a setting. Only a warning. |
| BF-CAP-006 | A use of an API the module runtime hasn't got, even if a declaration says it's there. |
| BF-CAP-007 | Something the module uses that needs a permission its manifest doesn't ask for. Only a warning. |
| BF-CAP-008 | A lower-case JSX tag, such as a div, which Bifrost has no way to draw. |
| BF-CAP-009 | A global Bifrost doesn't have, in a module that imports something that could set it. Only a warning. |
| BF-INP-001 | A file outside the module's folder and the packages it declares. |
| BF-INP-002 | A package that whatever imports it doesn't declare. |
| BF-INP-003 | A second copy of a package, reached some other way than the module's own. |
| BF-INP-004 | A package that's only in devDependencies, imported by the module's code. |
| BF-INP-005 | A build or test tool, imported by the module's code. |
| BF-INP-006 | A file in dist, which the build writes, imported by the module's code. |
| BF-INP-007 | One of Node's own modules, such as node:fs. |
| BF-INP-008 | A stylesheet. |
| BF-INP-009 | A worker. |
| BF-INP-010 | A file named in new URL(..., import.meta.url), which Vite would read into the bundle. |
| BF-INP-011 | A file that was saved every time the build tried to read it. |
| BF-SYN-001 | A form macOS 26.0's JavaScript engine can't run, such as a decorator or import.meta. |
| BF-SYN-002 | A regular expression macOS 26.0's JavaScript engine can't run. |
| BF-SYN-003 | Newer syntax that macOS 26.0's JavaScript engine doesn't know. |
| BF-SYN-004 | A module.js that isn't a script Bifrost could run at all. |
| BF-SYN-005 | A package that uses something modules don't have in Bifrost, such as process or URL. Only a warning. |
| BF-LIM-001 | A module.js over the 4 MiB Bifrost takes. |
| BF-PUB-001 | A dist that another build, or bifrost-module dev, is using. |
| BF-PUB-002 | A dist that couldn't be written. |
<!-- /codes -->

With `--json` the build puts one JSON document on stdout, with everything it found under
`diagnostics`. Each has its `code`, `message` and place, `blocks` for whether it stops this build,
`remedies` for what to do and fields of its own, so a script or an agent never has to read the text.
Every `BF` one has a `reference` too, the name to give `bifrost-module inspect` for more, and so
does TypeScript's error for a call the SDK hasn't got. In the text that's the line starting `See`,
which comes once for each name. It exits with 0 when it built, 1 when it refused, 2 for a usage it
doesn't take and 3 when the tools went wrong rather than the module.

## There's no Vite config

The framework runs Vite and Vitest with settings of its own, so there's no config to write, and one
of yours isn't read. A plugin has nowhere to go either.

## What it can't see

The type check covers your own code, and any other source the module imports from outside
`node_modules`. A few things get past it:

- A call by a name worked out as the module runs, such as `bifrost.slack[name]`. A `!`, a cast or a
  `// @ts-ignore` on the call itself doesn't get past the check, but a cast one step away does, such
  as `const host = bifrost as any`. Bifrost still refuses the call if it isn't there.
- A global that a package with code of its own declares, as the package may well set it. BF-CAP-005
  warns about its types, so try that part in Bifrost Dev.
- What a bare import such as `import 'some-package'` sets. One could be a polyfill, so a global
  Bifrost hasn't got is only warned about, with BF-CAP-009, in a module that has one, or that brings
  in JavaScript of its own the same way. JSON, a package with `"sideEffects": false` and the SDK
  don't count, and what `inspect list runtime` has is refused whatever you import.
- A global set in a way the check can't follow, so BF-CAP-006 refuses it though it works: through a
  constant that holds `globalThis`, by `Object.assign` with a variable, or by a package you import
  by name, with `await import`, or only through another package. A use inside a `try` is refused
  too. Put `declare var <name>: <type>` in a `.d.ts` file of the module's own, one with no imports
  or exports, and it builds.
- What's wrong inside a `.d.ts` file. A misspelt type in one turns into `any` without a word, so
  keep your types in `.ts` files.
- A dependency's code. BF-SYN-005 warns about what it can see there, so test the part that needs the
  package.

The tests run in Node, which has things JavaScriptCore on the user's Mac may not. The type check
keeps those out, so run it before you trust a test. `inspect` with a name, such as `fetch` or
`Math.sumPrecise`, says whether a module has it, and `inspect list runtime` lists what it hasn't.
`process.env.NODE_ENV` is the one part of `process` that works, as the build puts `'production'` in
its place.

## When module.js gets big

`pnpm exec bifrost-module analyze` shows its size against the limit and roughly how much of it each
package takes, largest first. Only the total is exact.
