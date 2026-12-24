// How you like to read code in the review window. It's kept for the next time, whatever pull
// request that is.
import BifrostReviews

package struct ReviewChoices: Codable, Sendable, Equatable {
    package static let codeSizes = 9.0...24.0
    package static let usualCodeSize = 12.0

    package var sideBySide = false
    package var byPath = false
    package var codeSize = ReviewChoices.usualCodeSize
    // true: you don't want to hear any more that an agent could try to fix failing CI. Optional, as
    // the choices of an older Bifrost don't have it.
    package var hidesCITip: Bool?
    // Where the session sits, and the size you've given it in each of the two places. Optional for
    // the same reason.
    package var sessionIsBeside: Bool?
    package var sessionWidth: Double?
    package var sessionHeight: Double?

    package init() {}

    package var layout: DiffLayout { sideBySide ? .sideBySide : .unified }
    package var order: FileList.Order { byPath ? .path : .reading }
}
