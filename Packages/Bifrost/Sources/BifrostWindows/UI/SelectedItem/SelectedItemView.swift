// The view of the selected session (docs/behaviour/actions.md, "The Selected Item panel"), in the
// Selected Item panel and in the details of an Overview. The card of the session has what it asks
// or said, and this has the rest. From the top:
// 1. the header, with the name, the state and the context;
// 2. the facts: where it works, on what model and since when, and an error of the actions under
//    them with its close button;
// 3. the list of what runs and what happened, which scrolls;
// 4. the send box.
// In a very low panel all of it scrolls. With no selected row it says "No session selected.", with
// the notice line and the error line at the bottom.
//
// SelectedItemModel gives the content as values (SelectedItemDetails) and runs the actions. No
// SwiftUI control of the view is focusable (the section "The UI" of the architecture design). The
// AppKit send box and the list take the focus.
import AppKit
import BifrostLook
import BifrostSessions
import SwiftUI

// In layout units.
enum DetailsSize {
    static let side = 14.0
    static let sign = 14.0
    // Below this height all of it scrolls.
    static let low = 260.0
}

package struct SelectedItemView: View {
    let model: SelectedItemModel
    // The body keeps these, so the focus and what somebody reads stay while the content changes.
    let sendBox: SendBoxView
    let focus: ListFocusView
    let reader: ListReader

    package var body: some View {
        let style = PanelStyle(
            metrics: model.look.metrics, transparency: model.look.panelTransparency, isSoft: true)
        GeometryReader { viewport in
            // The times are in whole minutes, so looking again every 20 seconds is plenty.
            TimelineView(.periodic(from: .now, by: 20)) { _ in
                content(style, size: viewport.size)
            }
        }
    }

    // The content, which a test measures.
    @ViewBuilder
    func content(_ style: PanelStyle, size: CGSize) -> some View {
        Group {
            switch model.content {
            case .none(let notice, let error):
                ScrollView(.vertical) {
                    NoSelectionView(
                        notice: notice, error: error, style: style, close: model.closeErrors
                    )
                    .frame(minHeight: size.height, alignment: .topLeading)
                }
                .scrollBounceBehavior(.basedOnSize)
            case .details(let details):
                DetailsView(
                    details: details, style: style, size: size, model: model, sendBox: sendBox,
                    focus: focus, reader: reader)
            }
        }
        .font(style.font(.name))
        .tracking(Look.Role.name.tracking)
        .foregroundStyle(SoftLook.text.color)
        // The page beside the list, as in the PR Workspace, and not the black of the frame.
        .background(SoftLook.page.color)
    }
}

private struct DetailsView: View {
    let details: SelectedItemDetails
    let style: PanelStyle
    let size: CGSize
    let model: SelectedItemModel
    let sendBox: SendBoxView
    let focus: ListFocusView
    let reader: ListReader

    private struct Shown: Equatable {
        var session: String
        var list: ActivityPart
        var hasKeys: Bool
    }

    private struct Above: Equatable {
        var session: String
        var height: Double
    }

    private var session: String { details.sessionId }

    var body: some View {
        let list = reader.list(details.activity, of: session)
        let hasKeys = focus.state.hasKeys
        let picked = hasKeys ? list.picked(model.picked(in: session)) : nil
        let lines = ActivityList(list: list, picked: picked, style: style, reader: reader) {
            model.toggle($0, in: session)
        }
        VStack(spacing: 0) {
            if size.height < style.points(DetailsSize.low) {
                scrolling(to: picked) {
                    above
                    lines
                    message
                }
            } else {
                above
                scrolling(to: picked) { lines }
                message
            }
        }
        .background { ListFocusSlot(view: focus) }
        .onChange(
            of: Shown(session: session, list: list, hasKeys: hasKeys), initial: true
        ) { old, new in
            reader.show(new.list, of: new.session)
            focus.keepPick(after: old.list)
        }
    }

    // When an error comes or goes this gets higher or lower, and the lines somebody's reading stay
    // where they are on the screen.
    private var above: some View {
        VStack(spacing: 0) {
            SelectedItemHeader(details: details, style: style, width: size.width, model: model)
            FactsView(facts: details.facts, style: style)
            if let status = details.status, status.kind == .error {
                ErrorPart(text: status.text, style: style, close: model.closeErrors)
            }
        }
        .onGeometryChange(for: Above.self) { [session] in
            Above(session: session, height: $0.size.height)
        } action: { old, new in
            if old.session == new.session { reader.keep(new.height - old.height) }
        }
    }

