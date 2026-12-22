import BifrostModuleHostCore

// What the router asks about one run of a module as a call comes in, bound to that module so a
// call can never name another. The core makes one for a real run and the hub one for a sample
// run, and the router asks in the spec's order, so a call the policy turns down reaches nothing.
//
// isOn is true while the module is listed, Developer mode is on and the run the router was made
// for is still the module's current one. The router asks it again, on the main actor, in the same
// turn as it starts the service, which is why it's main-actor too. So a call that was already in
// flight when the module's last panel closed, and its jobs were cancelled, finds the module off
// and starts nothing. has says whether the user allowed a permission, and hasTarget whether they
// chose the target a call reads, such as a Slack channel, which is false for a permission with no
// targets to choose. secrets are what the secret filter masks in an answer. calling gives the
// module as its capability's service sees it, which the router asks for in the turn it serves the
// call, so a service reads the grant again right before it acts.
package struct CallPolicy: Sendable {
    package let isOn: @MainActor @Sendable () -> Bool
    package let has: @Sendable (ModulePermission) async -> Bool
    package let hasTarget: @Sendable (CallTarget) async -> Bool
    package let secrets: @Sendable () async -> [String]
    package let calling: @MainActor @Sendable () -> CallingModule

    package init(
        isOn: @escaping @MainActor @Sendable () -> Bool,
        has: @escaping @Sendable (ModulePermission) async -> Bool,
        hasTarget: @escaping @Sendable (CallTarget) async -> Bool,
        secrets: @escaping @Sendable () async -> [String],
        calling: @escaping @MainActor @Sendable () -> CallingModule
    ) {
        self.isOn = isOn
        self.has = has
        self.hasTarget = hasTarget
        self.secrets = secrets
        self.calling = calling
    }
}

extension CallPolicy {
    // A sample mode run's. A call gets what the manifest asks for, whatever the user allowed, as
    // there's no real data here to guard, so an author can try every permission without being
    // asked, and one the manifest doesn't ask for is still refused, as the real router would. The
    // channels the file's slack.channels lists are the ones the module counts as having chosen, as
    // far as a user could, and nothing else has a target. None of Bifrost's secrets ever reaches a
    // sample run, so there's nothing to mask. The hub hands over the run's own entry, so a sample
    // sees the module as the real service would. Without one, as in the tests, the entry carries
    // only the manifest, which is enough, as a sample run is always a dev module's and no sample
    // reads its folder or hashes.
    package static func sample(
        manifest: ModuleManifest, data: SampleData, entry: ModuleEntry? = nil,
        isOn: @escaping @MainActor @Sendable () -> Bool
    ) -> CallPolicy {
        let asks = Set(manifest.permissions.map(\.permission))
        let chosen = Set(data.chosenChannels?.map(\.id) ?? [])
        let entry =
            entry
            ?? ModuleEntry(
                manifest: manifest, folder: "", codeSha256: "", manifestSha256: nil, origin: .dev,
                sampleData: true)
        return CallPolicy(
            isOn: isOn,
            has: { asks.contains($0) },
            hasTarget: { $0.permission == .slackRead && chosen.contains($0.value) },
            secrets: { [] },
            calling: {
                CallingModule(
                    entry: entry, isOn: { isOn() }, allows: { isOn() && asks.contains($0) })
            })
    }
}
