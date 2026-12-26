// What a module panel says across its top when the module isn't running as it should, with the
// button that would help. The texts are the ones the user approved with the mockups on 2026-11-30
// and 2026-12-07, needsNewerBifrost's with the host inventory decisions on 2026-12-17, and the two
// for something unknown on 2026-12-22.
package enum ModuleNotice: Equatable, Sendable {
    // A batch was refused, so the host was killed and Resume starts a fresh one.
    case paused
    // A second pause soon after a Resume, which stops the module until its last panel closes.
    case stoppedAgain
    // The same two, when what was refused is something this version of Bifrost doesn't have rather
    // than too much or something broken.
    case pausedOnUnknown, stoppedOnUnknown
    case crashed, overMemory, hung, busy
    // module.js was rebuilt since Load or Reload recorded its hash.
    case codeChanged
    case couldntStart
    // The host's sandbox or its self-test failed, so the module never ran.
    case unsafe
    // A panel of a module that's neither installed nor loaded, or a dev module's while Developer
    // mode is off.
    case notLoaded
    // A panel in a copy of Bifrost that runs no modules at all, with the reason Settings gives.
    case noHost(String)
    case folderGone
    // An installed module's files aren't the ones its record pins, so it never ran, and only
    // installing it again puts that right.
    case filesChanged
    // A dev module in sample mode whose sample-data.json couldn't be read, so it never ran. Its
    // row says what's wrong with the file, and Reload tries again once it's fixed.
    case sampleDataInvalid
    // The manifest requires capability revisions this build doesn't have, so no host started. The
    // module keeps its record and runs again on a Bifrost that has them, and a dev module's own
    // Reload or folder watch reads a manifest that's changed, so the notice has no button.
    case needsNewerBifrost(Incompatibility)

    package var text: String { text(panels: 1) }

    // panels: how many the module has open. A stopped one starts afresh once all of them are
    // closed, so with more than one, closing the panel you're reading this in isn't enough.
    package func text(panels: Int) -> String {
        let restart =
            panels > 1
            ? "Close all panels of this module, then open one again."
            : "Close its panel and open it again to restart it."
        return switch self {
        case .paused: "This module was paused because it sent more changes than Bifrost allows."
        case .stoppedAgain:
            "This module was stopped because it kept sending more changes than Bifrost allows. "
                + restart
        case .pausedOnUnknown:
            "This module was paused because it uses something this version of Bifrost doesn't have."
        case .stoppedOnUnknown:
            "This module was stopped because it kept using something this version of Bifrost "
                + "doesn't have. " + restart
        case .crashed: "This module stopped unexpectedly."
        case .overMemory: "This module was stopped because it used too much memory."
        case .hung: "This module stopped responding, so Bifrost stopped it."
        case .busy: "This module was stopped because it used too much processor time."
        case .codeChanged: "This module's code has changed since it was loaded."
        case .couldntStart: "This module couldn't start."
        case .unsafe: "Bifrost couldn't start this module safely, so it didn't run it."
        case .notLoaded:
            "This module isn't installed or loaded. Add it again from Settings > Modules."
        case .noHost(let reason): reason
        // Settings shows the same texts on the module's row, so each is kept in one place.
        case .folderGone: LoadRefusal.folderGone.text
        case .filesChanged: LoadRefusal.filesChanged.text
        case .sampleDataInvalid: "This module's sample data couldn't be read, so it didn't start."
        case .needsNewerBifrost(let incompatibility): incompatibility.text
        }
    }

    package var action: NoticeAction? {
        switch self {
        case .paused, .pausedOnUnknown: .resume
        case .stoppedAgain, .stoppedOnUnknown, .notLoaded, .noHost, .filesChanged,
            .needsNewerBifrost:
            nil
        case .crashed, .overMemory, .hung, .busy, .codeChanged, .couldntStart, .unsafe,
            .folderGone, .sampleDataInvalid:
            .reload
        }
    }

    // The notice for how a run ended, or nil for a stop. A pause again soon after a Resume stops
    // the module, and the hub sets notLoaded itself, as no run gets that far.
    package static func of(_ end: RuntimeEnd, afterResume: Bool = false) -> ModuleNotice? {
        switch end {
        case .stopped: nil
        case .paused(let refusal) where refusal.isUnknown:
            afterResume ? .stoppedOnUnknown : .pausedOnUnknown
        case .paused: afterResume ? .stoppedAgain : .paused
        case .failedToStart(.codeChanged): .codeChanged
        case .failedToStart(.selfTest), .failedToStart(.sandbox): .unsafe
        case .failedToStart: .couldntStart
        case .crashed, .protocolFault: .crashed
        case .overMemory: .overMemory
        case .hung: .hung
        case .busy: .busy
        }
    }

    // The notice for a start or a Reload whose read of the module's files was refused.
    package static func of(_ refusal: LoadRefusal) -> ModuleNotice {
        switch refusal {
        case .folderGone: .folderGone
        case .filesChanged: .filesChanged
        case .sampleData: .sampleDataInvalid
        case .needsNewerBifrost(let incompatibility): .needsNewerBifrost(incompatibility)
        default: .couldntStart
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
