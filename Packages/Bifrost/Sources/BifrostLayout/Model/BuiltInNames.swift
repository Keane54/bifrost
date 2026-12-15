// The names of Bifrost's own side bar buttons, from the top of the bar to the bottom. The side
// bar takes its labels from here, and no module can take one as its name (ModuleManifest), so a
// module's panel button can never have a tooltip that reads as one of Bifrost's. The list has to
// change with the side bar: SideBarModuleTests reads every label the bar draws, with each label
// set, and holds it to this list, so a new button can't be left off.
package enum BuiltInNames {
    package static let overview = "Overview"
    package static let newOverview = "New Overview"
    package static let selectedItem = "Selected Item"
    package static let watchlist = "Watchlist"
    package static let eventLog = "Event log"
    package static let usageHUD = "Usage HUD"
    package static let serviceStatus = "Service status"
    package static let reviews = "Reviews"
    package static let dailyUpdate = "Daily update"
    package static let performance = "Performance"
    package static let layouts = "Layouts"
    package static let settings = "Settings"

    // The two global buttons take their labels from the action model, which this module can't
    // see, so their titles are written out here, plain and with the Space labels on, which draw
    // Launch and Reactivate all in New session's and Resume all's places.
    package static let newSession = "New session"
    package static let resumeAll = "Resume all"
    package static let launch = "Launch"
    package static let reactivateAll = "Reactivate all"

    // The bar from top to bottom with the plain labels, then the global buttons' Space labels.
    package static let sideBar = [
        overview, newOverview, selectedItem, watchlist, eventLog, usageHUD, serviceStatus,
        reviews, dailyUpdate, performance, newSession, resumeAll, layouts, settings, launch,
        reactivateAll,
    ]
}
