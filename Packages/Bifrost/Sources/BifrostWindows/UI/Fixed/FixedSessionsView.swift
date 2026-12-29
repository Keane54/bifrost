// The Fixed layout's sessions column (mockup C, Square), in SwiftUI in one host that never takes
// the focus: New session at the top, then each group's title and rows in a scroll view, then the
// runner's notice, the list's problem as the Overview words it, the runner's error and the
// Settings button at the bottom. A row has its state dot, the bold name, the line under it and,
// for a session in another terminal, the app as a small tag. The picked row gets the selection
// colour and an accent bar on its left. A click picks the session, and a right-click or a
// Control-click opens its row menu (FixedSessionsHost). Nothing here is focusable.
import AppKit
import BifrostLayout
import BifrostLook
import SwiftUI

package struct FixedSessionsView: View {
    let model: FixedSessionsModel
    // The frames of the lines, for the row menu (FixedSessionsHost).
    let frames = ItemFrames<String>()
    // The coordinate space of the frames: the column.
    nonisolated static let rowSpace = "fixed-sessions"

    package init(model: FixedSessionsModel) {
        self.model = model
    }

    package var body: some View {
        let style = model.style
        VStack(alignment: .leading, spacing: 0) {
            NewSessionButton(model: model, style: style)
                .padding(style.points(8))
            // The times are in whole minutes, so looking again every 20 seconds is plenty.
            TimelineView(.periodic(from: .now, by: 20)) { _ in list(style) }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let notice = model.notice {
                Text(notice)
                    .foregroundStyle(style.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, style.points(10))
                    .padding(.vertical, style.points(8))
                    .overlay(alignment: .top) { EdgeLineView(metrics: style.metrics) }
            }
            if let listError = model.listError {
                ErrorLineView(text: listError, metrics: style.metrics, close: nil)
            }
            if let error = model.error {
                ErrorLineView(text: error, metrics: style.metrics) { model.closeError() }
            }
            SettingsButton(model: model, style: style)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .font(style.font)
        .foregroundStyle(ThemeTokens.text.color)
        .coordinateSpace(.named(Self.rowSpace))
        .focusable(false)
        .focusEffectDisabled()
    }

    @ViewBuilder
    private func list(_ style: PanelStyle) -> some View {
        let groups = model.groups
        if !groups.isEmpty {
            rows(groups, style)
        } else if model.saysNoSessions {
            Text(FixedTexts.noSessions)
                .foregroundStyle(style.dim)
                .padding(.horizontal, style.points(10))
                .padding(.vertical, style.points(8))
        }
    }

    private func rows(_ groups: [FixedSessionGroup], _ style: PanelStyle) -> some View {
        let frames = frames
        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(groups, id: \.group) { group in
                    SessionGroupTitle(group: group, style: style)
                    ForEach(group.items.map { model.line($0) }) { line in
                        SessionLine(line: line, selected: model.isPicked(line), style: style) {
                            if let id = line.sessionId { model.click(id) }
                        }
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named(FixedSessionsView.rowSpace))
                        } action: {
                            frames.items[line.id] = $0
                        }
                        .onAppear { frames.itemAppeared(line.id) }
                        .onDisappear { frames.itemLeft(line.id) }
                    }
                }
            }
        }
        .scrollIndicators(.automatic)
        .focusable(false)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(FixedSessionsView.rowSpace))
        } action: {
            frames.visible = $0
        }
        .onDisappear { frames.listLeft() }
    }
}

// The approved mockup has the titles in capitals with a little letter spacing, so they're drawn
// that way and the texts themselves stay as they are.
struct SessionGroupTitle: View {
    let group: FixedSessionGroup
    let style: PanelStyle

    var body: some View {
        Text(FixedSessionGroups.title(group))
            .font(style.font(11))
            .tracking(style.points(11 * 0.07))
            .textCase(.uppercase)
            .foregroundStyle(style.dim)
            .lineLimit(1)
            .padding(.horizontal, style.points(10))
            .padding(.top, style.points(8))
            .padding(.bottom, style.points(4))
    }
}

// One line: a session's row is a button that picks it, a start is only its look.
struct SessionLine: View {
    let line: FixedSessionLine
    let selected: Bool
    let style: PanelStyle
    var click: () -> Void = {}

    var body: some View {
        if line.sessionId == nil {
            content
        } else {
            Button(action: click) { content }
                .buttonStyle(SessionLineStyle(style: style, selected: selected))
                .focusable(false)
                .focusEffectDisabled()
        }
    }

