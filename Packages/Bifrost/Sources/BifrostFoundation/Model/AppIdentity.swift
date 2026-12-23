import Foundation

/// The two kinds of build. The release app and the development app never share data.
public enum AppVariant: Sendable, Equatable {
    case release
    case development
}

/// The identity of the running app, taken from its bundle ID.
public struct AppIdentity: Sendable, Equatable {
    /// The bundle ID of the development app ends with this text.
    public static let developmentSuffix = ".native-dev"

    public let bundleID: String

    /// Returns nil when the bundle ID is nil or empty.
    /// Also returns nil when the bundle ID is only the development suffix. Then the release part
    /// is empty.
    public init?(bundleID: String?) {
        guard let bundleID, !bundleID.isEmpty, bundleID != Self.developmentSuffix else {
            return nil
        }
        self.bundleID = bundleID
    }

    public var variant: AppVariant {
        bundleID.hasSuffix(Self.developmentSuffix) ? .development : .release
    }

    /// True for Bifrost Inside, the development app under another name that you can try on your
    /// real pull requests. It reads GitHub and can't write there (ReadOnlyRunner), and it keeps
    /// everything in a folder of its own. Only the bundle ID of the build decides it. The trial
    /// build is one too, in all but what it may write.
    public var isInside: Bool {
        isTrial || bundleID.hasSuffix(".inside" + Self.developmentSuffix)
    }

    /// True for the trial build, which may also write to the one pull request it was built for.
    public var isTrial: Bool { bundleID.hasSuffix(".trial" + Self.developmentSuffix) }

    /// The folder in your home that stands in for it, for a build that has one.
    public var ownHome: String? {
        isTrial ? HomeLocator.trialFolder : isInside ? HomeLocator.insideFolder : nil
    }

    /// The bundle ID of the release app. It has no development suffix.
    package var releaseBundleID: String {
        guard variant == .development else { return bundleID }
        return String(bundleID.dropLast(Self.developmentSuffix.count))
    }

    /// The folder name in Application Support.
    package var supportFolderName: String {
        variant == .development ? "Bifrost Native Dev" : "Bifrost"
    }

    /// The folder name in the home folder.
    package var dotFolderName: String {
        variant == .development ? ".bifrost-native-dev" : ".bifrost"
    }
}
