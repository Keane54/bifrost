// What Bifrost saves of your own review of one PR (docs/behaviour/reviews.md, "What's saved of
// your review"): your draft, the files you've viewed and the line you left, the results of its
// review rounds with what you did to them, text whose review has gone, and the review that went to
// GitHub without an answer. ReviewFiles keeps one file for each PR, apart from state.json, because
// an older Bifrost drops a field of a PR that it doesn't know.
// - A file that lacks a part, or holds one of another form than this Bifrost knows, doesn't read,
//   as a guess could lose your text or send a review twice. A field Bifrost doesn't know stays, in
//   each run, finding, submission and operation too. A run that doesn't read stays as it is, and
//   an operation of a kind or state it doesn't know keeps the submission open.
// - Nothing here is ever sent by itself. Only a click sends a review.
import BifrostFoundation
import Foundation

package struct SavedReview: Sendable, Equatable {
    // The version of the file. A file of a later one is left alone.
    package static let version = 1

    // Everything you've typed for GitHub and not sent.
    package var draft = ReviewDraft()
    // Your private notes, in the order you wrote them. They aren't in the draft, so they're never
    // in what's sent.
    package var notes: [PrivateNote] = []
    // New words for comments you've sent, until they're on GitHub. Each has its own click.
    package var edits: [CommentEdit] = []
    // The message you're writing for the commit of a fix, by the fix (DraftFix.id). It isn't part
    // of the draft and never goes from here: the commit only gets it once you save it
    // (ReviewRounds.rewordFix).
    package var messages: [NodeID: String] = [:]
    // What you've typed for the agent and not sent, at most one for each card.
    package private(set) var answers: [UnsentAnswer] = []
    // The replies of the agent's that you're rewriting and haven't saved, at most one for each
    // card.
    package private(set) var replies: [UnsentAnswer] = []
    // The files you've viewed, by path.
    package var viewed: [String: ViewedMark] = [:]
    // The line you left.
    package var place: LinePlace?
    // The results of the review rounds, oldest first.
    package private(set) var runs: [ReviewRun] = []
    // Texts you typed on a review that has gone since. They only show, until you delete them.
    package var earlier: [String] = []
    // The review that may have reached GitHub, or that differs from what you sent.
    package var submission: Submission?
    // The newest review of yours that isn't of a run, with what it was about. One from github.com
    // is saved by OutsideReviews.
    package var lastReview: ReviewedVersion?
    // The time of a review on GitHub that Bifrost couldn't read, or that may only be a reply. Until
    // it's known nothing can be compared, and lastReview stays for when it turns out to be a reply.
    package var unreadReview: Date?
    // What was there before the first try of something you took out of a list since, so that one
    // that got there after all is still found when you send it again (SubmissionList).
    package var tried: [String: [String]] = [:]
    // When a poll first said that the PR has closed or left every list, or nil while it's open.
    package var goneSince: Date?
    // The runs that this Bifrost can't read, as they are in the file.
    private var unreadRuns: [JSONValue] = []
    // The same for notes.
    private var unreadNotes: [JSONValue] = []
    private var unreadEdits: [JSONValue] = []
    private var unreadAnswers: [JSONValue] = []
    private var unreadReplies: [JSONValue] = []
    // The marks of viewed files, and the line you left, that hold something this Bifrost doesn't
    // know. Each stays as it is in the file until you change it.
    private var oddViewed: [String: JSONValue] = [:]
    private var oddPlace: JSONValue?
    package private(set) var unknown = UnknownFields()

    package init() {}

    // True when the file holds nothing worth keeping.
    package var isEmpty: Bool {
        var rest = self
        rest.goneSince = nil
        return rest == SavedReview()
    }

    // True when nothing in the file would be missed: no text you typed, no review that may be on
    // its way, and nothing that only a later Bifrost can read. Nobody misses which files they'd
    // viewed of a PR that's gone, or a new message for a commit that can't be pushed there.
    package var isSpent: Bool {
        draft.isSpent && earlier.isEmpty && isSettled && unreadRuns.isEmpty
            && unknown.values.isEmpty && runs.allSatisfy(\.isSpent)
            && notes.allSatisfy(\.isNothing) && unreadNotes.isEmpty
            && edits.allSatisfy(\.isNothing) && unreadEdits.isEmpty
            && answers.allSatisfy(\.isNothing) && unreadAnswers.isEmpty
            && replies.allSatisfy(\.isNothing) && unreadReplies.isEmpty
    }

    // A list that's all on GitHub is only a receipt.
    private var isSettled: Bool { submission.map { $0.next == .done } ?? true }

    // The run that left the mark. A mark from before the runs has none, so this makes one from it.
    // nil when that isn't safe, as the file has a run this Bifrost can't read: it may be this one,
    // with what you typed and what already went.
    package func run(of mark: RecommendationMark) -> ReviewRun? {
        runs.last { $0.matches(mark) } ?? (unreadRuns.isEmpty ? ReviewRun(mark) : nil)
    }

    // Save the run: in the place of the one with its ID, or beside the others.
    package mutating func keep(_ run: ReviewRun) {
        if let index = runs.firstIndex(where: { $0.id == run.id }) {
            runs[index] = run
        } else {
            runs.append(run)
        }
    }

    // Save the result of a round, with what you did to the findings that were there before. A
    // result that's here already keeps what you did to it. rules: the IDs of the rules that the
    // repository has now.
    package mutating func add(_ run: ReviewRun, rules: Set<String> = []) {
        guard !runs.contains(where: { $0.id == run.id }) else { return }
        var run = run
        let said = named(run.findings)
        withdrawDrafted(besides: said)
        run.findings = sorted(said).map { $0.ruled(by: rules) } + carriedOver(to: run.id)
        runs.append(run)
    }

    // The findings of the run as the agent has them now, once you've talked about them.
    package mutating func update(
        _ id: String, with new: ReviewRun, rules: Set<String> = []
    ) {
        guard let index = runs.firstIndex(where: { $0.id == id }) else { return }
        let old = runs[index]
        var new = new
        new.findings = named(new.findings)
        var run = old.updated(with: new) { sorted($0, besides: id) }
        run.findings = run.findings.map { $0.ruled(by: rules) }
        runs[index] = run
    }

    // What you did to a finding, of whichever run.
    package mutating func mark(_ finding: String, _ state: SavedFinding.State) {
        change(finding) { $0.state = state }
    }

    // It's in the draft's summary, rather than in a comment of its own.
    package mutating func putInSummary(_ finding: String) {
        change(finding) { $0.putInSummary() }
    }

    private mutating func change(_ finding: String, _ body: (inout SavedFinding) -> Void) {
        for run in runs.indices {
            guard let at = runs[run].findings.firstIndex(where: { $0.id == finding }) else {
                continue
            }
            body(&runs[run].findings[at])
        }
    }

    // Change one of the runs.
    package mutating func change(run id: String, _ body: (inout ReviewRun) -> Void) {
        guard let at = runs.firstIndex(where: { $0.id == id }) else { return }
        body(&runs[at])
    }

    // The draft's summary went, so what it had of the runs doesn't come back.
    mutating func summaryWent() {
        for at in runs.indices { runs[at].markInSummary(.submitted) }
    }

    // What you've typed for the question. It takes the place of a text for an earlier one on that
    // card, as nobody can answer that any more.
    package mutating func keepAnswer(_ text: String, to question: AskedQuestion) {
        dropAnswer(on: question.card)
        answers.append(UnsentAnswer(question, text: text))
    }

    package mutating func dropAnswer(on card: CardID) {
        answers.removeAll { $0.question.card == card }
    }

    // The same for a reply of the agent's in your words.
    package mutating func keepReply(_ text: String, to question: AskedQuestion) {
        dropReply(on: question.card)
        replies.append(UnsentAnswer(question, text: text))
    }

    package mutating func dropReply(on card: CardID) {
        replies.removeAll { $0.question.card == card }
    }

    // Only what was typed for one of these questions stays.
    mutating func keepAnswers(to asked: Set<AskedQuestion>) {
        answers.removeAll { !asked.contains($0.question) }
        replies.removeAll { !asked.contains($0.question) }
    }

    // Change the draft, with the findings that comments in it were made of. One about the whole
    // pull request is in the summary. It's a finding again when that's emptied, and in the draft
    // again when Cmd+Z brings the summary back. The agent's own summary goes the same way.
    package mutating func changeDraft(_ change: (inout ReviewDraft) -> Void) {
        let before = Set(draft.comments.compactMap(\.finding))
        let summary = draft.summary
        change(&draft)
        let after = Set(draft.comments.compactMap(\.finding))
        for finding in after.subtracting(before) { mark(finding, .drafted) }
        for finding in before.subtracting(after) { mark(finding, .open) }
        let (old, new) = (summary.trimmed(), draft.summary.trimmed())
        guard old.isEmpty != new.isEmpty || Self.isReplaced(old, new) else { return }
        for at in runs.indices {
            if !old.isEmpty { runs[at].markInSummary(.open) }
            if !new.isEmpty { runs[at].draft(in: new) }
        }
    }

    // All of it went in one go for something else, as when you select all of it and type. The two
    // can still have a letter in the same place.
    private static func isReplaced(_ old: String, _ new: String) -> Bool {
        if old == new || max(old.count, new.count) < 3 { return false }
        let start = zip(old, new).prefix { $0 == $1 }.count
        let end = zip(old.reversed(), new.reversed()).prefix { $0 == $1 }.count
        return start + end < 2
    }

    // The texts you typed that aren't in the run the panel shows.
    package func earlierTexts(besides shown: ReviewRun?) -> [String] {
        earlier + runs.filter { $0.id != shown?.id }.flatMap(\.typedTexts)
    }

    // True when there's text of yours that no review of a run shows: from an earlier one, or in the
    // draft.
    package var hasUnsentText: Bool {
        !earlierTexts(besides: nil).isEmpty || !draft.isSpent
    }

    // The same, or a private note, or new words for a comment you've sent.
    package var hasOwnText: Bool {
        hasUnsentText || !notes.allSatisfy(\.isNothing) || !edits.allSatisfy(\.isNothing)
    }

    // Everything you wrote, as texts to read and copy, for a PR that has left the lists.
    package var ownTexts: [String] {
        let edits = edits.filter { !$0.isNothing }.map(\.text)
        return draft.texts + edits + notes.filter { !$0.isNothing }.map(\.placed)
            + earlierTexts(besides: nil)
    }

    // Delete all of that. A draft that's being sent stays until that's settled, and so does what
    // only a newer Bifrost can read.
    package mutating func deleteOwnTexts() {
        deleteEarlier(besides: nil)
        notes = []
        edits = []
        if submissionCount == nil { changeDraft { $0.delete() } }
    }

    // The agent's result as Bifrost up to 1.7 saved it, only in the mark of state.json.
    package mutating func addResult(of mark: RecommendationMark?) {
        guard let mark, FindingsPlan.offers(mark), let run = run(of: mark) else { return }
        if !runs.contains(where: { $0.id == run.id }) { runs.append(run) }
    }

    package mutating func deleteEarlier(besides shown: ReviewRun?) {
        earlier = []
        for index in runs.indices where runs[index].id != shown?.id { runs[index].deleteTyped() }
    }

    // A review is about to go. If there's still a record of the one before it, GitHub has that one,
    // but not as it was sent or nobody could compare it.
    package mutating func send(_ next: Submission) {
        submittedUnseen()
        submission = next
    }

    // GitHub has the review of the submission, but no read found it there as it was sent, so your
    // words may be nowhere else. Its findings count as gone, and what you typed of it stays as
    // earlier text. A text that didn't go is still in the run.
    package mutating func submittedUnseen() {
        let run = submission?.review?.run
        func typed() -> [String] { runs.first { $0.id == run }?.typedTexts ?? [] }
        let before = typed()
        submitted()
        let left = typed()
        earlier += before.filter { !left.contains($0) }
    }

    // GitHub has the review of the submission as it was sent, so it's done. When its run may be one
    // this Bifrost can't read, nothing can say there what went. The record then stays, so a later
    // Bifrost that does read it doesn't offer the review again. at: GitHub's time of the review. It
    // tells this one from a later review of the same commit.
    package mutating func submitted(at: Date? = nil) {
        if let review = submission?.review {
            if let run = runs.firstIndex(where: { $0.id == review.run }) {
                runs[run].submitted(Set(review.findings))
                if let at { reviewed(runs[run].commit, runs[run].base, at: at) }
            } else if !unreadRuns.isEmpty {
                return
            }
        }
        submission = nil
    }

    // GitHub has a review you sent from here. at: GitHub's time of it, as that's how a poll knows
    // it again. A poll can have brought it already, but then maybe without its base.
    mutating func reviewed(_ commit: CommitID, _ base: ReviewedBase?, at: Date) {
        if let last = lastReview, last.at > at || last.at == at && last.base != nil { return }
        lastReview = ReviewedVersion(commit: commit, base: base, at: at)
    }

    // Why Bifrost leaves the file of a PR alone. It may hold a review that's on its way, so nothing
    // goes for the PR, and what you type there is kept only until Bifrost quits.
    package enum Shut: Sendable, Equatable {
        // A later version of Bifrost wrote it.
        case later
        // Bifrost can't read it, or can't move it out of the way.
        case unreadable

        package var message: String {
            switch self {
            case .later:
                "A newer Bifrost saved something for this pull request that this version can't "
                    + "read, so it can't keep what you type or send anything. Update Bifrost, or "
                    + "review on GitHub."
            case .unreadable:
                "Bifrost can't read what it saved for this pull request, so it can't keep what "
                    + "you type or send anything. Reopen Bifrost to try again, or review on GitHub."
            }
        }
    }

    // MARK: - The file

    package enum Read: Sendable, Equatable {
        case review(SavedReview)
        // The file is of a later version of Bifrost.
        case later
        case unreadable
    }

    package static func read(_ data: Data) -> Read {
        guard let fields = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object,
            let version = fields["version"]?.wholeNumber, version >= 1
        else { return .unreadable }
        if version > Self.version { return .later }
        var review = SavedReview()
        if let runs = fields["runs"] {
            guard let runs = runs.array else { return .unreadable }
            for value in runs {
                if let run = ReviewRun(value) {
                    review.runs.append(run)
                } else {
                    review.unreadRuns.append(value)
                }
            }
        }
        if let earlier = fields["earlier"] {
            guard let texts = earlier.every(\.string) else { return .unreadable }
            review.earlier = texts
        }
        if let draft = fields["draft"] {
            // Only a later version could have changed its form. The file stays where it is, so that
            // one still finds everything.
            guard let draft = ReviewDraft(draft) else { return .later }
            review.draft = draft
        }
        guard let notes = Self.list(fields["notes"], PrivateNote.init),
            let edits = Self.list(fields["edits"], CommentEdit.init),
            let answers = Self.list(fields["answers"], UnsentAnswer.init),
            let replies = Self.list(fields["replies"], UnsentAnswer.init)
        else { return .later }
        (review.notes, review.unreadNotes) = notes
        (review.edits, review.unreadEdits) = edits
        (review.answers, review.unreadAnswers) = answers
        (review.replies, review.unreadReplies) = replies
        if let messages = fields["messages"] {
            guard let items = messages.object else { return .later }
            for (fix, text) in items {
                guard let fix = NodeID(fix), let text = text.string else { return .later }
                review.messages[fix] = text
            }
        }
        // Neither of these holds anything you typed, so one that doesn't read costs no more than
        // itself.
        for (path, value) in fields["viewed"]?.object ?? [:] {
            let mark = ViewedMark(value)
            review.viewed[path] = mark
            if mark?.json != value { review.oddViewed[path] = value }
        }
        review.place = fields["place"].flatMap(LinePlace.init)
        if review.place?.json != fields["place"] { review.oddPlace = fields["place"] }
        // A build from before the runs kept the texts of the panel by themselves.
        let typed = fields["typed"].flatMap(Self.typedTexts)
        review.earlier += typed ?? []
        if let submission = fields["submission"] {
            // Moved aside, a review that may be on GitHub would be forgotten and offered again.
            guard let submission = Submission(submission) else { return .later }
            review.submission = submission
        }
        // Nothing you typed, so one that doesn't read is left out.
        review.lastReview = fields["lastReview"].flatMap(ReviewedVersion.init)
        review.unreadReview = fields["unreadReview"]?.time
        if let tried = fields["tried"] {
            guard let items = tried.object else { return .later }
            for (key, value) in items {
                guard let before = value.every(\.string) else { return .later }
                review.tried[key] = before
            }
        }
        // It only serves the clean-up, so one that doesn't read starts the time again.
        review.goneSince = fields["goneSince"]?.time
        var known: Set = [
            "version", "pr", "draft", "messages", "place", "runs", "earlier", "submission",
            "tried", "goneSince", "notes", "edits", "answers", "replies",
        ]
        if typed != nil { known.insert("typed") }
        known.formUnion(["lastReview", "unreadReview"])
        if fields["viewed"]?.object != nil { known.insert("viewed") }
        review.unknown = UnknownFields(fields, known: known)
        return .review(review)
    }

    // The items that read, and the others as they are. nil when it isn't a list.
    private static func list<Item>(
        _ value: JSONValue?, _ make: (JSONValue) -> Item?
    ) -> ([Item], [JSONValue])? {
        guard let value else { return ([], []) }
        return value.array.map { all in (all.compactMap(make), all.filter { make($0) == nil }) }
    }

    // The summary and each comment you'd changed, with its place above it. nil when it doesn't
    // read.
    private static func typedTexts(_ value: JSONValue) -> [String]? {
        guard let fields = value.object, let summary = fields["summary"]?.string else { return nil }
        let draft = fields["draft"]?.object
        var texts = summary == draft?["summary"]?.string ? [] : [summary]
        for comment in draft?["comments"]?.array ?? [] {
            guard let comment = comment.object, let path = comment["path"]?.string,
                let text = comment["text"]?.string
            else { return nil }
            // One you edited and then took out counts too, as you could still bring it back.
            if text == comment["was"]?.string { continue }
            let line = comment["line"]?.wholeNumber.map { " line \($0)" } ?? ""
            texts.append("\(path)\(line)\n\(text)")
        }
        return texts.filter { !$0.trimmed().isEmpty }
    }

    package func json(_ pr: PRKey) -> JSONValue {
        var fields: [String: JSONValue] = [
            "version": .int(Self.version), "pr": .string(pr.text),
        ]
        if draft != ReviewDraft() { fields["draft"] = draft.json }
        let notes = unreadNotes + notes.map(\.json)
        if !notes.isEmpty { fields["notes"] = .array(notes) }
        let edits = unreadEdits + edits.map(\.json)
        if !edits.isEmpty { fields["edits"] = .array(edits) }
        let answers = unreadAnswers + answers.map(\.json)
        if !answers.isEmpty { fields["answers"] = .array(answers) }
        let replies = unreadReplies + replies.map(\.json)
        if !replies.isEmpty { fields["replies"] = .array(replies) }
        if !messages.isEmpty {
            fields["messages"] = .object(
                Dictionary(uniqueKeysWithValues: messages.map { ($0.text, .string($1)) }))
        }
        // An odd one is written back as it was read, unless you've changed it since.
        var viewed = oddViewed.filter { ViewedMark($0.value) == self.viewed[$0.key] }
        viewed.merge(self.viewed.mapValues(\.json)) { odd, _ in odd }
        if !viewed.isEmpty { fields["viewed"] = .object(viewed) }
        let isOdd = oddPlace.map { LinePlace($0) == place } ?? false
        fields["place"] = isOdd ? oddPlace : place?.json
        let runs = unreadRuns + runs.map(\.json)
        if !runs.isEmpty { fields["runs"] = .array(runs) }
        if !earlier.isEmpty { fields["earlier"] = .array(earlier.map(JSONValue.string)) }
        fields["submission"] = submission?.json
        fields["lastReview"] = lastReview?.json
        if let unreadReview { fields["unreadReview"] = .time(unreadReview) }
        if !tried.isEmpty {
            fields["tried"] = .object(tried.mapValues { .array($0.map(JSONValue.string)) })
        }
        if let goneSince { fields["goneSince"] = .time(goneSince) }
        return .object(unknown.merged(with: fields))
    }
}

extension JSONValue {
    // Every item made by make, or nil when it isn't a list or one of them doesn't read.
    func every<Item>(_ make: (JSONValue) -> Item?) -> [Item]? {
        guard let array else { return nil }
        let items = array.compactMap(make)
        return items.count == array.count ? items : nil
    }
}
