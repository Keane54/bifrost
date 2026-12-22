import BifrostSettings
import BifrostTestSupport
import Darwin
import Foundation
import Testing

@testable import BifrostApp
@testable import BifrostFoundation

// The lock over the modules' files, on test folders. A second take in this process is refused as
// another copy's is, and OtherCopy is a real one in a process of its own. ShellTests has what a
// copy that's refused opens, which is nothing.
@MainActor
@Suite("the modules' lock", .serialized, .testTimeLimit, .tags(.realProcess))
struct ModulesLockTests {
    // A start's take, with how it ends as a value, so a test can see it end early.
    private func take(_ folder: TemporaryFolder, _ clock: ManualClock)
        -> Task<Result<FileLock, FileLock.Failure>, Never>
    {
        Task {
            do throws(FileLock.Failure) {
                return .success(try await ModulesLock.take(in: folder.url, clock: clock))
            } catch {
                return .failure(error)
            }
        }
    }

    // While the lock is held a start tries again every 100 ms, and gives up after 4 s. The clock
    // only moves while the take sleeps, and a take that got the lock anyway ends the wait at once.
    @Test func aHeldLockIsTriedForFourSeconds() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let held = try await ModulesLock.take(in: folder.url)
        #expect(
            FileManager.default.fileExists(atPath: folder.appending("Modules/.lock")))
        let clock = ManualClock()
        let taking = take(folder, clock)
        let end = TaskEnd(taking)
        await waitUntil {
            if clock.sleeperCount > 0 { clock.advance(by: .milliseconds(100)) }
            return end.ended
        }
        await #expect(throws: FileLock.Failure.held) { try await taking.value.get() }
        #expect(clock.now.offset == .seconds(4))
        held.release()
    }

    // The last copy lets go as it quits, and the one that waited for it gets the lock.
    @Test func aStartGetsTheLockOnceTheLastCopyLetsGo() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let held = try await ModulesLock.take(in: folder.url)
        let clock = ManualClock()
        let taking = take(folder, clock)
        let end = TaskEnd(taking)
        await waitUntil { clock.sleeperCount > 0 || end.ended }
        #expect(!end.ended)
        held.release()
        clock.advance(by: .milliseconds(100))
        let lock = try await taking.value.get()
        #expect(throws: FileLock.Failure.held) {
            try FileLock.take(ModulesLock.file(in: folder.url))
        }
        lock.release()
    }

    // A lock that can't be taken at all isn't waited for, and Bifrost never goes on without it.
    // Settings gives the reason.
    @Test func aLockThatCantBeTakenFailsAtOnce() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try FileManager.default.createDirectory(
            atPath: folder.appending("elsewhere"), withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(
            atPath: folder.appending("Modules"),
            withDestinationPath: folder.appending("elsewhere"))
        let clock = ManualClock()
        do throws(FileLock.Failure) {
            _ = try await ModulesLock.take(in: folder.url, clock: clock)
            Issue.record("The lock went through a link.")
        } catch {
            guard case .failed(let failure) = error else {
                Issue.record("The lock was held.")
                return
            }
            #expect(failure.message.contains(folder.appending("Modules")))
            #expect(
                HostProblem(error).text
                    == "Modules are off in this copy of Bifrost, as it couldn't check whether "
                    + "another one is running them. Put that right, then open this one again to "
                    + "use them here. \(failure.message)")
        }
        #expect(clock.sleeperCount == 0)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: folder.appending("elsewhere"))
                .isEmpty)
    }

    // A copy that's killed leaves the lock free for the next one, though the programs it started,
    // one in each way Bifrost starts them, are still running. A child that did get the lock keeps
    // it, which is what the others mustn't do.
    @Test func aKilledCopyFreesTheLockWhileItsChildrenGoOn() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = ModulesLock.file(in: folder.url)
        let copy = try await OtherCopy.start(
            support: folder.url, marks: folder.url.appending(path: "one"),
            children: ChildWay.bifrosts)
        defer { copy.stopChildren() }
        #expect(copy.pid != getpid())
        #expect(throws: FileLock.Failure.held) { try FileLock.take(file) }
        await copy.kill()
        for way in ChildWay.bifrosts { #expect(copy.isRunning(way), "\(way)") }
        try FileLock.take(file).release()

        let leaky = try await OtherCopy.start(
            support: folder.url, marks: folder.url.appending(path: "two"), children: [.leaking])
        defer { leaky.stopChildren() }
        await leaky.kill()
        #expect(leaky.isRunning(.leaking))
        #expect(throws: FileLock.Failure.held) { try FileLock.take(file) }
        leaky.stopChildren()
        #expect(await waitUntil { (try? FileLock.take(file).release()) != nil })
    }
}
