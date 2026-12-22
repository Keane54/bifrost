import BifrostFoundation
import BifrostSettings
import Darwin
import Foundation

// Why a copy of Bifrost runs no modules: a Bifrost Dev build whose host hasn't been built yet, a
// Release app whose bundled host has gone missing, or one that didn't get the lock on the modules'
// files (ModulesLock), as another copy has it or it couldn't be taken at all, for the reason given.
public enum HostProblem: Sendable, Equatable {
    case notBuilt
    case notBundled
    case otherCopy
    case notLocked(String)

    package init(_ failure: FileLock.Failure) {
        switch failure {
        case .held: self = .otherCopy
        case .failed(let error): self = .notLocked(error.message)
        }
    }

    // What Settings > Modules says in place of the section.
    package var text: String {
        switch self {
        case .notBuilt: ModulesRows.noHostHint
        case .notBundled: ModulesRows.notBundledHint
        case .otherCopy: ModulesRows.otherCopyHint
        case .notLocked(let reason): ModulesRows.notLockedHint(reason)
        }
    }
}

// Where Bifrost finds the module host. Bifrost Dev names it with the BifrostModuleHost key of its
// Info.plist, which Config/Debug-Info.plist points at the host scripts/build-module-host.sh
// builds. The Release app has no such key and carries its own host in Contents/Helpers, which
// scripts/release/build-app.sh puts there, and it never looks anywhere else for one.
public enum ModuleHostPath {
    public static let infoKey = "BifrostModuleHost"
    public static let bundledPath = "Contents/Helpers/bifrost-module-host"

    // The key's value in a Debug build, else nil without even reading it, so nothing outside the
    // signed Release app can point it at another host. info is the Info.plist's value for
    // infoKey, and only a string counts.
    public static func key(info: @autoclosure () -> Any?, debugBuild: Bool) -> String? {
        guard debugBuild else { return nil }
        return info() as? String
    }

    // The host this build runs: the one the key names when the build names one, else the one in
    // the app's own Contents/Helpers, or nil when the one it should use isn't there to run.
    public static func host(key: String?, app: URL) -> String? {
        if let key, !key.isEmpty { return usable(key) }
        return bundled(in: app)
    }

    // Why host(key:app:) gives nil, so Settings > Modules can say what to do about it, or nil
    // when there's a host.
    public static func problem(key: String?, app: URL) -> HostProblem? {
        if let key, !key.isEmpty { return usable(key) == nil ? .notBuilt : nil }
        return bundled(in: app) == nil ? .notBundled : nil
    }

    // The path when it's absolute and names a regular file this process can run, else nil, so a
    // host that hasn't been built yet, or a key whose build setting wasn't filled in, leaves
    // modules off rather than failing at the first start. A link doesn't count, as both builds
    // put the host itself there.
    public static func usable(_ value: String?) -> String? {
        guard let value, value.hasPrefix("/") else { return nil }
        var info = stat()
        guard lstat(value, &info) == 0, info.st_mode & S_IFMT == S_IFREG, access(value, X_OK) == 0
        else { return nil }
        return value
    }

    // The app's own host, as long as Contents and Contents/Helpers are real folders rather than
    // links, since a link on the way could point the app at a host from outside it. Their paths
    // have no slash at the end, as lstat follows a link whose path ends in one.
    private static func bundled(in app: URL) -> String? {
        let contents = app.appending(path: "Contents", directoryHint: .notDirectory)
        let helpers = contents.appending(path: "Helpers", directoryHint: .notDirectory)
        guard isFolder(contents), isFolder(helpers) else { return nil }
        return usable(app.appending(path: bundledPath).path(percentEncoded: false))
    }

    private static func isFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0
            && info.st_mode & S_IFMT == S_IFDIR
    }
}
