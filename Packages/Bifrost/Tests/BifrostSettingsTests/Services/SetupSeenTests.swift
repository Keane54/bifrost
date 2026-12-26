// The note that the Setup panel has shown (docs/behaviour/live.md, "When it opens").
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostSettings

@Suite("the note that the Setup panel has shown")
struct SetupSeenTests {
    @Test func onlyOneOfManyClaimsIsTheFirst() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let claims = await withTaskGroup(of: SetupSeen.Claim.self) { group in
            for _ in 1...20 {
                group.addTask { await SetupSeen(folder: folder.url).claim() }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        expectEqual(claims.count(where: { $0 == .first }), 1)
        expectEqual(claims.count(where: { $0 == .seen }), 19)
        await expectEqual(SetupSeen(folder: folder.url).claim(), .seen)
    }

    @Test func aFolderThatIsNotThereGivesTheError() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let missing = folder.url.appending(path: "missing")
        let path = missing.appending(path: SetupSeen.fileName).path(percentEncoded: false)
        await expectEqual(
            SetupSeen(folder: missing).claim(),
            .failed(.system(.save, path: path, code: ENOENT)))
    }
}
