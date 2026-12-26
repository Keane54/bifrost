import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

@Suite("secret service")
struct SecretServiceTests {
    // The repo's stand-in bundle ids, as no file but Config/Base.xcconfig names the real one.
    @Test func theServiceNamesTheBuild() {
        expectEqual(
            SecretService.name(bundleID: "com.example.app", testHome: nil),
            "com.example.app.slack")
        expectEqual(
            SecretService.name(bundleID: "com.example.app.native-dev", testHome: nil),
            "com.example.app.native-dev.slack")
    }

    @Test func aTestHomeGetsItsOwnService() {
        let one = SecretService.name(
            bundleID: "com.example.app", testHome: URL(filePath: "/example/homes/one"))
        let two = SecretService.name(
            bundleID: "com.example.app", testHome: URL(filePath: "/example/homes/two"))
        #expect(one != two)
        for name in [one, two] {
            #expect(name.wholeMatch(of: /com\.example\.app\.slack\.test-[0-9a-f]{12}/) != nil)
        }
        let slashed = SecretService.name(
            bundleID: "com.example.app", testHome: URL(filePath: "/example/homes/one/"))
        expectEqual(slashed, one)
    }

    // The fake every Slack test keeps its sign-in in, so it has to behave.
    @Test func theMemoryStoreFailsOnlyTheNextWrite() async {
        let store = MemorySecretStore(stored: Data("first".utf8))
        store.failNextWrite(with: .refused(-25293))
        let failed = await store.write(Data("second".utf8))
        #expect(throws: KeychainProblem.refused(-25293)) { try failed.get() }
        await expectEqual(store.read(), .success(Data("first".utf8)))
        let saved = await store.write(Data("second".utf8))
        #expect(throws: Never.self) { try saved.get() }
        await expectEqual(store.read(), .success(Data("second".utf8)))
        _ = await store.delete()
        await expectEqual(store.read(), .success(nil))
        expectEqual(store.reads, 3)
        expectEqual(store.writes, 2)
        expectEqual(store.deletes, 1)
    }
}
