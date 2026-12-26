// The caps Heimdall keeps on every module. Every running module gets `standard`, and the fields
// are vars so a test can lower one. A text cap counts UTF-16 units rather than characters, as
// that's what bounds the bytes once the text is JSON on a line, and a character can hold any
// number of combining marks. The caps on what a module draws are ui.json's, through UILimits.
package struct ModuleLimits: Sendable, Equatable {
    // The nodes in a module's tree, text nodes included, and how deep it can go (the root is 0).
    package var nodes: Int
    package var depth: Int
    // The ops one batch can hold, and the change rate: a bucket of rateBurst ops that refills at
    // ratePerSecond, where a batch costs at least one.
    package var opsPerBatch: Int
    package var rateBurst: Int
    package var ratePerSecond: Int
    // Text nodes and long props such as a detail take up to longText, with LF and tab allowed.
    // Labels, titles and option values take up to shortText on one line.
    package var longText: Int
    package var shortText: Int
    // A text field's maxLength when the module gives none, and the most it can be. A field's
    // value is capped at fieldMax rather than longText, so a field with a long maxLength never has
    // its own echo refused.
    package var fieldDefaultMax: Int
    package var fieldMax: Int
    // The event lines that can wait to go to the host.
    package var outboxLines: Int
    // The memory a host can use, and how often the watchdog reads it.
    package var footprintBytes: Int
    package var footprintPoll: Duration
    // How long a host can keep a processor core mostly busy.
    package var busyFor: Duration
    // The watchdog pings the host this often, and kills it after this many missed pongs.
    package var pingEvery: Duration
    package var missedPongs: Int
    // How long a new host has to say hello.
    package var helloWait: Duration
    // A second pause this soon after a Resume stops the module.
    package var againSoon: Duration
    // The most module.js can be.
    package var codeBytes: Int
    // How much of a host's stderr is kept for the log when it ends badly.
    package var stderrTail: Int
    // The module's log lines that reach Bifrost's log: a bucket of logBurst lines that refills at
    // logPerSecond.
    package var logBurst: Int
    package var logPerSecond: Int
    // The batches that can wait for a frame, counted in the bytes of the lines they came in. A
    // decoded batch takes up to about ten times its line on the heap, so 2 MiB of lines is about
    // 20 MB at most for each running module. It's two of the biggest lines a host can send, so a
    // burst between two frames hardly ever meets it, and frames that stop coming hold no more than
    // that before the batches are dropped and the panels draw the module again from a snapshot.
    package var screenBacklog: Int
    // A second overflow of the screen backlog this soon after the last one pauses the module, as
    // panels that keep falling behind would otherwise keep drawing it again from a snapshot.
    package var overflowAgain: Duration
    // The UTF-16 units of every string in a module's tree together, text nodes and props alike.
    // Each text has its own cap, but 5,000 nodes of long text would be far more than the panels
    // can lay out in time.
    package var textBudget: Int
    // How long a dev module's files have to stay quiet after a change before Bifrost reloads it,
    // so a build that writes several files reloads once, after the last.
    package var reloadDebounce: Duration

    package static let standard = ModuleLimits(
        nodes: UILimits.nodes, depth: UILimits.depth, opsPerBatch: UILimits.opsPerBatch,
        rateBurst: 20_000, ratePerSecond: 5_000, longText: UILimits.longText,
        shortText: UILimits.shortText, fieldDefaultMax: 2_000, fieldMax: UILimits.fieldMax,
        outboxLines: 64, footprintBytes: 256 * 1_048_576, footprintPoll: .milliseconds(250),
        busyFor: .seconds(60), pingEvery: .seconds(1), missedPongs: 5, helloWait: .seconds(5),
        againSoon: .seconds(120), codeBytes: UILimits.codeBytes, stderrTail: 8 * 1_024,
        logBurst: 100, logPerSecond: 20, screenBacklog: 2 * 1_048_576,
        overflowAgain: .seconds(5), textBudget: UILimits.textBudget,
        reloadDebounce: .milliseconds(300))
}
