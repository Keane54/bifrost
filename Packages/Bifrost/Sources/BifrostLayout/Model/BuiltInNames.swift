// The names of Bifrost's own side bar buttons, from the top of the bar to the bottom. The side
// bar takes its labels from here, and no module can take one as its name (ModuleManifest), so a
// module's panel button can never have a tooltip that reads as one of Bifrost's. The list has to
// change with the side bar: SideBarModuleTests reads every label the bar draws and holds it to
// this list, so a new button can't be left off.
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
    // see, so their titles are written out here.
    package static let newSession = "New session"
    package static let resumeAll = "Resume all"

    // No button has these two names, but the module framework's build refuses them for a module
    // too, and its list has to be the same as this one.
    package static let launch = "Launch"
    package static let reactivateAll = "Reactivate all"

    // The bar from top to bottom, then the two names that no button has.
    package static let sideBar = [
        overview, newOverview, selectedItem, watchlist, eventLog, usageHUD, serviceStatus,
        reviews, dailyUpdate, performance, newSession, resumeAll, layouts, settings, launch,
        reactivateAll,
    ]
}
