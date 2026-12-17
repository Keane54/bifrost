// This build's inventory, written by hand from the specs and modules/protocol/wire.lock.json until
// the generator writes it beside ModuleCall's names from the same model, so the two can't drift.
// Until then HostInventoryTests holds it to ModuleCall's names and the capability examples.
extension HostInventory {
    static let build = HostInventory(capabilities: [
        "storage": Capability(
            title: "Storage", revision: 1,
            calls: ["storage.get": ["key"], "storage.set": ["key", "value"]]),
        "notify": Capability(
            title: "Notifications", revision: 1, calls: ["notify": ["body", "title"]]),
        "bifrost-data": Capability(
            title: "Bifrost Data", revision: 1,
            calls: ["sessions.list": [], "usage.get": [], "serviceStatus.get": []]),
        "jobs": Capability(
            title: "Jobs", revision: 2, calls: ["llm.job": ["input", "json", "prompt"]]),
        "discuss": Capability(
            title: "Discuss", revision: 1, calls: ["discuss.request": ["cards", "title"]]),
        "slack": Capability(
            title: "Slack", revision: 1,
            calls: [
                "slack.channels": [], "slack.history": ["channel", "limit"],
                "slack.thread": ["channel", "ts"], "slack.user": ["id"],
            ]),
        "links": Capability(title: "Links", revision: 1),
    ])
}
