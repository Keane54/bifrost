import BifrostSessions

// What a module can ask for in bifrost-module.json, in the order the approval and Settings list
// them. Storage and the module's own panels need no permission. Every one so far is Standard, the
// Permissive ones come with Slack.
package enum ModulePermission: String, CaseIterable, Codable, Sendable, Comparable {
    case notify
    case readSessions = "read-sessions"
    case readUsage = "read-usage"
    case readServiceStatus = "read-service-status"
    case jobs = "llm-jobs"
    // Lets a module start its jobs without a Refresh, so it only counts alongside jobs.
    case jobsAuto = "llm-jobs-auto"
    case discuss

    package var tier: ModuleTier {
        switch self {
        case .notify, .readSessions, .readUsage, .readServiceStatus, .jobs, .jobsAuto, .discuss:
            .standard
        }
    }

    // The texts the user approved with the mockup on 2026-12-01.
    package var title: String {
        switch self {
        case .notify: "Show notifications"
        case .readSessions: "See your session list: names, states, folders and branches"
        case .readUsage: "See your plan usage"
        case .readServiceStatus: "See the service status Bifrost checks"
        case .jobs:
            "Send text to an AI model for short jobs. It can't use the web, files or tools."
        case .jobsAuto: "Run module jobs without waiting for you to press Refresh"
        case .discuss: "Suggest sessions for you to start"
        }
    }

    // An enum with raw values gets no Comparable of its own, so it sorts in the order of the cases
    // above, which is the order the approval lists them.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.place < rhs.place }

    private var place: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

// How far a module reaches. Its tier is the highest one its permissions ask for, and the title
// bar, the approval and Settings show it as a badge.
package enum ModuleTier: String, CaseIterable, Sendable, Comparable {
    case standard, permissive

    // The texts the user approved with the mockup on 2026-12-01.
    package var badge: String {
        switch self {
        case .standard: "Standard"
        case .permissive: "Permissive"
        }
    }

    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.place < rhs.place }

    private var place: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

// One permission the manifest asks for, with the author's reason, which the approval shows under
// its title. The keys are the manifest's, so the dev modules store writes what Load reads.
package struct PermissionRequest: Codable, Sendable, Equatable {
    package let permission: ModulePermission
    package let reason: String

    private enum CodingKeys: String, CodingKey {
        case permission = "id"
        case reason
    }

    package init(permission: ModulePermission, reason: String) {
        self.permission = permission
        self.reason = reason
    }
}

// What the manifest suggests for its module jobs, used until the user picks their own in
// Settings. Either key can be left out, and the encode leaves out a nil one too.
package struct JobSuggestion: Codable, Sendable, Equatable {
    package let model: ModelChoice?
    package let dailyCap: Int?

    package init(model: ModelChoice? = nil, dailyCap: Int? = nil) {
        self.model = model
        self.dailyCap = dailyCap
    }
}

// What a module's jobs run with under a suggestion: its daily cap and model, with the standard
// cap and the default model for a key it leaves out. The approval shows them on llm-jobs, and a
// Reload whose manifest raises them asks again.
package struct JobTerms: Sendable, Equatable {
    package let cap: Int
    package let model: ModelChoice

    package init(_ suggestion: JobSuggestion?, standardCap: Int) {
        cap = suggestion?.dailyCap ?? standardCap
        model = suggestion?.model ?? .standard
    }

    // True when these terms spend more than the ones allowed: a higher cap, or another model,
    // as a model costs what it costs whichever way it changes.
    package func raises(_ allowed: JobTerms) -> Bool {
        cap > allowed.cap || model != allowed.model
    }
}
