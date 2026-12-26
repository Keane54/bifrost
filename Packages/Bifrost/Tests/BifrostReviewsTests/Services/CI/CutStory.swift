// A story told once whole, which finds its steps, and then once for each way to cut each of them
// (Steps.cuts), for CIRoundCutTests and RequestCutTests.
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

// Some of the cuts of a story, as a test case of its own, so a long story runs side by side with
// itself. The slices follow each other, so an early step is in an early one.
struct Slice: Sendable, CustomTestStringConvertible {
    let number, count: Int
    static func of(_ count: Int) -> [Slice] {
        (1...count).map { Slice(number: $0, count: count) }
    }
    func of<Cut>(_ all: [Cut]) -> ArraySlice<Cut> {
        all[(all.count * (number - 1) / count)..<(all.count * number / count)]
    }
    var testDescription: String { "slice \(number) of \(count)" }
}

extension CIWorld {
    // A failure names its cut, like "quit at step 28, write resolveReviewThread". To tell only that
    // one, filter by the test and set BIFROST_CUT to "quit at step 28,". It prints what it tells.
    // slice: only these cuts of the story. The slices tell it whole once between them, under the
    // name that they share.
    // needs: the steps that make the story worth telling, so it never passes by doing nothing.
    // after: the last step that this story shares with another one of the suite. The ones up to
    // there are cut in that story, and what's after them isn't known yet at that time.
    // until: the first step that it shares with another one again, which is still cut.
    // down: the line can also stay down after a push or a write (Steps.Cut.down).
    // clicks: the promises click on what waits, so the cuts stop where the story does.
    // copies: a kill begins in a copy of the files as they were just before the step (Moment).
    // It's cheaper than the story all over again, and nothing of the old life can write any more.
    // Until the commit of a fix is made, Bifrost knows the files of the turn by their stamps. Those
    // of a copy are new, so it would take them for edited, and such a kill needs the whole story.
    // A step that wrote nothing gets no kill or quit of its own, as the one before it left the
    // same, and neither does a read.
    // GitHub's list of calls starts anew in it, so it's not for promises that count those.
    static func tell(
        _ slice: Slice = Slice(number: 1, count: 1), of name: String = "",
        needs: [String], after shared: String? = nil, until last: String? = nil,
        down: Bool = false, clicks: Bool = false, copies: Bool = false,
        from begin: @escaping @MainActor (Steps.Plan?) async throws -> CIWorld,
        _ story: @escaping @MainActor (CIWorld) async throws -> Void,
        then promises: @escaping @MainActor (CIWorld, Steps.Cut?) async throws -> Void
    ) async throws {
        let whole = try await Telling.shared(by: slice, of: name) {
            try await toldWhole(
                needs: needs, after: shared, until: last, down: down, clicks: clicks,
                copies: copies, from: begin, story, then: promises)
        }
        let only = ProcessInfo.processInfo.environment["BIFROST_CUT"]
        let cuts = slice.of(whole.cuts)
        #expect(!cuts.isEmpty, "\(slice.testDescription) has no cuts")
        for cut in cuts where only.map(cut.name.contains) != false {
            if only != nil { print("Only the cut", cut.name) }
            let w: CIWorld
            if let moment = cut.moment {
                w = try await moment.goesOn(like: whole)
                w.told = cut.name
            } else {
                w = try await begin(cut.plan)
                w.told = cut.name
                try await story(w)
                if w.steps.isDead || w.steps.isStopped { try await w.restart() }
            }
            try await promises(w, cut.plan.cut)
            await w.end()
        }
    }

