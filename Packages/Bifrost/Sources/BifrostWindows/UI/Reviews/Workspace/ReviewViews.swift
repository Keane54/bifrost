// What several views of the review window use: what's been said, what couldn't be read, and the
// list of keys.
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

struct PartTitle: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(QueueLook.font(.heading))
            .foregroundStyle(Look.strong.color)
            .accessibilityAddTraits(.isHeader)
    }
}

// Something couldn't be read. With an earlier answer still up, it says how old that is.
struct ReadProblem: View {
    let page: ReviewPage
    let text: String
    var detail: String?
    var from: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(
                    from.map {
                        "\(text). This is from "
                            + "\(ShortTime.text($0, now: page.now, zone: page.zone))."
                    } ?? text)
                Button("Try again") { page.facts.read() }
                    .buttonStyle(LookButtonStyle(style: QueueLook.style, small: true))
            }
            if let detail {
                Text(detail).foregroundStyle(Look.second.color)
            }
        }
    }
}

// What's been said.
struct TalksView: View {
    let page: ReviewPage
    // The ones that are up already, as a point that takes you there.
    var elsewhere: Set<NodeID> = []

    var body: some View {
        switch page.facts.talk {
        case nil: Text("Loading conversations\u{2026}").foregroundStyle(Look.second.color)
        case .unread(let why):
            ReadProblem(page: page, text: "Couldn\u{2019}t load conversations", detail: why)
        case .whole(let pr, let at): talks(pr, at, isPart: false)
        case .part(let pr, let at): talks(pr, at, isPart: true)
        }
    }

    @ViewBuilder
    private func talks(_ pr: FullPR, _ at: Date, isPart: Bool) -> some View {
        let all = PRText.talks(pr).filter { talk in
            guard let id = talk.conversation, elsewhere.contains(id) else { return true }
            return isAnswering(talk)
        }
        // One you're answering isn't put away, even when somebody resolves it meanwhile.
        let resolved = all.filter { $0.isResolved && !isAnswering($0) }
        let open = all.filter { !$0.isResolved || isAnswering($0) }
        // Not a lazy one, as that could take a box away with the keyboard in it.
        VStack(alignment: .leading, spacing: 10) {
            if !all.isEmpty || isPart || page.facts.isTalkOld {
                PartTitle(elsewhere.isEmpty ? "Conversations" : "Other conversations")
            }
            if page.facts.isTalkOld {
                ReadProblem(page: page, text: "Couldn\u{2019}t refresh", from: at)
            }
            if isPart { Text("There are more on GitHub") }
            ForEach(open) { TalkView(talk: $0, page: page).id($0.id) }
            if !resolved.isEmpty {
                DisclosureGroup("\(resolved.count) resolved") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(resolved) { TalkView(talk: $0, page: page) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
            }
        }
    }

    private func isAnswering(_ talk: PRText.Talk) -> Bool {
        talk.conversation.map(page.writing.isAnswering) ?? false
    }
}

// One conversation: how it began, and the rest once you open it or answer it.
private struct TalkView: View {
    let talk: PRText.Talk
    let page: ReviewPage
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(talk.shown(isWhole: isWhole)) { one in
                said(one, place: one.id == talk.said.first?.id ? talk.place : nil)
                if isWhole || !hasMore, talk.conversation != nil, let comment = NodeID(one.id) {
                    SentCommentView(id: comment, page: page, section: .overview)
                }
            }
            if isWhole, talk.isPart { Text("There\u{2019}s more on GitHub") }
            if hasMore, !isAnswering {
                Button(isOpen ? "Show less" : more) { isOpen.toggle() }
                    .buttonStyle(.plain)
                    .foregroundStyle(Look.second.color)
            }
            if let conversation = talk.conversation {
                AnswerView(conversation: conversation, page: page, section: .overview)
            } else if let item = NodeID(talk.id) {
                FixRow(item: item, page: page)
            }
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
            Look.controlEdge.color.frame(width: Look.stripe).accessibilityHidden(true)
        }
    }

    private static let shortLines = 4

    private var isAnswering: Bool { talk.conversation.map(page.writing.isAnswering) ?? false }
    private var isWhole: Bool { isOpen || isAnswering }

    private var isLong: Bool {
        Prose.isLong(
            talk.said.first?.typed ?? "", lines: Self.shortLines, hidesHints: true)
    }
    private var hasMore: Bool { talk.said.count > 1 || isLong || talk.isPart }

    private var more: String {
        let replies = talk.said.count - 1
        if talk.isPart { return "\(replies)+ replies" }
        return replies == 0 ? "Show more" : replies == 1 ? "1 reply" : "\(replies) replies"
    }

    private func said(_ said: PRText.Talk.Said, place: String? = nil) -> some View {
        SaidView(
            said: said, page: page, place: place, path: talk.path,
            lines: isWhole ? nil : Self.shortLines)
    }
}

// One comment: who, when, where and the words.
struct SaidView: View {
    let said: PRText.Talk.Said
    let page: ReviewPage
    var place: String?
    var path: String?
    var lines: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(said.author).fontWeight(.medium)
                Text(ShortTime.text(said.at, now: page.now, zone: page.zone))
                    .foregroundStyle(Look.second.color)
                if let place {
                    Text(place).foregroundStyle(Look.second.color).help(path ?? "")
                }
            }
            Prose(said.typed, lines: lines, hidesHints: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// With nothing open there's nothing to say, as the list is right beside it.
struct EmptyPage: View {
    var body: some View {
        Color.clear.accessibilityHidden(true)
    }
}

// "PRQueue.swift" and "Sources/Model".
struct FileName {
    let name: String
    let folder: String

    init(_ path: String) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        name = parts.last.map(String.init) ?? path
        folder = parts.dropLast().joined(separator: "/")
    }
}

// Every key of the window, as ? shows them.
struct ShortcutsView: View {
    let explains: Bool
    let close: () -> Void

    private static let others: [(String, String)] = [
        ("Other Side", "\u{2325}\u{2318}\u{2190}  \u{2325}\u{2318}\u{2192}"),
        ("Add to Draft", "\u{2318}\u{21a9}"),
        ("Code Size", "\u{2318}+  \u{2318}\u{2212}  \u{2318}0"),
        ("One Step Back", "Esc"),
        ("Close Window", "\u{2318}W"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Keyboard shortcuts").font(.headline)
            HStack(alignment: .top, spacing: 40) {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                    lines(ofFiles: false)
                    ForEach(Self.others, id: \.0) { title, keys in line(title, keys) }
                    if explains {
                        line("Share with \(Attribution.provider.program)", "\u{2318}\u{21a9}")
                    }
                }
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                    lines(ofFiles: true)
                }
            }
            HStack {
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .fixedSize()
    }

    private func lines(ofFiles: Bool) -> some View {
        let commands = ReviewCommand.allCases.filter {
            $0.keyText != nil && $0.isOfFiles == ofFiles && ($0 != .explain || explains)
        }
        return ForEach(commands, id: \.self) { line($0.title, $0.keyText ?? "") }
    }

    private func line(_ title: String, _ keys: String) -> some View {
        GridRow {
            Text(title)
            Text(keys).foregroundStyle(Look.second.color).gridColumnAlignment(.trailing)
        }
    }
}
