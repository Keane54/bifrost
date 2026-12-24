// Whether the failed checks of For review PRs have to pass (docs/behaviour/reviews.md, "The
// GitHub data"). GitHub only says that for a check together with the number of its PR, which a
// search can't give, so the poll asks for it in one call of its own, and only when it doesn't know
// it yet.
import BifrostFoundation
import Foundation

enum FailedChecksQuery {
    static let name = "FailedChecks"
    // The most that GitHub gives in one page, so nearly every PR has all of them here.
    static let checksLimit = 100

    @MainActor
    static func query(_ prs: [PRKey]) -> GitHubQuery {
        var variables: [String: GraphQLValue] = [:]
        for (index, pr) in prs.enumerated() {
            variables["owner\(index)"] = .string(pr.repo.owner)
            variables["repo\(index)"] = .string(pr.repo.name)
            variables["number\(index)"] = .int(pr.number)
        }
        let names = prs.indices.map {
            "$owner\($0): String!, $repo\($0): String!, $number\($0): Int!"
        }
        let text = """
            query \(name)(\(names.joined(separator: ", "))) {
            \(prs.indices.map(one).joined(separator: "\n"))
            }
            """
        return GitHubQuery(name: name, text: text, variables: variables)
    }

    private static func one(_ index: Int) -> String {
        """
          pr\(index): repository(owner: $owner\(index), name: $repo\(index)) {
            pullRequest(number: $number\(index)) {
              headRefOid
              commits(last: 1) {
                nodes {
                  commit {
                    oid
                    statusCheckRollup {
                      state
                      contexts(first: \(checksLimit)) {
                        pageInfo { hasNextPage }
                        nodes {
                          __typename
                          ... on CheckRun {
                            name status conclusion databaseId
                            isRequired(pullRequestNumber: $number\(index))
                          }
                          ... on StatusContext {
                            context state isRequired(pullRequestNumber: $number\(index))
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        """
    }

    // For each PR, its head and whether none of the checks that failed there has to pass. One that
    // the answer doesn't settle isn't in it.
    @MainActor
    static func read(_ prs: [PRKey], client: GitHubClient) async throws(GitHubError)
        -> [PRKey: (head: String, isOptional: Bool)]
    {
        decode(try await client.read(query(prs)), prs)
    }

    static func decode(_ data: Data, _ prs: [PRKey]) -> [PRKey: (head: String, isOptional: Bool)] {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { return [:] }
        var read: [PRKey: (head: String, isOptional: Bool)] = [:]
        for (index, pr) in prs.enumerated() {
            guard let pull = wire.data?["pr\(index)"]?.decoded?.pullRequest,
                let head = pull.headRefOid
            else { continue }
            // Only the checks are asked for, so what else is missing is no fault.
            var faults = WireFaults()
            guard let isOptional = pull.headChecks(&faults).failsOnlyOptional else { continue }
            read[pr] = (head, isOptional)
        }
        return read
    }

    private struct Wire: Decodable {
        struct Repository: Decodable { var pullRequest: PullRequestWire? }
        var data: [String: Lenient<Repository>]?
    }
}

extension HeadChecks {
    // Whether no failed check of the head has to pass. nil: nothing failed, or not everything is
    // known, for example when GitHub has more checks or didn't say it for one that failed.
    var failsOnlyOptional: Bool? {
        guard onHead, rollup == .failing else { return nil }
        let failed = checks.filter(\.isFailed)
        if failed.contains(where: { $0.need == .required }) { return false }
        guard !cut, !failed.isEmpty, failed.allSatisfy({ $0.need == .notRequired }) else {
            return nil
        }
        return true
    }
}
