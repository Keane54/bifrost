import BifrostApp
import BifrostFoundation
import Testing

// The development app can start with or without the cutover condition.
@Test func developmentMayStart() {
    #expect(StartGuard.mayStart(variant: .development, cutover: false))
    #expect(StartGuard.mayStart(variant: .development, cutover: true))
}

// A Release build made without the condition must not start, as it has the installed app's bundle
// ID.
@Test func aReleaseBeforeCutoverMayNotStart() {
    #expect(!StartGuard.mayStart(variant: .release, cutover: false))
}

@Test func aReleaseAtCutoverMayStart() {
    #expect(StartGuard.mayStart(variant: .release, cutover: true))
}