    // The story with nothing cut, and the cuts that it gives.
    private static func toldWhole(
        needs: [String], after shared: String?, until last: String?, down: Bool, clicks: Bool,
        copies: Bool, from begin: (Steps.Plan?) async throws -> CIWorld,
        _ story: (CIWorld) async throws -> Void,
        then promises: (CIWorld, Steps.Cut?) async throws -> Void
    ) async throws -> Telling {
        let whole = try await begin(nil)
        let images = Images()
        if copies { images.follow(whole) }
        try await story(whole)
        let steps = whole.steps
        steps.before.withLock { $0 = nil }
        for name in needs { #expect(steps.names.contains(name), "\(steps.names)") }
        let moments = try images.made().map { Moment(of: whole, $0) }
        // What the promises do is no part of the story.
        let ofTheStory = clicks ? steps.cuts(after: shared, until: last, down: down) : nil
        try await promises(whole, nil)
        await whole.end()
        var cuts: [Telling.Cut] = []
        for (name, plan) in ofTheStory ?? steps.cuts(after: shared, until: last, down: down) {
            var moment: Moment?
            if copies, case .number(let index) = plan.step {
                let at = moments.firstIndex { $0.index == index }
                if plan.cut == .quit, let at {
                    if at > 0, moments[at].isSame(as: moments[at - 1]) { continue }
                    moment = moments[at].needsStamps ? nil : moments[at]
                }
                if plan.cut == .stop {
                    guard let at else { continue }
                    let next = at + 1 < moments.count ? moments[at + 1] : nil
                    if next?.isSame(as: moments[at]) == true { continue }
                }
            }
            cuts.append(Telling.Cut(name: name, plan: plan, moment: moment))
        }
        return Telling(cuts: cuts, hub: whole.hub, later: whole.later, config: whole.config)
    }
}

// What the whole story gives to each slice of its cuts.
@MainActor
private struct Telling {
    struct Cut {
        let name: String
        let plan: Steps.Plan
        // A kill goes on from here, if a copy will do.
        let moment: Moment?
    }
    let cuts: [Cut]
    let hub: Hub, later: Hub
    let config: ReviewsConfig

    private static var made: [String: (whole: Task<Telling, any Error>, left: Int)] = [:]

    // The first slice tells the story, and the copies go once the last one has them.
    static func shared(
        by slice: Slice, of name: String, _ tell: @escaping @MainActor () async throws -> Telling
    ) async throws -> Telling {
        guard slice.count > 1 else { return try await tell() }
        let whole = made[name]?.whole ?? Task { try await tell() }
        let left = (made[name]?.left ?? slice.count) - 1
        made[name] = left > 0 ? (whole, left) : nil
        return try await whole.value
    }
}

// The files of a world just before each step that changes something.
private final class Images: Sendable {
    typealias Image = (index: Int, image: FolderImage, needsStamps: Bool)
    private let all = Mutex<[Result<Image, any Error>]>([])

    @MainActor func follow(_ world: CIWorld) {
        let (root, state) = (world.root, CIWorld.layout(world.root).stateFile)
        world.steps.before.withLock {
            $0 = { index in
                let image = Result {
                    let image = try FolderImage(
                        of: root,
                        folders: FileManager.default.contentsOfDirectory(atPath: root).sorted())
                    let saved = try JSONDecoder().decode(
                        StoredReviewsState.self, from: Data(contentsOf: state))
                    let isOpen = saved.state.prs.values.contains {
                        $0.outbox.map(OutboxRules.commitOpen) == true
                    }
                    return (index, image, isOpen) as Image
                }
                self.all.withLock { $0.append(image) }
            }
        }
    }
    func made() throws -> [Image] { try all.withLock { $0 }.map { try $0.get() } }
}

// What a kill just before a step leaves: the files, and what GitHub and you have seen so far.
@MainActor
private struct Moment {
    let index: Int
    let needsStamps: Bool
    let seed: Seed
    // The steps that had begun, with the one that the kill came to: nobody can know by then
    // whether it still went, so a push counts as one.
    let names: [String]
    let threads: [WritesData.Thread]
    let notices: [ReviewsNotice]

    init(of world: CIWorld, _ made: Images.Image) {
        (index, needsStamps) = (made.index, made.needsStamps)
        seed = Seed(
            root: world.root, image: made.image, commits: world.commits, agent: world.sessionStart)
        names = Array(world.steps.names.prefix(made.index + 1))
        threads = world.history.last { $0.steps <= made.index }?.threads ?? world.threads
        let told = world.noticed.values.count { $0 <= made.index }
        notices = Array(world.notices.values.prefix(told))
    }

    // Nothing changed on the disk since the other one, and nothing went to GitHub or to you.
    func isSame(as other: Moment) -> Bool {
        let steps = names.dropLast().dropFirst(other.names.count - 1)
        return !steps.contains { $0 == "git push" || $0.hasPrefix("write ") }
            && notices.count == other.notices.count && seed.image.isSame(as: other.seed.image)
    }

    func goesOn(like whole: Telling) async throws -> CIWorld {
        try await CIWorld(
            seed, hub: whole.hub, later: whole.later, config: whole.config
        ) { w in
            (w.threads, w.earlier) = (threads, names)
            for notice in notices { w.notices.record(notice) }
        }
    }
}
