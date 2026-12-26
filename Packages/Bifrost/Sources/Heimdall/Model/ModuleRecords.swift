// The Event log's records of what goes wrong with a module, a job of one, or Slack.
//
// The app gives each part the Event log's writer (HeimdallLinks.records), and what a module itself
// logs stays a line. A record's detail stays in memory (SavedLog), as a job's can hold something
// the agent wrote, so what's worth keeping for a later day goes in why.
import BifrostFoundation

extension LogTask {
    static func running(_ module: String) -> LogTask {
        LogTask(.modules, "Running the module", about: .module(module))
    }

    // Whether this Bifrost can run the module, and whether it can take an update of it. Neither is
    // the task above, or a run of the version that's there would close it.
    static func fitting(_ module: String) -> LogTask {
        LogTask(.modules, "Starting the module", about: .module(module))
    }

    static func updating(_ module: String) -> LogTask {
        LogTask(.modules, "Updating the module", about: .module(module))
    }

    static func job(of module: String) -> LogTask {
        LogTask(.modules, "Running a job", about: .module(module))
    }

    // With no module it's the folder that holds the job folder of each module.
    static func deletingJobFiles(of module: String?) -> LogTask {
        LogTask(.modules, "Deleting job files", about: module.map { .module($0) })
    }

    static func savingPermissions(of module: String) -> LogTask {
        LogTask(.modules, "Saving the permissions", about: .module(module))
    }

    static let moduleUpdates = LogTask(.modules, "Looking for updates of modules")
    static let slackSignIn = LogTask(.modules, "Signing in to Slack")
    static let slackSignOut = LogTask(.modules, "Signing out of Slack")

    static func slack(_ method: SlackMethod) -> LogTask {
        LogTask(.modules, "Reading Slack (\(method.rawValue))")
    }
}

extension LogRecord {
    static func jobFilesStay(of module: String?, _ error: FileError) -> LogRecord {
        LogRecord(
            .deletingJobFiles(of: module), .warning, fault: .outside,
            module.map { "Bifrost couldn't delete the job files of \($0)." }
                ?? "Bifrost couldn't delete the job files that were left over.",
            detail: error.message)
    }
}

extension RuntimeEnd {
    // What the panel says, with the module's name in it, and why in the words of logLine. Only a
    // sandbox or a host that wouldn't start is Bifrost's own failure.
    func record(of module: String, named name: String) -> LogRecord? {
        guard let line = logLine, let notice = ModuleNotice.of(self) else { return nil }
        let fault: LogFault =
            switch self {
            case .failedToStart(.codeChanged), .failedToStart(.codeTooLarge): .outside
            case .failedToStart: .bifrost
            default: .outside
            }
        // How much memory it used is another number each time.
        let isMemory = if case .overMemory = self { true } else { false }
        return LogRecord(
            .running(module), fault: fault,
            notice.text.replacing("This module", with: name, maxReplacements: 1)
                .replacing("this module", with: name, maxReplacements: 1),
            why: isMemory ? nil : line,
            next: notice.action == nil ? nil : "Open its panel to start it again.",
            detail: isMemory ? line : nil)
    }
}

extension Incompatibility {
    func record(_ task: LogTask) -> LogRecord {
        LogRecord(
            task, .warning, fault: .outside,
            "\(id) \(version.text) is incompatible with this version of Bifrost.", why: logLine)
    }
}

extension SlackProblem {
    func record(_ task: LogTask, _ text: String, next: String? = nil) -> LogRecord {
        let why =
            switch self {
            case .offline: "Bifrost couldn't reach Slack."
            case .keychain: "Bifrost couldn't use the keychain."
            default: "Slack's answer was \(code)."
            }
        return LogRecord(task, .warning, fault: .outside, text, why: why, next: next)
    }
}
