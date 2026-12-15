let shell = Shell(
    start: start, services: services, uiStore: ui, windowStore: windows, keys: keys,
    moduleParts: parts, menu: { _ in print("(") })
let start = Shell.Start(title: "Bifrost Dev", testHome: true, headless: true)
let scope = ShellScope()
withShell(moduleHost: nil) { _ in }
let root = Shell.jobsRoot(support: support, temporary: temporary)
let store = forTheAppStore
// Shell(start: start) and ShellModuleParts.forTheApp in a comment
let text = "Shell(start: start) with forTheApp in a string"
