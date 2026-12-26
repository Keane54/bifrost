// The rules of each repository: what you said when you dismissed a finding, for every later review
// there (docs/behaviour/reviews.md, "Rules"). They're only made from what you type, they stay on
// this Mac in state.json, and the only place they go is the input of a review.
import BifrostFoundation

package struct ReviewRule: Sendable, Equatable, Identifiable {
    package static let maxText = 200

    package let id: String
    package var text: String
    // The finding it was made from, and what that's called in the list, as the finding goes with
    // its pull request.
    package let finding: String
    package let title: String
    package let number: Int

    package init(id: String, text: String, finding: String, title: String, number: Int) {
        self.id = id
        self.text = text
        self.finding = finding
        self.title = title
        self.number = number
    }

    // One line with nothing in it that you can't see, so a pasted text can't pass for more than
    // one rule. nil when nothing's left.
    package static func clean(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let kept = withoutHiddenCharacters(line).cut(utf16: maxText).trimmed()
        return kept.isEmpty ? nil : kept
    }

    // What the agent gets of it.
    var json: JSONValue { ["id": .string(id), "text": .string(text)] }
}

package struct ReviewRules: Sendable, Equatable {
    // In one repository. The agent has to hold each finding against all of them.
    package static let limit = 30

    private struct Repository: Sendable, Equatable {
        // nil: another repository has the name now.
        var name: RepoName?
        // GitHub's number for it, which stays when it's renamed. nil until Bifrost has read it.
        var id: Int?
        var rules: [ReviewRule] = []
    }

    private var repositories: [Repository] = []

    package init() {}

    package var isEmpty: Bool { repositories.isEmpty }

    // Oldest first.
    package internal(set) subscript(_ repo: RepoName) -> [ReviewRule] {
        get { repositories.first { $0.name == repo }?.rules ?? [] }
        set {
            if let at = repositories.firstIndex(where: { $0.name == repo }) {
                repositories[at].rules = newValue
            } else {
                repositories.append(Repository(name: repo, rules: newValue))
            }
            repositories.removeAll(where: \.rules.isEmpty)
        }
    }

    // Puts one in, at the end or back where it was.
    package mutating func add(_ rule: ReviewRule, to repo: RepoName, at place: Int? = nil) {
        var rules = self[repo]
        guard rules.count < Self.limit, !rules.contains(where: { $0.id == rule.id }) else { return }
        rules.insert(rule, at: min(place ?? rules.count, rules.count))
        self[repo] = rules
    }

    package mutating func edit(_ id: String, _ text: String, in repo: RepoName) {
        guard let text = ReviewRule.clean(text),
            let at = self[repo].firstIndex(where: { $0.id == id })
        else { return }
        self[repo][at].text = text
    }

    package mutating func delete(_ id: String, in repo: RepoName) {
        self[repo].removeAll { $0.id == id }
    }

    // GitHub gave this name and this number for a repository. Its rules come along when it was
    // renamed, with what you've made under the new name before Bifrost knew. One that merely has
    // the old name of another now gets none of the other's.
    package mutating func seen(_ name: RepoName, as id: Int) {
        for at in repositories.indices
        where repositories[at].name == name && repositories[at].id.map({ $0 != id }) == true {
            repositories[at].name = nil
        }
        let new = repositories.firstIndex { $0.name == name && $0.id == nil }
        guard let known = repositories.firstIndex(where: { $0.id == id }) else {
            if let new { repositories[new].id = id }
            return
        }
        repositories[known].name = name
        guard let new else { return }
        repositories[known].rules += repositories[new].rules
        repositories.remove(at: new)
    }
}

// MARK: - The JSON

extension ReviewRules {
    init(_ values: [JSONValue], dropped: inout DroppedFields) {
        for value in values {
            guard let object = StoredObject(value, place: "rules") else {
                dropped.add("rules")
                continue
            }
            let one = Repository(
                name: object["name"]?.string.flatMap(RepoName.init), id: object["id"]?.wholeNumber,
                rules: object.list("rules", &dropped, ReviewRule.init(stored:)))
            // With neither, nobody could find them again, but they're still what you typed.
            if !one.rules.isEmpty { repositories.append(one) }
        }
    }

    var stored: JSONValue {
        .array(
            repositories.map {
                [
                    "name": .text($0.name?.description), "id": $0.id.map(JSONValue.int) ?? .null,
                    "rules": .array($0.rules.map(\.stored)),
                ]
            })
    }
}

extension ReviewRule {
    fileprivate init?(stored value: JSONValue) {
        guard let fields = value.object, let id = fields["id"]?.string,
            let text = fields["text"]?.string
        else { return nil }
        self.init(
            id: id, text: text, finding: fields["finding"]?.string ?? "",
            title: fields["title"]?.string ?? "", number: fields["number"]?.wholeNumber ?? 0)
    }

    fileprivate var stored: JSONValue {
        [
            "id": .string(id), "text": .string(text), "finding": .string(finding),
            "title": .string(title), "number": .int(number),
        ]
    }
}
