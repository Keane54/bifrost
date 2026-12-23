import BifrostFoundation

/// Decides if this build of the app may run. The app calls it after the start rule.
///
/// A Release build made on a Mac has the bundle ID of the Bifrost people have installed, so if it
/// started it could use that app's data. Only the development app and a release may run.
public enum StartGuard {
    /// The development app may always run. The release app may run only with `cutover`.
    /// The app passes true only when its build set the condition BIFROST_CUTOVER, which only the
    /// Release workflow does, on the command line. No build configuration ever sets it.
    public static func mayStart(variant: AppVariant, cutover: Bool) -> Bool {
        switch variant {
        case .development: true
        case .release: cutover
        }
    }
}
