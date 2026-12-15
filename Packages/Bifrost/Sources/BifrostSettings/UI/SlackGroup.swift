// The Slack group at the top of Settings > Modules (docs/behaviour/settings.md, "Settings >
// Modules"), which only a build with the module host shows: the heading, a line that says where
// Slack stands, and the one button that moves it on. With no connection the line is the hint and
// the button Connect Slack, with why the last Connect didn't work under it. While a sign-in waits
// for the browser the button is Cancel, and once connected the line names the workspace and the
// button is Disconnect, which cancels both of Bifrost's tokens at Slack and deletes them from the
// Mac. When Slack has signed Bifrost out, the line says so in the warning colour and Connect Slack
// comes back. At the foot, Use your own Slack app opens the field for the client ID of an app the
// user made for their workspace (SlackOwnApp), and a line under the first says when that app is
// the one in use. Settings knows nothing of Heimdall's account, so the shell maps it to a SlackRow
// and the links below. The search finds the group by its heading.
import BifrostLook
import SwiftUI

// What the group needs from Slack's account. The shell gives them (ModulesLinks.slack), and none,
// the default, is no account, which only a test that leaves Slack out has.
@MainActor
package struct SlackLinks {
    // Where Slack stands now. It reads observed values, so the group follows each change.
    package var row: @MainActor () -> SlackRow
    // Starts a sign-in in the browser.
    package var connect: @MainActor () -> Void
    // Ends a sign-in that's waiting for the browser.
    package var cancel: @MainActor () -> Void
    // Cancels both of Bifrost's tokens at Slack and deletes them from the Mac.
    package var disconnect: @MainActor () -> Void
    // The client ID of the user's own Slack app while it's the one in use, else nil. It reads an
    // observed value, so the group follows each change.
    package var ownClientID: @MainActor () -> String?
    // Uses the user's own app with this client ID, or Bifrost's app for nil, and disconnects
    // Slack first when that changes the app. It gives why the client ID was refused, or nil.
    package var setOwnClientID: @MainActor (String?) async -> String?
    // Whether a typed client ID is Bifrost's own app, which Use this app takes as Use Bifrost's
    // app rather than as an own app.
    package var isBifrostsApp: @MainActor (String) -> Bool
    // This build's redirect URL, which the own app's hint names. nil with no account, which has
    // no app to change, so the group leaves the own app out.
    package var redirect: String?

    package init(
        row: @escaping @MainActor () -> SlackRow = { .notConnected(problem: nil) },
        connect: @escaping @MainActor () -> Void = {},
        cancel: @escaping @MainActor () -> Void = {},
        disconnect: @escaping @MainActor () -> Void = {},
        ownClientID: @escaping @MainActor () -> String? = { nil },
        setOwnClientID: @escaping @MainActor (String?) async -> String? = { _ in nil },
        isBifrostsApp: @escaping @MainActor (String) -> Bool = { _ in false },
        redirect: String? = nil
    ) {
        self.row = row
        self.connect = connect
        self.cancel = cancel
        self.disconnect = disconnect
        self.ownClientID = ownClientID
        self.setOwnClientID = setOwnClientID
        self.isBifrostsApp = isBifrostsApp
        self.redirect = redirect
    }

    package static let none = SlackLinks()
}

// The group in the look of the Installed modules row under it: the heading in the strong text
// colour, the line under it, the button, then the edge line along its foot.
struct SlackGroup: View {
    let section: ModulesSection
    let style: PanelStyle

    var body: some View {
        let label = ModulesRow.slack.rawValue
        if section.model.isShown(.modules(.slack)) {
            let links = section.links.slack
            let row = links.row()
            VStack(alignment: .leading, spacing: 0) {
                Text(label)
                    .foregroundStyle(ThemeTokens.textStrong.color)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, style.points(12))
                    .frame(minHeight: style.points(28))
                SlackLine(row: row, style: style)
                    .padding(.horizontal, style.points(12))
                    .padding(.bottom, style.points(4))
                if links.ownClientID() != nil {
                    Text(SlackRows.usingOwnApp)
                        .foregroundStyle(style.dim)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, style.points(12))
                        .padding(.bottom, style.points(4))
                }
                button(row, links)
                if let problem = row.problem {
                    ClippedErrorLine(text: problem, metrics: style.metrics, close: nil)
                        .padding(.horizontal, style.points(8))
                        .padding(.bottom, style.points(8))
                }
                if let redirect = links.redirect {
                    SlackOwnApp(section: section, redirect: redirect, row: row, style: style)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                Rectangle().fill(style.edge).frame(height: style.points(1))
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .contain)
            .preference(key: SettingRowLabels.self, value: [label])
        }
    }

    private func button(_ row: SlackRow, _ links: SlackLinks) -> some View {
        Group {
            switch row {
            case .notConnected, .signedOut:
                Button(SlackRows.connectButton) { links.connect() }
            case .waiting:
                Button(SlackRows.cancelButton) { links.cancel() }
            case .connected:
                Button(SlackRows.disconnectButton) { links.disconnect() }
            }
        }
        .buttonStyle(DialogButtonStyle(style: style))
        .fixedSize()
        .padding(.horizontal, style.points(12))
        .padding(.top, style.points(4))
        .padding(.bottom, style.points(row.problem == nil ? 8 : 6))
    }
}

