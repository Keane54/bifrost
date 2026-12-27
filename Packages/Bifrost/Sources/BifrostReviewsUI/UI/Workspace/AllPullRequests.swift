// Every pull request over the whole window, in the groups of the list: what you see with nothing
// open, or when you press 0 (docs/behaviour/review-window.md, "All pull requests").
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

@MainActor
final class AllPullRequests: NSViewController {
    let page: ReviewPage
    let list = RowTable(look: RowLook(line: Look.rowLine))
    private var follow: Task<Void, Never>?
    private var width: CGFloat = 0
    private var height: CGFloat = 0
    // The row the arrow keys are on. A click or Return opens it.
    private var here: PRKey?

    init(page: ReviewPage) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    isolated deinit { follow?.cancel() }

    override func loadView() {
        list.table.setAccessibilityLabel("Pull requests")
        list.onSelect = { [weak self] _, last in
            guard let self else { return }
            here = row(last)
        }
        list.onClick = { [weak self] in
            guard let self, let pr = row($0) else { return }
            page.open(pr)
        }
        list.onReturn = { [weak self] in
            // The search may have taken it out since, or you've folded its group.
            guard let self, let here, let row = page.queue[here], !page.isFolded(row.group)
            else { return }
            page.open(here)
        }
        list.onPointer = { [weak self] in self?.page.pointer(isOverList: $0) }
        list.onPointed = { [weak self] in self?.page.pointer(isOn: $0) }
        let repos = NSHostingView(rootView: RepoChips(page: page))
        repos.sizingOptions = []
        let view = FilledView(SoftLook.page)
        for part in [repos, list] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
            part.leadingAnchor.constraint(equalTo: view.leadingAnchor).isActive = true
            part.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            repos.topAnchor.constraint(equalTo: view.topAnchor),
            repos.heightAnchor.constraint(equalToConstant: 40),
            list.topAnchor.constraint(equalTo: repos.bottomAnchor),
            list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.view = view
    }

    private func row(_ id: String?) -> PRKey? {
        page.queue.rows.first { PRListController.id($0.id) == id }?.id
    }

    // It only follows the list while it's up.
    func show(_ isUp: Bool) {
        guard isUp != (follow != nil) else { return }
        guard isUp else {
            follow?.cancel()
            follow = nil
            return
        }
        here = page.pr
        refresh()
        if let here { list.scroll(to: PRListController.id(here)) }
        view.window?.makeFirstResponder(list.table)
        let changes = Observations { [page] in page.listSeen }
        follow = Task { [weak self] in
            for await _ in changes { self?.refresh() }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let size = list.contentView.bounds.size
        // Only what's there instead of a list is as high as the view.
        guard size.width != width || size.height != height && QueueRows.isEmpty(page) else {
            return
        }
        (width, height) = (size.width, size.height)
        if follow != nil { refresh() }
    }

    private func refresh() {
        list.show(
            QueueRows.make(page, isWide: true, height: height) {
                QueueRows.wide($0, width: self.width)
            })
        list.select(here.map { [PRListController.id($0)] } ?? [])
    }
}

// The repositories to pick from, with how many each has, and New at the right.
private struct RepoChips: View {
    let page: ReviewPage

    var body: some View {
        let queue = page.list.queue
        HStack(spacing: 4) {
            chip("All", queue.rows.count, isOn: page.repo == nil) { page.repo = nil }
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(queue.repos, id: \.name) { repo in
                        chip(repo.title, repo.count, isOn: page.repo == repo.name) {
                            page.repo = repo.name
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            Button("New") { page.onlyNew.toggle() }
                .buttonStyle(ChipStyle(isOn: page.onlyNew))
                .accessibilityAddTraits(page.onlyNew ? .isSelected : [])
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func chip(
        _ title: String, _ count: Int, isOn: Bool, _ run: @escaping () -> Void
    ) -> some View {
        Button(action: run) {
            HStack(spacing: 6) {
                Text(title)
                Text("\(count)").foregroundStyle(SoftLook.second.color)
            }
            .lineLimit(1)
            .fixedSize()
        }
        .buttonStyle(ChipStyle(isOn: isOn))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
