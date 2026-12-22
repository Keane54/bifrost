/**
 * The revisions of Blocks a module is sure of, for an editor and a plain `tsc`, once it asks for
 * more than the framework's own. `bifrost-module fix --require` writes `src/requires.d.ts`, which
 * adds them here, and there's never a need to write it by hand.
 */
// A build never reads this. It goes by the manifest's requires, which is what Bifrost holds a
// module to, so a file that says more than the manifest only fools the editor.
// biome-ignore lint/suspicious/noEmptyInterface: only an interface can be added to
export interface GuaranteedRevisions {}
