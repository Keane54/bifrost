// The three views of a pull request in the review window. Overview and Checks only say what the
// list already knows.
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

struct OverviewView: View {
    let page: ReviewPage

    var body: some View {
        if let row = page.row {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.title).font(.title2.weight(.semibold))
                            .textSelection(.enabled)
                        Text(Self.about(row)).foregroundStyle(ThemeTokens.textDim.color)
                    }
                    if row.group == .needsAttention {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(PRGroup.needsAttention.title).font(.headline)
                            ForEach([row.reason] + row.others, id: \.self) { reason in
                                Text(reason.line(now: page.now, zone: page.zone))
                            }
                        }
                    }
                }
                .foregroundStyle(ThemeTokens.text.color)
                .padding(24)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        } else {
            EmptyPage()
        }
    }

    static func about(_ row: PRQueueRow) -> String {
        let who = row.isYours ? "You" : row.author
        let place = "\(row.id.repo.name) #\(row.id.number)"
        return who.isEmpty ? place : "\(place) \u{00b7} \(who)"
    }
}

struct ChecksView: View {
    let page: ReviewPage

    var body: some View {
        if let row = page.row {
            Text(text(row)).foregroundStyle(ThemeTokens.textDim.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyPage()
        }
    }

    private func text(_ row: PRQueueRow) -> String {
        switch row.mark {
        case .failed: "Checks failed"
        case .running: "Checks running"
        case nil: "Check status unknown"
        }
    }
}

// With nothing open there's nothing to say, as the list is right beside it.
private struct EmptyPage: View {
    var body: some View {
        Color.clear.accessibilityHidden(true)
    }
}

struct FilesView: View {
    let page: ReviewPage

    var body: some View {
        switch page.changes {
        case .none: EmptyPage()
        case .loading: DiffNote(text: "Loading changes\u{2026}")
        case .failed:
            VStack(spacing: 8) {
                Text("Couldn\u{2019}t load changes.")
                Button("Try again") { page.load() }
            }
            .foregroundStyle(ThemeTokens.text.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .shown:
            DiffViewer(
                DiffShown(
                    comparison: page.comparisonID, files: page.files,
                    header: { AnyView(FileHeader(path: $0, page: page)) },
                    card: { _ in AnyView(EmptyView()) }),
                jump: page.jump, tell: { page.heard($0) }
            )
            .environment(\.codeSize, page.codeSize)
        }
    }
}

// A file's own line above its code. It folds the file, and says so when its diff couldn't be
// loaded.
struct FileHeader: View {
    let path: String
    let page: ReviewPage

    private var isFolded: Bool { page.files.first { $0.path == path }?.folded ?? false }

    var body: some View {
        let isUnloaded = page.unloaded.contains(path)
        HStack(spacing: 8) {
            Button {
                page.fold(path)
            } label: {
                Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                    .frame(width: 16, height: 16)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(isUnloaded)
            .accessibilityLabel(isFolded ? "Expand \(path)" : "Collapse \(path)")
            Text(FileName(path).name).fontWeight(.medium)
                .foregroundStyle(ThemeTokens.text.color)
            Text(FileName(path).folder).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
            if isUnloaded {
                Text("Couldn\u{2019}t load changes")
                Button("Try again") { page.loadAgain(path) }.controlSize(.small)
            }
        }
        .foregroundStyle(ThemeTokens.textDim.color)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeTokens.title.color)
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
    let close: () -> Void

    private static let others: [(String, String)] = [
        ("Code Size", "\u{2318}+  \u{2318}\u{2212}  \u{2318}0"),
        ("One Step Back", "Esc"),
        ("Close Window", "\u{2318}W"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Keyboard shortcuts").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 32, verticalSpacing: 6) {
                ForEach(ReviewCommand.allCases.filter { $0.key != nil }, id: \.self) { command in
                    line(command.title, command.key.map { String($0).uppercased() } ?? "")
                }
                ForEach(Self.others, id: \.0) { title, keys in line(title, keys) }
            }
            HStack {
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func line(_ title: String, _ keys: String) -> some View {
        GridRow {
            Text(title)
            Text(keys).foregroundStyle(ThemeTokens.textDim.color).gridColumnAlignment(.trailing)
        }
    }
}
