import Synchronization
import Testing

// Work a test's teardown hands over for once the test's body has ended, for what a defer can't
// wait for, as Swift doesn't let a defer await. A rig's folder is the case it's for: it mustn't go
// until the stores the rig made have finished their last saves, as a quit waits for them, because
// a save that lands after the folder's been renamed away makes the folder's whole path again, and
// nothing ever removes that. In a suite with the waitsForCleanup trait, the work runs as the
// test's scope ends, in the order it was handed over, so it's done before the test counts as
// finished. Handed over anywhere else, nothing would wait for it, so that's an issue, and the
// work runs as a task of its own.
package enum TestCleanup {
    @TaskLocal fileprivate static var scope: Scope?

    package static func afterTest(
        sourceLocation: SourceLocation = #_sourceLocation,
        _ work: @escaping @Sendable () async -> Void
    ) {
        guard let scope else {
            Issue.record(
                "This needs the waitsForCleanup trait on its suite, or nothing waits for it.",
                sourceLocation: sourceLocation)
            Task { await work() }
            return
        }
        scope.add(work)
    }

    fileprivate final class Scope: Sendable {
        private let works = Mutex<[@Sendable () async -> Void]>([])

        func add(_ work: @escaping @Sendable () async -> Void) {
            works.withLock { $0.append(work) }
        }

        // Runs the work in the order it came, and any handed over while it runs.
        func run() async {
            while let work = works.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
                await work()
            }
        }
    }
}

// Runs the work each test of the suite handed to TestCleanup once its body has ended, whether
// it passed or threw. It scopes the test and each of its cases, so a parameterized test's cleanup
// runs as each case ends.
package struct WaitsForCleanup: SuiteTrait, TestTrait, TestScoping {
    package var isRecursive: Bool { true }

    package func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        test.isSuite ? nil : self
    }

    package func provideScope(
        for test: Test, testCase: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        let scope = TestCleanup.Scope()
        try await TestCleanup.$scope.withValue(scope) {
            do {
                try await function()
            } catch {
                await scope.run()
                throw error
            }
            await scope.run()
        }
    }
}

extension Trait where Self == WaitsForCleanup {
    package static var waitsForCleanup: Self { WaitsForCleanup() }
}
