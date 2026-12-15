import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// A secret store in memory, for every test of code that keeps Slack's sign-in, so no test makes a
// SystemKeychain or goes near the real keychain. It counts every call, a failed read or write
// included. failNextWrite(with:) makes just the next write fail and keep what was there, and
// failNextRead(with:) just the next read, as a locked keychain or a Deny at its prompt would. A
// test can hold reads or writes at a gate, as a slow keychain would.
final class MemorySecretStore: SecretStore {
    private struct State {
        var stored: Data?
        var reads = 0
        var writes = 0
        var deletes = 0
        var nextWriteFails: KeychainProblem?
        var nextReadFails: KeychainProblem?
        var readGate: TestGate?
        var writeGate: TestGate?
    }

    private let state: Mutex<State>

    // A store that already holds this, as after an earlier launch, with nothing counted yet.
    init(stored: Data? = nil) {
        state = Mutex(State(stored: stored))
    }

    var stored: Data? { state.withLock { $0.stored } }
    var reads: Int { state.withLock { $0.reads } }
    var writes: Int { state.withLock { $0.writes } }
    var deletes: Int { state.withLock { $0.deletes } }

    func failNextWrite(with problem: KeychainProblem = .locked) {
        state.withLock { $0.nextWriteFails = problem }
    }

    func failNextRead(with problem: KeychainProblem = .locked) {
        state.withLock { $0.nextReadFails = problem }
    }

    // Each read takes what's stored, then waits at the gate before handing it back, so a write
    // can land while an older read is still on its way.
    func holdReads(at gate: TestGate) {
        state.withLock { $0.readGate = gate }
    }

    // Each write waits at the gate before it stores anything.
    func holdWrites(at gate: TestGate) {
        state.withLock { $0.writeGate = gate }
    }

    func read() async -> Result<Data?, KeychainProblem> {
        let (stored, gate, problem) = state.withLock { state in
            state.reads += 1
            defer { state.nextReadFails = nil }
            return (state.stored, state.readGate, state.nextReadFails)
        }
        await gate?.pass()
        if let problem { return .failure(problem) }
        return .success(stored)
    }

    func write(_ data: Data) async -> Result<Void, KeychainProblem> {
        let gate = state.withLock { $0.writeGate }
        await gate?.pass()
        return state.withLock { state in
            state.writes += 1
            if let problem = state.nextWriteFails {
                state.nextWriteFails = nil
                return .failure(problem)
            }
            state.stored = data
            return .success(())
        }
    }

    func delete() async -> Result<Void, KeychainProblem> {
        state.withLock { state in
            state.deletes += 1
            state.stored = nil
            return .success(())
        }
    }
}
