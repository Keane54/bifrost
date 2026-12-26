import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// The keychain store's choices on fake calls, so nothing here goes near a real keychain: which
// place each call goes to, what each status means, and when the login keychain is used or
// cleared.

// Two places in memory, with a status a test can set for the next call of a kind in a place, and
// every call recorded in order.
private final class FakeKeychainCalls: KeychainCalls {
    private struct State {
        var stored: [KeychainPlace: Data] = [:]
        var next: [String: OSStatus] = [:]
        var calls: [String] = []
        // A read that finds something that isn't data.
        var notData: Set<KeychainPlace> = []
    }

    private let state: Mutex<State>

    init(dataProtection: Data? = nil, login: Data? = nil) {
        var stored: [KeychainPlace: Data] = [:]
        stored[.dataProtection] = dataProtection
        stored[.login] = login
        state = Mutex(State(stored: stored))
    }

    var calls: [String] { state.withLock { $0.calls } }
    func stored(in place: KeychainPlace) -> Data? { state.withLock { $0.stored[place] } }

    // The next call of this kind ("read", "write" or "delete") in the place gives the status.
    func answer(_ kind: String, in place: KeychainPlace, with status: OSStatus) {
        state.withLock { $0.next["\(kind) \(place)"] = status }
    }

    func findNotData(in place: KeychainPlace) {
        state.withLock { _ = $0.notData.insert(place) }
    }

    func read(in place: KeychainPlace) -> (status: OSStatus, data: Data?) {
        state.withLock { s in
            s.calls.append("read \(place)")
            if let status = s.next.removeValue(forKey: "read \(place)") { return (status, nil) }
            if s.notData.contains(place) { return (KeychainStatus.success, nil) }
            guard let data = s.stored[place] else { return (KeychainStatus.notFound, nil) }
            return (KeychainStatus.success, data)
        }
    }

    func write(_ data: Data, in place: KeychainPlace) -> OSStatus {
        state.withLock { s in
            s.calls.append("write \(place)")
            if let status = s.next.removeValue(forKey: "write \(place)") { return status }
            s.stored[place] = data
            return KeychainStatus.success
        }
    }

    func delete(in place: KeychainPlace) -> OSStatus {
        state.withLock { s in
            s.calls.append("delete \(place)")
            if let status = s.next.removeValue(forKey: "delete \(place)") { return status }
            return s.stored.removeValue(forKey: place) == nil
                ? KeychainStatus.notFound : KeychainStatus.success
        }
    }
}

// Counts the fallback calls.
private final class FallbackCount: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func add() { count.withLock { $0 += 1 } }
}

private let old = Data("old".utf8)
private let new = Data("new".utf8)
// A status the keychain might give that means nothing special to the choices.
private let otherRefusal: OSStatus = -25_299

private func choices(
    _ calls: FakeKeychainCalls, dataProtection: Bool = true, fallback: Bool = true,
    fellBack: FallbackCount = FallbackCount()
) -> KeychainChoices<FakeKeychainCalls> {
    KeychainChoices(
        calls: calls, dataProtection: dataProtection, fallback: fallback,
        fellBack: { fellBack.add() })
}

// The problem of a write or a delete, or nil when it worked, as Result<Void, _> can't be compared.
private func problem(_ outcome: Result<Void, KeychainProblem>) -> KeychainProblem? {
    if case .failure(let problem) = outcome { return problem }
    return nil
}

@Suite("Keychain choices")
struct KeychainChoicesTests {
    @Test func aWriteFallsBackOnlyForAMissingEntitlement() {
        let fellBack = FallbackCount()
        let calls = FakeKeychainCalls()
        calls.answer("write", in: .dataProtection, with: KeychainStatus.missingEntitlement)
        #expect(problem(choices(calls, fellBack: fellBack).write(new)) == nil)
        expectEqual(calls.calls, ["write dataProtection", "write login"])
        expectEqual(calls.stored(in: .login), new)
        expectEqual(fellBack.value, 1)

        // Another refusal, a locked keychain, and a missing entitlement with no fallback each
        // stop at the data protection keychain.
        let cases: [(OSStatus, Bool, KeychainProblem)] = [
            (otherRefusal, true, .refused(otherRefusal)),
            (KeychainStatus.interactionNotAllowed, true, .locked),
            (KeychainStatus.missingEntitlement, false, .refused(KeychainStatus.missingEntitlement)),
        ]
        for (status, fallback, expected) in cases {
            let refused = FakeKeychainCalls()
            let quiet = FallbackCount()
            refused.answer("write", in: .dataProtection, with: status)
            let outcome = choices(refused, fallback: fallback, fellBack: quiet).write(new)
            expectEqual(problem(outcome), expected)
            expectEqual(refused.calls, ["write dataProtection"])
            expectEqual(quiet.value, 0)
        }
    }

