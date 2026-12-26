// The sheet of Merge, the button for it in the bar, and how the window opens it. All it knows is in
// MergeModel. No key merges: the button has no shortcut, so Return and Cmd+Return do nothing here.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

struct MergeSheet: View {
    let model: MergeModel
    // Of the pull request.
    let title: String?
    let lastPoll: () -> Date?
    let close: () -> Void

    var body: some View {
        SheetFrame(title: model.title, width: SheetLook.narrow) {
            Text(verbatim: "\(model.pr.repo.name) #\(model.pr.number) \(title ?? "")")
                .truncationMode(.tail)
                .help(title ?? "")
        } accessory: {
            EmptyView()
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let status = model.status {
                        Text(status).look(.name, Look.strong)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let facts = model.facts { goes(facts) }
                    if let method = model.messageMethod {
                        VStack(alignment: .leading, spacing: 14) { message }.id(method)
                    }
                }
                .padding(EdgeInsets(top: 14, leading: 20, bottom: 18, trailing: 20))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        } foot: {
            if model.isRunning { Text("Merging\u{2026}") }
            Spacer(minLength: 12)
            Button(model.action == .merge && !model.isRunning ? "Cancel" : "Close", action: close)
                .buttonStyle(SheetButton())
                .keyboardShortcut(.cancelAction)
            if let action = model.action, let button = model.button {
                Button(button) { Task { await model.act(action, click: UserClick()) } }
                    .buttonStyle(SheetButton(main: true))
                    .disabled(!model.canAct)
            }
        }
        // Not a task of the view, as that one's stopped half way when the next change comes.
        .onChange(of: [model.isRunning, model.isInDoubt]) { Task { await model.settled() } }
        .onChange(of: lastPoll()) { Task { await model.polled() } }
    }

    private func goes(_ facts: MergeFacts) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
            GridRow {
                Text("Method").look(.name, Look.second)
                MethodPicker(model: model)
            }
            row("Branch", "\(clean(facts.branch)) at \(facts.fresh.head.short), \(commits(facts))")
            row("Approvals", approvals(facts))
            if facts.open > 0 {
                let open = "\(facts.open)\(facts.hasMoreOpen ? "+" : "") open"
                row("Conversations", open, Look.needsYou)
            }
            if let note = model.note { row("Checks", note) }
        }
    }

    // Each method has boxes of its own, so Cmd+Z never brings back the words of the other one.
    @ViewBuilder private var message: some View {
        if model.isLoadingMessage {
            part("Commit title") { Text("Loading\u{2026}").look(.name, Look.second) }
        }
        if let title = model.commitTitle {
            part("Commit title") {
                CommitField(
                    text: { model.commitTitle ?? "" }, label: "Commit title", isOneLine: true,
                    type: { model.type(title: $0) }, close: close
                )
                .background(WritingLook.box)
                .overlay(alignment: .topLeading) {
                    // Why it can't be merged like that.
                    if title.trimmed().isEmpty {
                        Text("Required").font(WritingLook.code).foregroundStyle(Look.faint.color)
                            .padding(.horizontal, WritingLook.inset.width)
                            .padding(.vertical, WritingLook.inset.height)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        if model.commitBody != nil {
            part("Description") {
                CommitField(
                    text: { model.commitBody ?? "" }, label: "Description", isOneLine: false,
                    type: { model.type(body: $0) }, close: close
                )
                .background(WritingLook.box)
            }
        }
    }

    private func part(
        _ label: String, @ViewBuilder _ content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).look(.name, Look.second)
            content()
        }
        .disabled(model.isRunning)
    }

    private func row(
        _ label: String, _ value: String, _ colour: TokenColour = Look.text
    ) -> some View {
        GridRow {
            Text(label).look(.name, Look.second).fixedSize()
            Text(verbatim: value).look(.name, colour).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func commits(_ facts: MergeFacts) -> String {
        facts.commits == 1 ? "1 commit" : "\(facts.commits) commits"
    }

    private func approvals(_ facts: MergeFacts) -> String {
        facts.approvers.isEmpty ? "None" : MergeNeed.joined(facts.approvers.map(clean))
    }

    private func clean(_ text: String) -> String { withoutHiddenCharacters(text) }
}

// The methods the repository allows. With only one there's nothing to choose.
private struct MethodPicker: View {
    let model: MergeModel

    var body: some View {
        if model.methods.count > 1 {
            HStack(spacing: 0) {
                ForEach(model.methods, id: \.self) { method in
                    if method != model.methods.first {
                        Rectangle().fill(Look.hairline.color).frame(width: 1)
                    }
                    let isOn = model.method == method
                    Button(MergeWords.method(method)) { model.choose(method) }
                        .buttonStyle(TabStyle(isOn: isOn))
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            .frame(height: 24)
            .padding(1)
            .overlay { Rectangle().strokeBorder(Look.controlEdge.color).allowsHitTesting(false) }
            .fixedSize()
            .disabled(model.isRunning)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Method")
        } else {
            Text(model.method.map(MergeWords.method) ?? "").look(.name)
        }
    }
}

// In the bar, at the place of Submit, when merging is what's next. What you've written and not sent
// comes first.
struct MergeBarButton: View {
    let page: ReviewPage

    private static func way(_ page: ReviewPage) -> MergeWay? {
        SubmitButton.words(page) == nil ? page.mergeWay : nil
    }

    static func width(_ page: ReviewPage) -> CGFloat {
        way(page).map { TextWidth.of($0.button, isMedium: true) + 28 } ?? 0
    }

    var body: some View {
        if let way = Self.way(page), let pr = page.pr {
            Button(way.button) {
                switch way {
                case .here: page.mergePR(pr)
                case .onGitHub: page.links.openOnGitHub?(pr)
                }
            }
            // Overview says Merge too, so both look the same. A page over it has its own main one.
            .buttonStyle(LookButtonStyle(style: QueueLook.style, main: !page.isPageOpen))
            .help(way.note ?? "")
        }
    }
}

extension ReviewWindow {
    // Only a click gets here, from Overview, the bar, the menu of a row or the Reviews panel.
    func showMerge(_ pr: PRKey) {
        guard !hasSheet, let flow = page.links.merger?() else { return }
        open(pr)
        page.wantsTable = false
        page.rememberNext()
        let model = MergeModel(
            pr: pr, flow: flow, links: page.links, typed: page.mergeWords[pr] ?? [:],
            keep: { [weak page] in page?.mergeWords[pr] = $0 })
        merge = model
        model.merged = { [weak self, weak model] in
            guard let self else { return }
            page.mergeWords[pr] = nil
            // It can be another pull request by now, with another sheet over it.
            if merge === model { endSheet() }
            if page.pr == pr { page.facts.read() }
        }
        mergeRead = Task { await model.open() }
        put(
            MergeSheet(
                model: model, title: page.row?.title, lastPoll: { [page] in page.list.lastPoll }
            ) { [weak self] in self?.endSheet() })
    }
}
