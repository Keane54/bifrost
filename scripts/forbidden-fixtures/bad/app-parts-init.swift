let one = Shell(
    start: start, services: services, uiStore: ui, windowStore: windows, keys: keys,
    menu: { _ in })
let two = Shell.init(
    start: start, services: services, uiStore: ui, windowStore: windows, keys: keys,
    menu: { item in run(item, label: "moduleParts: (") })
let make = Shell.init(start:services:uiStore:windowStore:keys:updater:menu:)