    private func scrolling(
        to picked: ActivityPart.Line.ID?, @ViewBuilder _ content: () -> some View
    ) -> some View {
        let content = content()
        return ScrollViewReader { scroll in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .coordinateSpace(.named(ListReader.space))
                    .background { ScrolledView { reader.scrolled = $0 } }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Double.self) {
                $0.contentOffset.y + $0.contentInsets.top
            } action: { _, offset in
                reader.offset = offset
            }
            .onHover { reader.isPointed = $0 }
            .onDisappear { (reader.offset, reader.isPointed) = (0, false) }
            .onChange(of: focus.state.moves) {
                if let picked { scroll.scrollTo(picked) }
            }
        }
        // Another session starts at the top of its own.
        .id(session)
        .frame(maxHeight: .infinity)
    }

    private var message: some View {
        MessageView(sessionId: session, box: sendBox, style: style)
    }
}

// MARK: - The facts

// Always in the same place, so you find them without reading.
private struct FactsView: View {
    let facts: Facts
    let style: PanelStyle

    var body: some View {
        if facts != Facts() {
            VStack(alignment: .leading, spacing: 0) {
                if facts.project != nil || facts.branch != nil {
                    HStack(spacing: style.points(14)) {
                        if let project = facts.project {
                            line(project, tip: facts.folder)
                                .foregroundStyle(SoftLook.strong.color)
                                .layoutPriority(1)
                        }
                        if let branch = facts.branch { line(branch, tip: branch) }
                    }
                }
                if !facts.more.isEmpty {
                    let more = facts.more.joined(separator: "  ")
                    line(more, tip: more)
                }
                if let sharing = facts.sharing {
                    line(sharing, tip: sharing).foregroundStyle(Look.needsYou.color)
                }
            }
            .foregroundStyle(SoftLook.second.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, style.points(DetailsSize.side))
            .padding(.top, style.points(9))
            .padding(.bottom, style.points(10))
            .overlay(alignment: .bottom) { HairLine() }
        }
    }

    private func line(_ text: String, tip: String?) -> some View {
        Text(verbatim: text).lineLimit(1)
            .frame(height: style.points(18))
            .background(TipAnchor(text: tip ?? "", side: .top))
    }
}

// MARK: - The error of the actions

private struct ErrorPart: View {
    let text: String
    let style: PanelStyle
    let close: @MainActor () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: style.points(8)) {
            Text(text).font(style.font(.note)).tracking(0)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            IconButton(icon: .x, label: "Close", tip: "Close", style: style, action: close)
                .padding(.vertical, style.points(-4))
        }
        .padding(.leading, style.points(DetailsSize.side))
        .padding(.trailing, style.points(6))
        .padding(.top, style.points(7))
        .padding(.bottom, style.points(8))
        .background(SoftLook.sideBar.color)
        .overlay(alignment: .leading) { Look.failed.color.frame(width: style.points(2)) }
        .overlay(alignment: .bottom) { HairLine() }
    }
}

// An icon of 24 square.
struct IconButton: View {
    let icon: IconName
    let label: String
    let tip: String
    let style: PanelStyle
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) { ButtonIcon(icon: icon, size: style.points(14)) }
            .buttonStyle(
                IconButtonStyle(
                    style: style, colour: SoftLook.second.color,
                    hoverColour: SoftLook.strong.color, fills: true)
            )
            .frame(width: style.points(24), height: style.points(24))
            .focusable(false)
            .background(TipAnchor(text: tip, side: .top))
            .accessibilityLabel(label)
    }
}

// MARK: - No session

// The text at the top, then the notice line and the error line at the bottom. The space between
// them fills the panel, as the scroll view gives the content at least the height of the panel.
private struct NoSelectionView: View {
    let notice: String?
    let error: String?
    let style: PanelStyle
    let close: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(SelectedItemModel.noSelection)
                .font(style.font(.prose)).tracking(0)
                .foregroundStyle(SoftLook.second.color)
                .padding(style.points(DetailsSize.side))
            Spacer(minLength: 0)
            if let notice {
                Text(notice).font(style.font(.note)).tracking(0)
                    .foregroundStyle(SoftLook.second.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, style.points(DetailsSize.side))
                    .padding(.vertical, style.points(8))
                    .overlay(alignment: .top) { HairLine() }
            }
            if let error { ErrorPart(text: error, style: style, close: close) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
