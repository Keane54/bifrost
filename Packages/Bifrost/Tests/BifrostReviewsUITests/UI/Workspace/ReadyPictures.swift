// With BIFROST_PICTURES=1 these save what making a draft pull request ready looks like in the
// review window, in each of its states, and the line about a draft of yours that isn't safe, to
// .build/pictures/ready, for a person to look at beside the design.
import AppKit
import BifrostLook
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
@Suite(
    .serialized, .tags(.window),
    .enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
struct ReadyPictures {
    private func save(_ review: ReviewWindow, _ name: String, width: CGFloat) async throws {
        await review.settle { review.split.content.section == review.page.section }
        for _ in 0..<10 {
            review.window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        var image = try #require(Snapshot.image(of: review.split.view, background: .black))
        if let model = review.ready {
            image = try await SheetPicture.image(
                of: ReadySheet(model: model, account: "user-a") {}, over: image, width: width)
        }
        let folder = try Repo.root().appending(path: ".build/pictures/ready")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name)-\(Int(width)).png"))
    }

    @Test(arguments: [900.0, 1280])
    func theSheet(_ width: Double) async throws {
        let f = try ReadyModelTests()
        try f.draft(asked: ["user-b", "web-maintainers"])
        let review = f.workspace.window()
        defer { review.window.close() }
        review.window.setContentSize(NSSize(width: width, height: 800))
        await f.load()
        try await save(review, "button", width: width)
        let model = try await f.open(review)
        try await save(review, "sheet", width: width)
        try f.draft(asked: ["user-b", "user-c"])
        await model.act(.make, click: UserClick())
        try await save(review, "sheet-others", width: width)
        f.github.answers[f.write] = .failure(.timedOut)
        await model.act(.make, click: UserClick())
        try await save(review, "sheet-no-answer", width: width)
        review.endSheet()
        try await save(review, "button-in-doubt", width: width)
    }

    @Test(arguments: [900.0, 1280])
    func whenNobodyKnowsWhoIsAsked(_ width: Double) async throws {
        let f = try ReadyModelTests()
        let review = f.workspace.window()
        defer { review.window.close() }
        review.window.setContentSize(NSSize(width: width, height: 800))
        await f.load("Reload reviewers")
        try await save(review, "button-unread", width: width)
    }

    @Test(arguments: [900.0, 1280])
    func aDraftThatIsNotSafe(_ width: Double) async throws {
        let workspace = try Workspace()
        workspace.source.trouble = .unsaved
        let review = workspace.window()
        defer { review.window.close() }
        review.window.setContentSize(NSSize(width: width, height: 800))
        workspace.page.open(try Workspace.key(1))
        for section in ReviewSection.allCases {
            workspace.page.section = section
            try await save(review, "unsaved-\(section)", width: width)
        }
    }
}
