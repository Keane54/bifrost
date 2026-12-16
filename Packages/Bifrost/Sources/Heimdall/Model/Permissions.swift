import BifrostSessions

// ModulePermission's cases, tiers and titles come from the specs, in Capabilities.generated.swift.
// An enum with raw values gets no Comparable of its own, so it sorts in the order of its cases,
// which is the order the approval lists them.
extension ModulePermission: Comparable {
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
// its title, and for open-links the hosts whose links open straight away, which is empty for
// every other permission and for an open-links whose every link asks. The keys are the
// manifest's, and the encode leaves out an empty hosts list, so the dev modules store writes what
// Load reads back.
package struct PermissionRequest: Codable, Sendable, Equatable {
    package let permission: ModulePermission
    package let reason: String
    package let hosts: [String]

    private enum CodingKeys: String, CodingKey {
        case permission = "id"
        case reason, hosts
    }

    package init(permission: ModulePermission, reason: String, hosts: [String] = []) {
        self.permission = permission
        self.reason = reason
        self.hosts = hosts
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        permission = try container.decode(ModulePermission.self, forKey: .permission)
        reason = try container.decode(String.self, forKey: .reason)
        hosts = try container.decodeIfPresent([String].self, forKey: .hosts) ?? []
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(permission, forKey: .permission)
        try container.encode(reason, forKey: .reason)
        if !hosts.isEmpty { try container.encode(hosts, forKey: .hosts) }
    }
}

extension ModuleManifest {
    // The hosts the manifest's open-links names, which is empty when every link asks, or nil when
    // it doesn't ask for open-links at all.
    package var linkHosts: [String]? {
        permissions.first { $0.permission == .openLinks }?.hosts
    }
}

// The lines Bifrost shows under slack-read and open-links, in the approval and in Settings. The
// texts the user approved with the plan on 2026-12-09, and bestEffort and wildcard, approved on
// 2026-12-10.
package enum PermissionNotes {
    package static let chooseNext = "You'll choose the channels next."
    package static let connectFirst =
        "Connect Slack in Settings > Modules, then choose the channels."
    package static let everyLinkAsks = "Every link asks you first."
    // The link check only finds what it knows the form of, so a host that opens straight away
    // is trusted with anything in its links, and a wildcard with everything under it, and the
    // approval has to say so (pre-flight ruling R18).
    package static let bestEffort =
        "Links that look like they hold a token or key won't open, but the check can miss some, "
        + "so only allow sites you trust."

    // What a wildcard pattern covers, from the pattern as the manifest wrote it: *.slack.com
    // includes any subdomain of slack.com.
    package static func wildcard(_ pattern: String) -> String {
        "\(pattern) includes any subdomain of \(pattern.dropFirst(2))."
    }

    // What follows an Allow of slack-read: the picker when Slack's connected, else a Connect.
    package static func slack(connected: Bool) -> String {
        connected ? chooseNext : connectFirst
    }

    // Which links open straight away, then what each wildcard among them covers, in the
    // manifest's order, then that the check is a best effort. A host has passed LinkHost.parse,
    // so it's plain lower-case ASCII and can't hide anything, and the list reads as "a, b and c".
    package static func links(_ hosts: [String]) -> String {
        guard let last = hosts.last else { return everyLinkAsks }
        let named =
            hosts.count == 1 ? last : hosts.dropLast().joined(separator: ", ") + " and " + last
        let lines =
            ["Links to \(named) open straight away, and any other link asks you first."]
            + hosts.filter { $0.hasPrefix("*.") }.map(wildcard) + [bestEffort]
        return lines.joined(separator: " ")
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