// The user's own Slack app, under an arrow at the foot of the group: Use your own Slack app opens
// the hint, which names this build's redirect URL, the Client ID field with the ID in use, Use
// this app and, while the user's app is the one in use, Use Bifrost's app. While Slack is
// connected a line says that changing the app disconnects it, and an ID Bifrost can't take says
// why under the buttons until the field changes. A change can wait on Slack, as it disconnects
// first, so the field and the buttons are off until it's done. The section's state keeps the
// arrow, the typed text and the refusal, so they stay when SwiftUI makes the view again.
struct SlackOwnApp: View {
    let section: ModulesSection
    let redirect: String
    let row: SlackRow
    let style: PanelStyle

    var body: some View {
        let (section, state) = (section, section.state)
        let own = section.links.slack.ownClientID()
        VStack(alignment: .leading, spacing: 0) {
            Button {
                state.ownAppOpen.toggle()
            } label: {
                HStack(spacing: style.points(4)) {
                    ButtonIcon(icon: .chevronRight, size: style.points(12))
                        .rotationEffect(.degrees(state.ownAppOpen ? 90 : 0))
                        .frame(width: style.points(16), height: style.points(16))
                    Text(SlackRows.ownApp)
                }
                .padding(.trailing, style.points(4))
            }
            .buttonStyle(IconButtonStyle(style: style))
            .focusable(false)
            .accessibilityLabel(SlackRows.ownApp)
            .padding(.horizontal, style.points(8))
            .padding(.bottom, style.points(8))
            if state.ownAppOpen {
                details(own, section: section, state: state)
            }
        }
    }

    @ViewBuilder
    private func details(
        _ own: String?, section: ModulesSection, state: ModulesSectionState
    ) -> some View {
        VStack(alignment: .leading, spacing: style.points(6)) {
            Text(SlackRows.ownAppHint(redirect: redirect))
                .foregroundStyle(style.dim)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: style.points(8)) {
                Text(SlackRows.clientIDLabel)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityHidden(true)
                SettingsTextField(
                    text: { state.ownClientIDDraft ?? section.links.slack.ownClientID() ?? "" },
                    label: SlackRows.clientIDLabel,
                    enabled: !state.changingApp, font: style.nsFont,
                    onChange: { text in
                        state.ownClientIDDraft = text
                        state.ownAppRefusal = nil
                    },
                    onEnter: { Task { await section.useOwnApp() } }
                )
                .fieldLook(style, width: 240)
            }
            HStack(spacing: style.points(8)) {
                Button(SlackRows.useThisAppButton) { Task { await section.useOwnApp() } }
                if own != nil {
                    Button(SlackRows.useBifrostsAppButton) {
                        Task { await section.useBifrostsApp() }
                    }
                }
            }
            .buttonStyle(DialogButtonStyle(style: style))
            .fixedSize()
            .disabled(state.changingApp)
            if case .connected = row {
                Text(SlackRows.changingAppDisconnects)
                    .foregroundStyle(style.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, style.points(12))
        .padding(.bottom, style.points(8))
        if let refusal = state.ownAppRefusal {
            ErrorLineView(text: refusal, metrics: style.metrics, close: nil)
                .padding(.horizontal, style.points(8))
                .padding(.bottom, style.points(8))
        }
    }
}

// The line under the heading. A workspace's name is the only part that isn't Bifrost's own, so
// its line stays on one line and is clipped to it, as a module's name is on its row, and
// combining marks in it can't paint over the button.
struct SlackLine: View {
    let row: SlackRow
    let style: PanelStyle

    var body: some View {
        switch row {
        case .notConnected:
            wrapping(SlackRows.hint, colour: style.dim)
        case .waiting:
            wrapping(SlackRows.waiting, colour: style.dim)
        case .connected(let workspace, _):
            Text(SlackRows.connected(workspace))
                .foregroundStyle(style.dim)
                .lineLimit(1)
                .clipped()
                .frame(maxWidth: .infinity, alignment: .leading)
        case .signedOut:
            wrapping(SlackRows.signedOut, colour: ThemeTokens.boxYellow.color)
        }
    }

    private func wrapping(_ text: String, colour: Color) -> some View {
        Text(text)
            .foregroundStyle(colour)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
