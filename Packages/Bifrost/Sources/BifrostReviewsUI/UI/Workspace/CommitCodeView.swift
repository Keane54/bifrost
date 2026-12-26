// The code on the page of a fix, of a resolved merge or of one commit, with a header for each
// file (CommitCode).
import BifrostLook
import BifrostReviews
import SwiftUI

struct CommitCodeView: View {
    let code: CommitCode
    let page: ReviewPage

    var body: some View {
        DiffViewer(
            DiffShown(
                layout: page.files.choices.layout, comparison: code.comparisonID,
                files: code.shown, header: { AnyView(CommitFileHeader(path: $0, code: code)) },
                card: { _ in AnyView(EmptyView()) }, takesComments: false),
            jump: code.jump, tell: { code.heard($0) }
        )
        .environment(\.codeSize, page.codeSize)
    }
}

private struct CommitFileHeader: View {
    let path: String
    let code: CommitCode

    var body: some View {
        let isFolded = code.shown.first { $0.path == path }?.folded ?? false
        HStack(spacing: 9) {
            FileTitle(path: path, isFolded: isFolded) { code.fold(path) }
            if let file = code.file(path) {
                Group {
                    if let from = file.shownOldPath {
                        Text("Moved from \(from)").truncationMode(.head).help(from)
                    }
                    if let mode = file.shownMode { Text(FilesText.mode(mode)) }
                }
                .font(WritingLook.text(.second)).foregroundStyle(WritingLook.dim)
            }
            Spacer(minLength: 0)
            if isFolded, code.unloaded.contains(path) {
                Text("Couldn\u{2019}t load changes")
                Button("Try again") { code.fold(path) }
            }
        }
        .fileHeader()
    }
}
