import AppKit
import BifrostLook
import BifrostTestSupport
import Foundation
import Observation
import SwiftUI
import Testing

@testable import BifrostSettings

// The Slack group at the top of Settings > Modules: its line and button for each state of the
// connection, the link each button reaches, the workspace's name on one clean line, and that only
// a build with the module host shows it. Slack's account is a fake set of links, so nothing here
// opens a browser, reaches Slack or touches the keychain. The section shows in a window that's
// never ordered front, and the tests read it through its accessibility elements, which SwiftUI
// only builds while accessibility is on in the environment.

// The module system as the group sees it: whether the build has the host, and Slack's row, with
// each press of a button recorded by its link's name. own is the client ID of the user's app in
// use, every client ID the group hands over is kept in order, and refusal is what the account
// gives back, which leaves own as it was. stuck is a change that doesn't go through with no
// refusal, as when the keychain stops the Disconnect, which leaves own as it was too.
@MainActor
@Observable
private final class FakeSlack {
    static let redirect = "bifrost-dev://slack-auth"
    // Stands in for Bifrost's own client ID, which only the shell knows.
    static let bifrostID = "1111.2222"

    var available = true
    var row = SlackRow.notConnected(problem: nil)
    var pressed: [String] = []
    var own: String?
    var refusal: String?
    var stuck = false
    var disconnecting = false
    var given: [String?] = []

    var links: ModulesLinks {
        ModulesLinks(
            available: { self.available },
            slack: SlackLinks(
                row: { self.row }, connect: { self.pressed.append("connect") },
                cancel: { self.pressed.append("cancel") },
                disconnect: { self.pressed.append("disconnect") },
                isDisconnecting: { self.disconnecting },
                ownClientID: { self.own },
                setOwnClientID: { clientID in
                    self.given.append(clientID)
                    if self.refusal == nil && !self.stuck { self.own = clientID }
                    return self.refusal
                }, isBifrostsApp: { $0 == Self.bifrostID }, redirect: Self.redirect))
    }
}

// One accessibility element under the section.
@MainActor
private struct SlackElement {
    let object: AnyObject
    let role: NSAccessibility.Role?
    let label: String?
    let value: String?

    func shows(_ text: String) -> Bool { label == text || value == text }

    var isEnabled: Bool { object.isAccessibilityEnabled?() ?? false }

    func press() -> Bool { object.accessibilityPerformPress?() ?? false }
}

// The section in a window that's never ordered front.
@MainActor
private final class ShownSlack {
    let window: NSWindow
    let host: NSView

    init(_ model: SettingsModel) {
        UITestApp.prepare()
        let frame = NSRect(x: 0, y: 0, width: 720, height: 600)
        window = NSWindow(
            contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: frame)
        let host = NSHostingView(
            rootView: SettingsPageContent(model: model, page: .modules)
                .environment(\.accessibilityEnabled, true))
        host.frame = frame
        window.contentView?.addSubview(host)
        self.host = host
    }

    var elements: [SlackElement] {
        var found: [SlackElement] = []
        var next: [AnyObject] = [host]
        while let item = next.popLast() {
            let value: Any? = item.accessibilityValue?() ?? nil
            found.append(
                SlackElement(
                    object: item, role: item.accessibilityRole?() ?? nil,
                    label: item.accessibilityLabel?() ?? nil, value: value as? String))
            let children = (item.accessibilityChildren?() ?? nil) ?? []
            next += children.map { $0 as AnyObject }
        }
        return found
    }

    func shows(_ text: String) -> Bool { elements.contains { $0.shows(text) } }

    // The button with the label, not a text that shows the same words.
    func button(_ label: String) -> SlackElement? {
        elements.first { $0.role == .button && $0.label == label }
    }

    // The AppKit text field with the accessibility label.
    func field(_ label: String) -> NSTextField? {
        var next: [NSView] = [host]
        while let view = next.popLast() {
            if let field = view as? NSTextField, field.accessibilityLabel() == label {
                return field
            }
            next += view.subviews
        }
        return nil
    }

