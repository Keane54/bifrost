// Where the link of a proposal goes (docs/behaviour/reviews.md, "Huginn's proposals").
import BifrostReviews
import Foundation

extension ProposalCard {
    // The comment on GitHub, and only ever its https address on github.com.
    package var commentLink: URL? {
        guard let url, url.scheme == "https",
            url.host(percentEncoded: false)?.lowercased() == "github.com"
        else { return nil }
        return url
    }
}