    private var content: some View {
        HStack(spacing: style.points(8)) {
            Circle().fill(line.dot.color)
                .frame(width: style.points(8), height: style.points(8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: style.points(1)) {
                Text(line.name)
                    .font(style.font(13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(line.subtitle)
                    .font(style.font(11))
                    .foregroundStyle(style.dim)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let app = line.app {
                Text(app)
                    .font(style.font(10))
                    .foregroundStyle(style.dim)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, style.points(4))
                    .overlay {
                        Rectangle().strokeBorder(style.edge, lineWidth: style.points(1))
                            .accessibilityHidden(true)
                    }
            }
        }
        .padding(.horizontal, style.points(10))
        .padding(.vertical, style.points(6))
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// The look of a row: the selection colour and a 2-unit accent bar on the left for the picked row,
// the hover colour under the pointer and the cyan tint during a press.
private struct SessionLineStyle: ButtonStyle {
    let style: PanelStyle
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration, style: style, selected: selected)
    }

    private struct Look: View {
        let configuration: Configuration
        let style: PanelStyle
        let selected: Bool
        @State private var hovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(ThemeTokens.text.color)
                .background(background)
                .overlay(alignment: .leading) {
                    if selected {
                        Rectangle().fill(ThemeTokens.accent.color)
                            .frame(width: style.points(2))
                            .accessibilityHidden(true)
                    }
                }
                .onHover { hovered = $0 }
        }

        private var background: Color {
            if configuration.isPressed { return style.press }
            if selected { return ThemeTokens.select.color }
            return hovered ? ThemeTokens.hover.color : .clear
        }
    }
}

// New session with its plus icon, the width of the column.
private struct NewSessionButton: View {
    let model: FixedSessionsModel
    let style: PanelStyle

    var body: some View {
        Button {
            model.newSession()
        } label: {
            HStack(spacing: style.points(6)) {
                ButtonIcon(icon: .plus, size: style.points(14))
                Text(model.newSessionLabel).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: style.points(28))
        }
        .buttonStyle(FixedTextButtonStyle(style: style))
        .disabled(!model.newSessionEnabled)
        .focusable(false)
        .focusEffectDisabled()
        .background(TipAnchor(text: model.newSessionTip, side: .top))
    }
}

// Settings at the foot of the column, with the side bar's square dot while something needs
// attention.
private struct SettingsButton: View {
    let model: FixedSessionsModel
    let style: PanelStyle

    var body: some View {
        let dot = model.settingsDot
        Button {
            model.openSettings()
        } label: {
            HStack(spacing: style.points(8)) {
                ButtonIcon(icon: PanelKind.settings.icon, size: style.points(14))
                Text(FixedSessionsModel.settingsLabel).lineLimit(1)
                Spacer(minLength: 0)
                if let dot {
                    Rectangle().fill(dot.colour.color)
                        .frame(width: style.points(6), height: style.points(6))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, style.points(10))
            .frame(maxWidth: .infinity)
            .frame(height: style.points(32))
        }
        .buttonStyle(FixedTextButtonStyle(style: style, bordered: false))
        .focusable(false)
        .focusEffectDisabled()
        .background(TipAnchor(text: model.settingsTip, side: .top))
        .accessibilityHint(dot?.text ?? "")
        .overlay(alignment: .top) { EdgeLineView(metrics: style.metrics) }
    }
}

// A text button of the sessions column and the chat header: a 1-unit border in the edge colour,
// the panel colour under the pointer, the cyan tint during a press and 40 % opacity while it's
// off. warn gives Hand over the warning colour, as the Selected Item panel's button has.
struct FixedTextButtonStyle: ButtonStyle {
    let style: PanelStyle
    var warn = false
    var bordered = true

    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration, style: style, warn: warn, bordered: bordered)
    }

    private struct Look: View {
        let configuration: Configuration
        let style: PanelStyle
        let warn: Bool
        let bordered: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .foregroundStyle((warn ? ThemeTokens.ctxMid : ThemeTokens.text).color)
                .background(background)
                .overlay {
                    if bordered {
                        Rectangle().strokeBorder(style.edge, lineWidth: style.points(1))
                            .accessibilityHidden(true)
                    }
                }
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }

        private var background: Color {
            guard enabled else { return .clear }
            if configuration.isPressed { return style.press }
            return hovered ? style.hover : .clear
        }
    }
}

// The host of the column. It never takes the first responder and isn't in the Tab loop of the
// window. A right-click on a row, or a Control-click, opens the row menu at the click point, and
// the host never gives a system menu.
package final class FixedSessionsHost: PassiveHostingView<FixedSessionsView> {
    override package func rightMouseDown(with event: NSEvent) {
        if !showMenu(event) { super.rightMouseDown(with: event) }
    }

    override package func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), showMenu(event) { return }
        super.mouseDown(with: event)
    }

    override package func menu(for event: NSEvent) -> NSMenu? { nil }

    // The session of the row under the event, or nil. A start has no menu.
    package func row(at event: NSEvent) -> String? {
        var point = convert(event.locationInWindow, from: nil)
        if !isFlipped { point.y = bounds.height - point.y }
        return rootView.frames.item(at: point, among: rootView.model.sessionIds)
    }

    @discardableResult
    package func showMenu(_ event: NSEvent) -> Bool {
        guard let window, let sessionId = row(at: event) else { return false }
        let screen = window.convertPoint(toScreen: event.locationInWindow)
        rootView.model.showMenu(sessionId, at: screen, in: window)
        return true
    }
}

extension FixedSessionsView {
    // The column's host for the Fixed view, which sets its frame. Its SwiftUI content doesn't.
    package static func host(_ model: FixedSessionsModel) -> FixedSessionsHost {
        let host = FixedSessionsHost(rootView: FixedSessionsView(model: model))
        host.sizingOptions = []
        host.rootView.frames.host = host
        return host
    }
}
