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
    // is Standard until the Permissive ones come.
    @Test func everyPermissionIsStandardAndHasATitle() {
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
        ]
        #expect(ModulePermission.allCases == rows.map { $0.0 })
        for (permission, id, title) in rows {
            #expect(permission.rawValue == id)
            #expect(permission.title == title)
            #expect(permission.tier == .standard)
        }
        let mixed: [ModulePermission] = [.discuss, .notify, .jobsAuto]
        #expect(mixed.sorted() == [.notify, .jobsAuto, .discuss])
        #expect([ModuleTier.permissive, .standard].sorted() == [.standard, .permissive])
        #expect(ModuleTier.standard.badge == "Standard")
        #expect(ModuleTier.permissive.badge == "Permissive")
    }

    @Test func aManifestAskingForNothingIsStandard() {
        #expect(manifest([]).tier == .standard)
        #expect(manifest([.jobs, .discuss]).tier == .standard)
    }
}
