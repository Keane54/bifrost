import BifrostFoundation
import Foundation

// The reads of the section "Limits and disk" of the panel (docs/behaviour/health.md,
// "Performance"): the free space of the volume of the home, and the size of the Reviews clones.
package struct DiskState: Sendable {
    // The home folder of the app. A test home gives the volume of the test home.
    package let home: URL
    // The repos root of Reviews, or nil when the app has no clones folder.
    package let clones: URL?

    package init(home: URL, clones: URL?) {
        self.home = home
        self.clones = clones
    }

    // The free space for important data on the volume of the home, as Finder shows it. nil when
    // the read fails.
    @concurrent package func freeSpace() async -> UInt64? {
        let home = home
        return await BlockingExecutor.run {
            let values = try? home.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey
            ])
            return values?.volumeAvailableCapacityForImportantUsage.map { UInt64(max($0, 0)) }
        }
    }

    // The size of all files below the clones folder (FolderSize). nil when it is not there.
    @concurrent package func clonesSize() async -> UInt64? {
        guard let clones else { return nil }
        return await BlockingExecutor.run { FolderSize.of(clones) }
    }
}