    // Types the text into the field, as the field's delegate hears it.
    func type(_ text: String, into field: NSTextField) {
        field.stringValue = text
        field.delegate?.controlTextDidChange?(
            Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    // Presses Enter in the field, as its field editor hands the command on.
    func enter(in field: NSTextField) {
        _ = field.delegate?.control?(
            field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
    }

    @discardableResult
    func wait(
        sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool
    ) async -> Bool {
        await render(host, sourceLocation: sourceLocation, until: condition)
    }

    func close() { window.close() }
}

@MainActor
@Suite("Settings > Modules > Slack", .serialized, .testTimeLimit, .tags(.window))
struct SlackGroupTests {
    // Each state shows its own line under the heading and its one button, and the button reaches
    // its link. Why the last Connect didn't work shows under Connect Slack, why the last
    // Disconnect didn't go through under Disconnect, and only then.
    @Test func eachRowShowsItsTextsAndButtons() async throws {
        let p = try await SettingsParts()
        let fake = FakeSlack()
        p.model.links = SettingsLinks(modules: fake.links)
        let shown = ShownSlack(p.model)
        defer { shown.close() }
        let connected = "Connected to example-team."
        let lines = [SlackRows.hint, SlackRows.waiting, connected, SlackRows.signedOut]
        let buttons = [SlackRows.connectButton, SlackRows.cancelButton, SlackRows.disconnectButton]
        let cases: [(row: SlackRow, line: String, button: String, link: String)] = [
            (.notConnected(problem: nil), SlackRows.hint, SlackRows.connectButton, "connect"),
            (
                .notConnected(problem: SlackRows.timedOut), SlackRows.hint,
                SlackRows.connectButton, "connect"
            ),
            (.waiting, SlackRows.waiting, SlackRows.cancelButton, "cancel"),
            (
                .connected(workspace: "example-team"), connected, SlackRows.disconnectButton,
                "disconnect"
            ),
            (
                .connected(workspace: "example-team", problem: SlackRows.disconnectFailed),
                connected, SlackRows.disconnectButton, "disconnect"
            ),
            (.signedOut, SlackRows.signedOut, SlackRows.connectButton, "connect"),
        ]
        for (index, item) in cases.enumerated() {
            fake.row = item.row
            let problems = [SlackRows.timedOut, SlackRows.disconnectFailed]
            await shown.wait {
                shown.shows(item.line) && shown.button(item.button) != nil
                    && problems.allSatisfy { shown.shows($0) == (item.row.problem == $0) }
            }
            #expect(shown.shows("Slack"), "row \(index)")
            for line in lines where line != item.line {
                #expect(!shown.shows(line), "row \(index): \(line)")
            }
            for button in buttons where button != item.button {
                #expect(shown.button(button) == nil, "row \(index): \(button)")
            }
            fake.pressed = []
            expectEqual(shown.button(item.button)?.press(), true, "row \(index)")
            expectEqual(fake.pressed, [item.link], "row \(index)")
        }
    }

    // A Disconnect can wait on Slack for a while, and the buttons that connect, disconnect or
    // change the app are off until it's done.
    @Test func theButtonsAreOffWhileADisconnectRuns() async throws {
        let p = try await SettingsParts()
        let fake = FakeSlack()
        fake.row = .connected(workspace: "example-team")
        p.model.links = SettingsLinks(modules: fake.links)
        let shown = ShownSlack(p.model)
        defer { shown.close() }
        await shown.wait { shown.button(SlackRows.ownApp) != nil }
        expectEqual(shown.button(SlackRows.ownApp)?.press(), true)
        let buttons = [SlackRows.disconnectButton, SlackRows.useThisAppButton]
        await shown.wait { buttons.allSatisfy { shown.button($0)?.isEnabled == true } }
        fake.disconnecting = true
        await shown.wait { buttons.allSatisfy { shown.button($0)?.isEnabled == false } }
        fake.disconnecting = false
        await shown.wait { buttons.allSatisfy { shown.button($0)?.isEnabled == true } }
    }

    // Only a build with the module host shows the group, and the search finds it by its heading
    // there. The links' default is no account, which reads as not connected.
    @Test func theGroupShowsOnlyWithTheHost() async throws {
        expectEqual(ModulesLinks.none.slack.row(), .notConnected(problem: nil))
        let p = try await SettingsParts()
        let fake = FakeSlack()
        fake.available = false
        p.model.links = SettingsLinks(modules: fake.links)
        let shown = ShownSlack(p.model)
        defer { shown.close() }
        shown.host.layoutSubtreeIfNeeded()
        for text in ["Slack", SlackRows.hint, SlackRows.connectButton] {
            #expect(!shown.shows(text), "\(text)")
        }
        func isFound() -> Bool {
            p.model.navigator.search("slack")
            return p.model.navigator.results?.contains { $0.target?.row == .modules(.slack) }
                == true
        }
        #expect(!isFound())

        fake.available = true
        await shown.wait { shown.button(SlackRows.connectButton) != nil }
        #expect(shown.shows("Slack") && shown.shows(SlackRows.hint))
        #expect(isFound())
    }

    // Use your own Slack app sits under its arrow at the foot of the group. Open, it has the hint
    // with this build's redirect URL, the Client ID field with the ID in use, and Use this app,
    // with Use Bifrost's app only while the user's app is in use, which the line under the first
    // says too, open or closed. The line that changing the app disconnects Slack shows only while
    // it's connected. With no account there's no redirect and no own app.
    @Test func theOwnAppOpensWithItsHintFieldAndButtons() async throws {
        let hint =
            "For a Slack app you've made for your workspace, with PKCE and token "
            + "rotation on and bifrost-dev://slack-auth as a redirect URL. Bifrost then reads at "
            + "your app's own limits."
        expectEqual(SlackRows.ownAppHint(redirect: FakeSlack.redirect), hint)
        #expect(ModulesLinks.none.slack.redirect == nil)
        let p = try await SettingsParts()
        let fake = FakeSlack()
        p.model.links = SettingsLinks(modules: fake.links)
        let shown = ShownSlack(p.model)
        defer { shown.close() }
        let open = "Use your own Slack app"
        let (use, back) = ("Use this app", "Use Bifrost's app")
        let (using, changing) = (
            "Using your own Slack app.",
            "Changing the app disconnects Slack, so you'll connect again afterwards."
        )
        await shown.wait { shown.button(open) != nil }
        for text in [hint, using, changing] { #expect(!shown.shows(text), "\(text)") }
        #expect(shown.button(use) == nil && shown.field("Client ID") == nil)

        expectEqual(shown.button(open)?.press(), true)
        await shown.wait { shown.shows(hint) && shown.button(use) != nil }
        expectEqual(shown.field("Client ID")?.stringValue, "")
        #expect(shown.button(back) == nil)
        #expect(!shown.shows(changing) && !shown.shows(using))
        fake.row = .connected(workspace: "example-team")
        await shown.wait { shown.shows(changing) }
        fake.own = "1234.5678"
        await shown.wait { shown.shows(using) && shown.button(back) != nil }
        expectEqual(shown.field("Client ID")?.stringValue, "1234.5678")
        fake.row = .waiting
        await shown.wait { !shown.shows(changing) }

        expectEqual(shown.button(open)?.press(), true)
        await shown.wait { !shown.shows(hint) }
        #expect(shown.shows(using))
        #expect(shown.button(use) == nil && shown.button(back) == nil)
        #expect(fake.given.isEmpty && fake.pressed.isEmpty)

        let none = FakeSlack()
        var links = none.links
        links.slack.redirect = nil
        p.model.links = SettingsLinks(modules: links)
        await shown.wait { shown.button(open) == nil }
        #expect(shown.button(SlackRows.connectButton) != nil)
    }

    // Use this app hands the account the trimmed client ID, and a refusal shows under the
    // buttons until the field changes. An ID that's taken is the one the field then shows, Enter
    // in the field does the same as the button, and Use Bifrost's app hands over nil.
    @Test func useThisAppSaysWhyAClientIDWasRefused() async throws {
        let p = try await SettingsParts()
        let fake = FakeSlack()
        p.model.links = SettingsLinks(modules: fake.links)
        let shown = ShownSlack(p.model)
        defer { shown.close() }
        let refusal =
            "That isn't a Slack client ID, which is two numbers with a dot between them."
        expectEqual(SlackRows.notAClientID, refusal)
        await shown.wait { shown.button(SlackRows.ownApp) != nil }
        expectEqual(shown.button(SlackRows.ownApp)?.press(), true)
        await shown.wait { shown.field(SlackRows.clientIDLabel) != nil }
        let field = try #require(shown.field(SlackRows.clientIDLabel))

        fake.refusal = refusal
        shown.type("  12 34 ", into: field)
        expectEqual(shown.button(SlackRows.useThisAppButton)?.press(), true)
        await shown.wait { shown.shows(refusal) }
        expectEqual(fake.given, ["12 34"])
        #expect(fake.own == nil)
        expectEqual(field.stringValue, "  12 34 ")
        shown.type(" 1234.5678", into: field)
        await shown.wait { !shown.shows(refusal) }

        fake.refusal = nil
        shown.enter(in: field)
        await shown.wait { shown.shows(SlackRows.usingOwnApp) }
        expectEqual(fake.given, ["12 34", "1234.5678"])
        await shown.wait { field.stringValue == "1234.5678" }
        #expect(!shown.shows(refusal))

        expectEqual(shown.button(SlackRows.useBifrostsAppButton)?.press(), true)
        await shown.wait { !shown.shows(SlackRows.usingOwnApp) }
        expectEqual(fake.given, ["12 34", "1234.5678", nil])
        await shown.wait { field.stringValue.isEmpty }
        #expect(shown.button(SlackRows.useBifrostsAppButton) == nil)
        #expect(fake.pressed.isEmpty)
    }

    // A change of app that doesn't go through, as when the keychain stops the Disconnect, keeps
    // the client ID the user typed, for either button, so they can try again without typing it
    // twice. Once the app is in use the field shows it as usual.
    @Test func aChangeThatDoesntGoThroughKeepsTheTypedID() async throws {
        let p = try await SettingsParts()
        let fake = FakeSlack()
        p.model.links = SettingsLinks(modules: fake.links)
        let section = ModulesSection(model: p.model)
        fake.stuck = true
        p.model.modules.ownClientIDDraft = " 1234.5678 "
        await section.useOwnApp()
        expectEqual(fake.given, ["1234.5678"])
        #expect(fake.own == nil)
        expectEqual(p.model.modules.ownClientIDDraft, " 1234.5678 ")
        #expect(p.model.modules.ownAppRefusal == nil)
        fake.stuck = false
        await section.useOwnApp()
        expectEqual(fake.own, "1234.5678")
        #expect(p.model.modules.ownClientIDDraft == nil)

        fake.stuck = true
        p.model.modules.ownClientIDDraft = "4321.8765"
        await section.useBifrostsApp()
        expectEqual(fake.given, ["1234.5678", "1234.5678", nil])
        expectEqual(fake.own, "1234.5678")
        expectEqual(p.model.modules.ownClientIDDraft, "4321.8765")
        fake.stuck = false
        await section.useBifrostsApp()
        #expect(fake.own == nil)
        #expect(p.model.modules.ownClientIDDraft == nil)
    }

    // An ID that was typed and never used would look like the one in use at the next open.
    @Test func closingSettingsForgetsATypedID() async throws {
        let p = try await SettingsParts()
        p.model.links = SettingsLinks(modules: FakeSlack().links)
        p.model.modules.ownClientIDDraft = "1234"
        await ModulesSection(model: p.model).useOwnApp()
        p.model.windowClosed()
        #expect(p.model.modules.ownClientIDDraft == nil)
        #expect(p.model.modules.ownAppRefusal == nil)
    }

    // Bifrost's own client ID typed into the field is Bifrost's app, so Use this app goes as Use
    // Bifrost's app does: the account hears nil, the field empties once Bifrost's app is in use
    // and nothing's refused, while a change that doesn't go through keeps what was typed.
    @Test func bifrostsOwnClientIDGoesAsBifrostsApp() async throws {
        let p = try await SettingsParts()
        let fake = FakeSlack()
        fake.own = "1234.5678"
        p.model.links = SettingsLinks(modules: fake.links)
        let section = ModulesSection(model: p.model)
        fake.stuck = true
        p.model.modules.ownClientIDDraft = " \(FakeSlack.bifrostID) "
        await section.useOwnApp()
        expectEqual(fake.given, [nil])
        expectEqual(fake.own, "1234.5678")
        expectEqual(p.model.modules.ownClientIDDraft, " \(FakeSlack.bifrostID) ")

        fake.stuck = false
        await section.useOwnApp()
        expectEqual(fake.given, [nil, nil])
        #expect(fake.own == nil)
        #expect(p.model.modules.ownClientIDDraft == nil)
        #expect(p.model.modules.ownAppRefusal == nil)
    }

    // A workspace's name comes from Slack and from slack.json, so a character that could change
    // how the line reads is dropped, and the line stays one line high, however long the name is
    // or whatever breaks it, with combining marks clipped to it.
    @Test func aWorkspaceNameIsCleanedAndOnOneLine() async throws {
        let dirty = "\u{202E}example\u{200B}-team\n\u{2066}"
        expectEqual(SlackRows.connected(dirty), "Connected to example-team.")
        // Characters that show nothing go too, and a name with nothing left says Slack.
        expectEqual(
            SlackRows.connected("example\u{00AD}-team\u{2060}"), "Connected to example-team.")
        let blanks = ["", "  ", "\u{2060}\u{00AD}\u{3164}\u{FFA0}\u{2028}\u{2029}", " \u{2064} "]
        for blank in blanks {
            expectEqual(
                SlackRows.connected(blank), SlackRows.connectedToSlack,
                "\(blank.unicodeScalars.map(\.value))")
        }
        // A long name is cut to 64 characters before it's ever laid out.
        let cut = String(repeating: "x", count: 64)
        expectEqual(SlackRows.connected(String(repeating: "x", count: 100)), "Connected to \(cut).")
        // The cut counts scalars, so a letter piled with marks can't stay whole however many it
        // has (Task 5 review, Minor 9).
        let piled = SlackRows.connected("a" + String(repeating: "\u{0301}", count: 300))
        expectEqual(piled.unicodeScalars.count, "Connected to .".unicodeScalars.count + 64)

        let p = try await SettingsParts()
        let fake = FakeSlack()
        fake.row = .connected(workspace: dirty)
        p.model.links = SettingsLinks(modules: fake.links)
        let shown = ShownSlack(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows("Connected to example-team.") }

        let style = PanelStyle(
            metrics: CanvasMetrics(interfaceScale: 100),
            transparency: ThemeTokens.defaultTransparency)
        func height(_ workspace: String) throws -> Int {
            let line = SlackLine(row: .connected(workspace: workspace), style: style)
                .font(style.font).frame(width: 300)
            let renderer = ImageRenderer(content: line)
            renderer.scale = 1
            return try #require(renderer.cgImage).height
        }
        let one = try height("example-team")
        let long = String(repeating: "example-team ", count: 40)
        try expectEqual(height(long), one)
        try expectEqual(height("example\u{2028}team\u{2029}two"), one)

        let marks = String(repeating: "a" + String(repeating: "\u{0316}", count: 40), count: 4)
        let loose = try ink(of: Text(verbatim: marks).font(style.font))
        #expect(loose.inside > 0 && loose.below > 0)
        let line = try ink(
            of: SlackLine(row: .connected(workspace: marks), style: style).font(style.font))
        #expect(line.inside > 0)
        expectEqual(line.below, 0)
    }
}

// The pixels with any ink in the view drawn on nothing, and in a clear band under it.
@MainActor
private func ink(of content: some View, band: Int = 80) throws -> (inside: Int, below: Int) {
    let view = VStack(spacing: 0) {
        content
        Color.clear.frame(height: CGFloat(band))
    }
    .frame(width: 300)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 1
    let image = try #require(renderer.cgImage)
    let pixels = Snapshot.pixels(image)
    var inside = 0
    var below = 0
    for y in 0..<image.height {
        for x in 0..<image.width where pixels[(y * image.width + x) * 4 + 3] > 0 {
            if y < image.height - band { inside += 1 } else { below += 1 }
        }
    }
    return (inside, below)
}
