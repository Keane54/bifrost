import BifrostTestSupport
import Testing

@testable import BifrostFoundation

@Test func developmentIdentityFromTheSuffixedID() throws {
    let id = try #require(AppIdentity(bundleID: "com.example.app.native-dev"))
    expectEqual(id.variant, .development)
    expectEqual(id.releaseBundleID, "com.example.app")
    expectEqual(id.supportFolderName, "Bifrost Native Dev")
    expectEqual(id.dotFolderName, ".bifrost-native-dev")
}

// Bifrost Inside is a development app, and nothing but the end of its bundle ID makes it one that
// only reads.
@Test func onlyTheBundleIDMakesABuildReadOnly() throws {
    let inside = try #require(AppIdentity(bundleID: "com.example.app.inside.native-dev"))
    #expect(inside.isInside && inside.variant == .development)
    #expect(!inside.isTrial && inside.ownHome == ".bifrost-inside")
    // The trial build is one of those in all but what it may write, with a folder of its own.
    let trial = try #require(AppIdentity(bundleID: "com.example.app.trial.native-dev"))
    #expect(trial.isTrial && trial.isInside && trial.variant == .development)
    expectEqual(trial.ownHome, ".bifrost-trial")
    for other in ["com.example.app", "com.example.app.native-dev", "com.example.app.trial"] {
        let identity = try #require(AppIdentity(bundleID: other))
        #expect(!identity.isInside && !identity.isTrial && identity.ownHome == nil, "\(other)")
    }
}

@Test func releaseIdentity() throws {
    let id = try #require(AppIdentity(bundleID: "com.example.app"))
    expectEqual(id.variant, .release)
    expectEqual(id.releaseBundleID, "com.example.app")
    expectEqual(id.supportFolderName, "Bifrost")
    expectEqual(id.dotFolderName, ".bifrost")
}

@Test func noIdentityWithoutABundleID() {
    #expect(AppIdentity(bundleID: nil) == nil)
    #expect(AppIdentity(bundleID: "") == nil)
}

@Test func noIdentityWhenTheReleasePartIsEmpty() {
    #expect(AppIdentity(bundleID: ".native-dev") == nil)
}

@Test func theSuffixCountsOnlyAtTheEnd() throws {
    let id = try #require(AppIdentity(bundleID: "com.example.native-dev.app"))
    expectEqual(id.variant, .release)
}
