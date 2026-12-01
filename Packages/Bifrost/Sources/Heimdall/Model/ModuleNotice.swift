// What a module panel says across its top when the module isn't running as it should, with the
// button that would help. The texts are the ones the user approved with the mockup on 2026-11-30.
package enum ModuleNotice: Equatable, Sendable {
    // A batch was refused, so the host was killed and Resume starts a fresh one.
    case paused
    // A second pause soon after a Resume, which stops the module until its last panel closes.
    case stoppedAgain
    case crashed, overMemory, hung
    // module.js was rebuilt since Load or Reload recorded its hash.
    case codeChanged
    case couldntStart
    // The host's sandbox or its self-test failed, so the module never ran.
    case unsafe
    // A panel of a module that isn't in the list, or Developer mode is off.
    case notLoaded
    case folderGone

    package var text: String {
        switch self {
        case .paused: "This module was paused because it sent more changes than Bifrost allows."
        case .stoppedAgain:
            "This module was stopped because it kept sending more changes than Bifrost allows. "
                + "Close its panel and open it again to restart it."
        case .crashed: "This module stopped unexpectedly."
        case .overMemory: "This module was stopped because it used too much memory."
        case .hung: "This module stopped responding, so Bifrost stopped it."
        case .codeChanged: "This module's code has changed since it was loaded."
        case .couldntStart: "This module couldn't start."
        case .unsafe: "Bifrost couldn't start this module safely, so it didn't run it."
        case .notLoaded: "This module isn't loaded. Load it again from Settings > Modules."
        // Settings shows the same text on the module's row, so it's kept in one place.
        case .folderGone: LoadRefusal.folderGone.text
        }
    }

    package var action: NoticeAction? {
        switch self {
        case .paused: .resume
        case .stoppedAgain, .notLoaded: nil
        case .crashed, .overMemory, .hung, .codeChanged, .couldntStart, .unsafe, .folderGone:
            .reload
        }
    }

    // The notice for how a run ended, or nil for a stop. The hub turns a pause soon after a
    // Resume into stoppedAgain, and sets notLoaded and folderGone itself, as no run gets that far.
    package static func of(_ end: RuntimeEnd) -> ModuleNotice? {
        switch end {
        case .stopped: nil
        case .paused: .paused
        case .failedToStart(.codeChanged): .codeChanged
        case .failedToStart(.selfTest), .failedToStart(.sandbox): .unsafe
        case .failedToStart: .couldntStart
        case .crashed, .protocolFault: .crashed
        case .overMemory: .overMemory
        case .hung: .hung
        }
    }
}

// The button of a notice.
package enum NoticeAction: Equatable, Sendable {
    // Starts a fresh host for a paused module.
    case resume
    // Reads the module's folder again and starts it with what's there now.
    case reload

    package var label: String {
        switch self {
        case .resume: "Resume"
        case .reload: "Reload"
        }
    }
}
