// How one AI provider's credit looks, and how Bifrost names its models in a trailer. The words
// are in lower case.
package struct AIProvider: Sendable {
    // The name of the provider's models in the trailer Bifrost writes, for example "Claude".
    package var name: String
    // The program that runs the agent, for a text that says where something goes or what to update.
    package var program: String
    // The address of the trailer Bifrost writes.
    package var address: String
    // A co-author trailer is the provider's when its address is at one of these domains...
    package var domains: [String]
    // ...or its name is a model's: the provider's name with one family and maybe a version
    // ("Claude Opus 4.5"), or one of the agents ("Claude Code"). The bare name ("Claude") only
    // counts with a noreply address or none, so a person called Claude keeps their line.
    package var families: [String]
    package var agents: [String]
    // The products a "Generated with" line names.
    package var products: [String]

    package static let anthropic = AIProvider(
        name: "Claude", program: "Claude Code", address: "noreply@anthropic.com",
        domains: ["anthropic.com"],
        families: ["opus", "sonnet", "haiku", "fable"], agents: ["claude code"],
        products: ["claude code", "claude"])

    // The provider of the sessions now, whose models a trailer names.
    package static let current = anthropic
}
