import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// What a module can ask for, and the tier it lands in.

private func manifest(_ permissions: [ModulePermission]) -> ModuleManifest {
    ModuleManifest(
        id: "finder", name: "Finder", framework: 1,
        panels: [ModulePanel(id: "main", title: "Finder")],
        permissions: permissions.map { PermissionRequest(permission: $0, reason: "To help.") })
}

@Suite("Module permissions")
struct PermissionsTests {
    // The ids are the manifest's, in the order the approval and Settings list them, and every one
    // but the two that reach past Bifrost is Standard.
    @Test func everyPermissionHasItsTierAndTitle() {
        let rows: [(ModulePermission, String, String)] = [
            (.notify, "notify", "Show notifications"),
            (
                .readSessions, "read-sessions",
                "See your session list: names, states, folders and branches"
            ),
            (.readUsage, "read-usage", "See your plan usage"),
            (.readServiceStatus, "read-service-status", "See the service status Bifrost checks"),
            (
                .jobs, "llm-jobs",
                "Send text to an AI model for short jobs. It can't use the web, files or tools."
            ),
            (
                .jobsAuto, "llm-jobs-auto",
                "Run module jobs without waiting for you to press Refresh"
            ),
            (.discuss, "discuss", "Suggest sessions for you to start"),
            (.slackRead, "slack-read", "Read messages in the public Slack channels you choose"),
            (.openLinks, "open-links", "Open links in your browser"),
        ]
        expectEqual(ModulePermission.allCases, rows.map { $0.0 })
        for (permission, id, title) in rows {
            expectEqual(permission.rawValue, id)
            expectEqual(permission.title, title)
            let permissive = permission == .slackRead || permission == .openLinks
            expectEqual(permission.tier, (permissive ? .permissive : .standard), "\(id)")
        }
        let mixed: [ModulePermission] = [.discuss, .notify, .jobsAuto]
        expectEqual(mixed.sorted(), [.notify, .jobsAuto, .discuss])
        expectEqual([ModuleTier.permissive, .standard].sorted(), [.standard, .permissive])
        expectEqual(ModuleTier.standard.badge, "Standard")
        expectEqual(ModuleTier.permissive.badge, "Permissive")
    }

    @Test func aManifestAskingForNothingIsStandard() {
        expectEqual(manifest([]).tier, .standard)
        expectEqual(manifest([.jobs, .discuss]).tier, .standard)
    }

    // One Permissive permission is enough for the whole module, whatever else it asks for.
    @Test func thePermissiveOnesMakeAModulePermissive() {
        expectEqual(manifest([.slackRead]).tier, .permissive)
        expectEqual(manifest([.notify, .openLinks]).tier, .permissive)
        expectEqual(manifest([.openLinks, .jobs, .slackRead]).tier, .permissive)
    }

    @Test func theApprovalListsThemAfterDiscuss() {
        let mixed: [ModulePermission] = [.openLinks, .notify, .slackRead, .discuss]
        expectEqual(mixed.sorted(), [.notify, .discuss, .slackRead, .openLinks])
        expectEqual(ModulePermission.allCases.filter(mixed.contains), mixed.sorted())
    }

    // Only a list of hosts goes out, so every permission but open-links writes what it did
    // before, and the decode takes a missing list as none.
    @Test func hostsAreWrittenOnlyWhenThereAreAny() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let plain = PermissionRequest(permission: .notify, reason: "To help.")
        let open = PermissionRequest(permission: .openLinks, reason: "To help.")
        let named = PermissionRequest(
            permission: .openLinks, reason: "To help.", hosts: ["example.com", "*.example.org"])
        expectEqual(
            String(decoding: try encoder.encode(plain), as: UTF8.self),
            #"{"id":"notify","reason":"To help."}"#)
        expectEqual(
            String(decoding: try encoder.encode(open), as: UTF8.self),
            #"{"id":"open-links","reason":"To help."}"#)
        expectEqual(
            String(decoding: try encoder.encode(named), as: UTF8.self),
            #"{"hosts":["example.com","*.example.org"],"id":"open-links","#
                + #""reason":"To help."}"#)
        for request in [plain, open, named] {
            let back = try JSONDecoder().decode(
                PermissionRequest.self, from: try encoder.encode(request))
            expectEqual(back, request)
        }
    }

    // The lines under slack-read and open-links, as the user approved them, and R18's (approved
    // 2026-12-10): a list of hosts says the link check is a best effort, after a line for each
    // wildcard that says what it covers.
    @Test func theNotesAreTheApprovedTexts() {
        let bestEffort =
            "Links that look like they hold a token or key won't open, but the check can miss "
            + "some, so only allow sites you trust."
        expectEqual(PermissionNotes.bestEffort, bestEffort)
        expectEqual(
            PermissionNotes.wildcard("*.slack.com"),
            "*.slack.com includes any subdomain of "
                + "slack.com.")
        expectEqual(PermissionNotes.slack(connected: true), "You'll choose the channels next.")
        expectEqual(
            PermissionNotes.slack(connected: false),
            "Connect Slack in Settings > Modules, then choose the channels.")
        expectEqual(PermissionNotes.links([]), "Every link asks you first.")
        expectEqual(
            PermissionNotes.links(["example.com"]),
            "Links to example.com open straight away, and any other link asks you first. "
                + bestEffort)
        expectEqual(
            PermissionNotes.links(["*.example.net", "example.com", "*.example.org"]),
            "Links to *.example.net, example.com and *.example.org open straight away, "
                + "and any other link asks you first. *.example.net includes any subdomain of "
                + "example.net. *.example.org includes any subdomain of example.org. "
                + bestEffort)
        expectEqual(
            PermissionNotes.links(["a.example", "b.example", "c.example"]),
            "Links to a.example, b.example and c.example open straight away, and any "
                + "other link asks you first. \(bestEffort)")
    }

    // The manifest's open-links hosts: nil without open-links, and empty when it names none.
    @Test func theLinkHostsComeFromOpenLinks() {
        #expect(manifest([.notify]).linkHosts == nil)
        expectEqual(manifest([.openLinks]).linkHosts, [])
        let named = ModuleManifest(
            id: "finder", name: "Finder", framework: 1,
            panels: [ModulePanel(id: "main", title: "Finder")],
            permissions: [
                PermissionRequest(permission: .notify, reason: "To help."),
                PermissionRequest(permission: .openLinks, reason: "To help.", hosts: ["a.example"]),
            ])
        expectEqual(named.linkHosts, ["a.example"])
    }
}
