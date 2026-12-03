import Darwin
import Foundation

// Where Bifrost Dev finds the module host: the BifrostModuleHost key of its Info.plist, which
// Config/Debug-Info.plist points at the host that scripts/build-module-host.sh builds. The
// Release app has no such key, so it has no host and Settings > Modules keeps its later text.
public enum ModuleHostPath {
    public static let infoKey = "BifrostModuleHost"

    // The path when it's absolute and names a regular file this process can run, else nil, so a
    // host that hasn't been built yet, or a key whose build setting wasn't filled in, leaves
    // modules off rather than failing at the first start. A link doesn't count, as the script
    // puts the host itself there.
    public static func usable(_ value: String?) -> String? {
        guard let value, value.hasPrefix("/") else { return nil }
        var info = stat()
        guard lstat(value, &info) == 0, info.st_mode & S_IFMT == S_IFREG, access(value, X_OK) == 0
        else { return nil }
        return value
    }

    // True when the build names a host it can't use, which only a Bifrost Dev build made before
    // scripts/build-module-host.sh ran does, so Settings > Modules says how to build it. A build
    // with no key, as the Release app has, isn't missing anything.
    public static func missing(_ value: String?) -> Bool {
        guard let value, !value.isEmpty else { return false }
        return usable(value) == nil
    }
}
