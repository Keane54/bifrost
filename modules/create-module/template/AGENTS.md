# Working on this module

This is a Bifrost module: React in `src/module.tsx`, drawn by Bifrost in a panel, with its name,
panels and permissions in `bifrost-module.json`. README.md says what it does and how to run it. This
file is yours, so add what an agent should know about the module here.

**Read `node_modules/@bifrost-modules/module-framework/AGENTS.md` before you change any code.** It
has the rules for the version of the SDK that's installed. If it isn't there, run `pnpm install`
first, as nothing can be built, tested or looked up until then.

Until you've read it:

- Bifrost only runs a module while one of its panels is open. Nothing runs in the background.
- Draw with the SDK's blocks only. There's no HTML, CSS, DOM, Node, network or files.
- Look names up rather than guess: `pnpm exec bifrost-module inspect find <words>` searches, and
  `pnpm exec bifrost-module inspect <name>` shows one. `pnpm exec bifrost-module inspect recipe`
  lists working modules to start from.
- Any call can be refused, so show something useful for loading, empty and refused.
- Ask only for the permissions the module uses, and tell the person when you add one.
- Keep links and ids in storage, never other people's words or names.
- It's done when `pnpm lint`, `pnpm typecheck` and `pnpm test` pass. Never tag or release it.