    // A failed write to the login keychain after the fallback gives its own problem and no line.
    @Test func aFailedFallbackSaysSoAndLogsNothing() {
        let fellBack = FallbackCount()
        let calls = FakeKeychainCalls()
        calls.answer("write", in: .dataProtection, with: KeychainStatus.missingEntitlement)
        calls.answer("write", in: .login, with: KeychainStatus.interactionNotAllowed)
        expectEqual(problem(choices(calls, fellBack: fellBack).write(new)), .locked)
        expectEqual(fellBack.value, 0)
    }

    // An earlier launch fell back, so the login keychain holds an old sign-in. The next write the
    // data protection keychain takes clears it, and a store with no fallback never touches it.
    @Test func aWriteToDataProtectionClearsTheLoginCopy() {
        let calls = FakeKeychainCalls(login: old)
        #expect(problem(choices(calls).write(new)) == nil)
        expectEqual(calls.calls, ["write dataProtection", "delete login"])
        expectEqual(calls.stored(in: .dataProtection), new)
        #expect(calls.stored(in: .login) == nil)
        expectEqual(choices(calls).read(), .success(new))

        let checked = FakeKeychainCalls(login: old)
        #expect(problem(choices(checked, fallback: false).write(new)) == nil)
        expectEqual(checked.calls, ["write dataProtection"])
        expectEqual(checked.stored(in: .login), old)
    }

    @Test func aReadLooksInDataProtectionFirst() {
        let both = FakeKeychainCalls(dataProtection: new, login: old)
        expectEqual(choices(both).read(), .success(new))
        expectEqual(both.calls, ["read dataProtection"])

        let loginOnly = FakeKeychainCalls(login: old)
        expectEqual(choices(loginOnly).read(), .success(old))
        expectEqual(loginOnly.calls, ["read dataProtection", "read login"])

        let notEntitled = FakeKeychainCalls(login: old)
        notEntitled.answer("read", in: .dataProtection, with: KeychainStatus.missingEntitlement)
        expectEqual(choices(notEntitled).read(), .success(old))

        // A locked keychain is a problem, not a reason to look somewhere else.
        let locked = FakeKeychainCalls(login: old)
        locked.answer("read", in: .dataProtection, with: KeychainStatus.interactionNotAllowed)
        expectEqual(choices(locked).read(), .failure(.locked))
        expectEqual(locked.calls, ["read dataProtection"])

        let noFallback = FakeKeychainCalls(login: old)
        expectEqual(choices(noFallback, fallback: false).read(), .success(nil))
        expectEqual(noFallback.calls, ["read dataProtection"])
    }

    @Test func aHitThatIsntDataIsBadData() {
        let calls = FakeKeychainCalls()
        calls.findNotData(in: .dataProtection)
        expectEqual(choices(calls).read(), .failure(.badData))
    }

    // A delete clears both places, still tries the login keychain after the first fails, and
    // reports the first problem. Nothing there, or no entitlement to look, counts as cleared.
    @Test func aDeleteClearsBoth() {
        let both = FakeKeychainCalls(dataProtection: new, login: old)
        #expect(problem(choices(both).delete()) == nil)
        expectEqual(both.calls, ["delete dataProtection", "delete login"])
        #expect(both.stored(in: .dataProtection) == nil && both.stored(in: .login) == nil)

        #expect(problem(choices(FakeKeychainCalls()).delete()) == nil)

        let locked = FakeKeychainCalls(dataProtection: new, login: old)
        locked.answer("delete", in: .dataProtection, with: KeychainStatus.interactionNotAllowed)
        expectEqual(problem(choices(locked).delete()), .locked)
        #expect(locked.stored(in: .login) == nil)

        let notEntitled = FakeKeychainCalls(login: old)
        notEntitled.answer("delete", in: .dataProtection, with: KeychainStatus.missingEntitlement)
        #expect(problem(choices(notEntitled).delete()) == nil)
        #expect(notEntitled.stored(in: .login) == nil)

        let noFallback = FakeKeychainCalls(dataProtection: new, login: old)
        #expect(problem(choices(noFallback, fallback: false).delete()) == nil)
        expectEqual(noFallback.calls, ["delete dataProtection"])
    }

    // Bifrost Dev, signed ad hoc, only ever uses the login keychain.
    @Test func withoutDataProtectionOnlyTheLoginKeychainIsUsed() {
        let calls = FakeKeychainCalls(dataProtection: old)
        let store = choices(calls, dataProtection: false)
        #expect(problem(store.write(new)) == nil)
        expectEqual(store.read(), .success(new))
        #expect(problem(store.delete()) == nil)
        expectEqual(calls.calls, ["write login", "read login", "delete login"])
        expectEqual(calls.stored(in: .dataProtection), old)
    }
}
