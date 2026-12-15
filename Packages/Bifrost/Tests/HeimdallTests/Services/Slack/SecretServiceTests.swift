import Foundation
import Testing

@testable import Heimdall

@Suite("secret service")
struct SecretServiceTests {
    // The repo's stand-in bundle ids, as no file but Config/Base.xcconfig names the real one.
    @Test func theServiceNamesTheBuild() {
        #expect(
            SecretService.name(bundleID: "com.example.app", testHome: nil)
                == "com.example.app.slack")
        #expect(
            SecretService.name(bundleID: "com.example.app.native-dev", testHome: nil)
                == "com.example.app.native-dev.slack")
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
        #expect(slashed == one)
    }

    // The fake every Slack test keeps its sign-in in, so it has to behave.
    @Test func theMemoryStoreFailsOnlyTheNextWrite() async {
        let store = MemorySecretStore(stored: Data("first".utf8))
        store.failNextWrite(with: .refused(-25293))
        let failed = await store.write(Data("second".utf8))
        #expect(throws: KeychainProblem.refused(-25293)) { try failed.get() }
        #expect(await store.read() == .success(Data("first".utf8)))
        let saved = await store.write(Data("second".utf8))
        #expect(throws: Never.self) { try saved.get() }
        #expect(await store.read() == .success(Data("second".utf8)))
        _ = await store.delete()
        #expect(await store.read() == .success(nil))
        #expect(store.reads == 3)
        #expect(store.writes == 2)
        #expect(store.deletes == 1)
    }
}
