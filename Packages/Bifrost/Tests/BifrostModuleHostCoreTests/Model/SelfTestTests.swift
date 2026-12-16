import Foundation
import Testing

@testable import BifrostModuleHostCore

// The self-test only passes when every probe hit the sandbox, so a host whose sandbox quietly
// stopped working ends before it reads any code.

// A result where every probe hit the sandbox, apart from the outcome a test changes.
private func result(
    fds: SelfTestResult.Outcome = .closed, read: SelfTestResult.Outcome = .denied,
    socket: SelfTestResult.Outcome = .denied, spawn: SelfTestResult.Outcome = .denied,
    write: SelfTestResult.Outcome = .denied, lookup: SelfTestResult.Outcome = .denied
) -> SelfTestResult {
    SelfTestResult(
        fds: fds, read: read, socket: socket, spawn: spawn, write: write, lookup: lookup)
}

@Suite("Self-test")
struct SelfTestTests {
    @Test func allDeniedAndClosedPasses() {
        #expect(result().passed)
    }

    @Test func anOpenDescriptorFails() {
        #expect(!result(fds: .open).passed)
    }

    @Test func anAllowedReadFails() {
        #expect(!result(read: .allowed).passed)
    }

    @Test func anAllowedSocketFails() {
        #expect(!result(socket: .allowed).passed)
    }

    @Test func anAllowedSpawnFails() {
        #expect(!result(spawn: .allowed).passed)
    }

    @Test func aWriteThatGetsThroughFails() {
        #expect(!result(write: .allowed).passed)
    }

    @Test func aLookupThatGetsThroughFails() {
        #expect(!result(lookup: .allowed).passed)
    }

    // A probe that failed for its own reasons, a missing file for one, proves nothing about the
    // sandbox, so it counts against the host the same as a call that worked.
    @Test func onlyARefusalCountsAsDenied() {
        #expect(SelfTestResult.Outcome.of(failure: EPERM) == .denied)
        #expect(SelfTestResult.Outcome.of(failure: EACCES) == .denied)
        #expect(SelfTestResult.Outcome.of(failure: ENOENT) == .allowed)
        #expect(SelfTestResult.Outcome.of(failure: 0) == .allowed)
    }

    // The write reads its errno like the read, so a missing folder or a file someone planted at
    // its name counts as allowed. The lookup has codes of its own, where only
    // BOOTSTRAP_NOT_PRIVILEGED (1100) is the sandbox, so an unknown service (1102), a lookup that
    // worked, or an errno's number count as allowed.
    @Test func anyOtherFailureCountsAsAllowed() {
        for code in [ENOENT, EEXIST, ENOTDIR, EROFS, 0] {
            #expect(SelfTestResult.Outcome.of(failure: code) == .allowed, "\(code)")
        }
        #expect(SelfTestResult.Outcome.lookupRefused == 1100)
        #expect(SelfTestResult.Outcome.of(lookup: 1100) == .denied)
        for code: Int32 in [1102, 0, EPERM, EACCES] {
            #expect(SelfTestResult.Outcome.of(lookup: code) == .allowed, "\(code)")
        }
    }
}
