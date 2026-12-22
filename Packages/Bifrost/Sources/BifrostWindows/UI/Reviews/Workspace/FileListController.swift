// The files of the open pull request, at the left of its code. A click goes to the file, and the
// marked one is the file you're reading.
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

@MainActor
final class FileListController: NSViewController {
    let page: ReviewPage
    let list = RowTable(style: .inset)
    private var follow: Task<Void, Never>?

    init(page: ReviewPage) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    isolated deinit { follow?.cancel() }

    override func loadView() {
        list.table.setAccessibilityLabel("Files")
        list.onSelect = { [weak self] _, last in
            if let last { self?.page.go(to: last) }
        }
        view = list
        refresh()
        let changes = Observations { [page] in
            [page.reading.fileInView] + page.files.map { Optional($0.path) }
        }
        follow = Task { [weak self] in
            for await _ in changes { self?.refresh() }
        }
    }

    func refresh() {
        list.show(
            page.files.map { file in
                TableRow(
                    id: file.path, height: 24, shows: file.path,
                    view: { AnyView(FileListRow(path: file.path)) })
            })
        list.select(page.reading.fileInView.map { [$0] } ?? [])
    }
}

private struct FileListRow: View {
    let path: String

    var body: some View {
        Text(FileName(path).name).lineLimit(1).truncationMode(.middle)
            .foregroundStyle(ThemeTokens.text.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .help(path)
    }
}
