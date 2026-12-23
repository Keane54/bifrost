import BifrostLook
import BifrostSessions
import SwiftUI

// One permission as the approval lists it: Bifrost's title for it, the author's reason in quotes,
// as that part is the module's own words, whether it's marked New or Optional, and Bifrost's own
// note under it, if it has one (ApprovalView.note). An optional one has a switch, which can't be
// used while canSwitch is false, as llm-jobs-auto's can't with llm-jobs off.
struct ApprovalRow: Equatable {
    struct Switch: Equatable {
        let permission: ModulePermission
        let on: Bool
        var canSwitch = true
    }

    let title: String
    let reason: String
    let new: Bool
    var optional = false
    var note: String? = nil
    var toggle: Switch? = nil
}

// An approval in Heimdall's panel: the heading with the module's tier, its id and folder, an intro
// picked by why it shows, the permissions and the never list, which scroll, and the two buttons
// at the bottom, named for what's asked: Don't allow and Allow, Don't install and Install, Not now
// and Update, or Not now and Allow for what a module's start asks. The strong one isn't the
// default button, so Return allows, installs and updates nothing.
@MainActor
struct ApprovalView: View {
    // The texts the user approved with the mockup on 2026-12-01, and the install and update ones
    // with the mockup on 2026-12-07.
    static let allow = "Allow"
    static let dontAllow = "Don't allow"
    static let install = "Install"
    static let dontInstall = "Don't install"
    static let update = "Update"
    static let notNow = "Not now"
    static let noNotes = "This release has no notes."
    static let nothingNew = "It asks for nothing new."
    static let loadIntro =
        "It asks for these permissions. You can remove any of them later in Settings > Modules."
    static let newMark = "New"
    // On a permission the module says it works without.
    static let optionalMark = "Optional"
    static let neverHeading = "What a module can never do"
    static let never = [
        "Access secrets: tokens, logins, keys, .env files, session transcripts, terminal output "
            + "or the clipboard.",
        "Access the network or local files directly.",
        "Start, read, type into or change a session.",
        "Change Bifrost's settings, skills, hooks or repo trust.",
        "Give itself additional permissions.",
    ]
    static let switchedOnIntro =
        "You turned the marked permission back on in Settings, so it needs your Allow again."

    // What a module's start asks opens with why Bifrost asks by itself, then says it's running
    // without them, and that Not now lasts. It lists only what's unanswered, so that's what makes
    // it one permission or several.
    private static func startIntro(_ approval: ApprovalRequest, why: String) -> String {
        approval.new.count == 1
            ? "\(why) It runs without it until you allow it, and Not now leaves it off. You can "
                + "change it later in Settings > Modules."
            : "\(why) It runs without these until you allow them, and Not now leaves them off. "
                + "You can change any of them later in Settings > Modules."
    }

    // The line under llm-jobs' reason, with the model's name as the New session dialog gives it.
    static func jobTerms(_ terms: JobTerms) -> String {
        let jobs = terms.cap == 1 ? "job" : "jobs"
        let model =
            terms.model == .standard
            ? "the default model"
            : NewSessionRules.modelChoices.first { $0.value == terms.model }?.label
                ?? terms.model.rawValue
        return "Up to \(terms.cap) \(jobs) a day, with \(model)."
    }

    // The heading asks what the buttons answer: an install names the module, and an update the
    // version it'd put in. An update names the module as the user installed it, since a release
    // can rename it to something they've never seen.
    static func heading(_ approval: ApprovalRequest) -> String {
        switch approval.kind {
        case .load, .reload, .switchedOn, .newPermissions, .askAgain: "Allow \(approval.name)?"
        case .install: "Install \(approval.name)?"
        case .update: "Update \(approval.fromName ?? approval.name) to \(approval.version ?? "")?"
        }
    }

    // The line under an update's heading when the release renames the module, which gives the
    // new name, or nil when it keeps the one it was installed as. The user approved the text on
    // 2026-12-16.
    static func renamed(_ approval: ApprovalRequest) -> String? {
        guard approval.kind == .update, let from = approval.fromName, from != approval.name
        else { return nil }
        return "This version renames it to \(approval.name)."
    }

    // The two buttons, the one that says no first.
    static func buttons(_ kind: ApprovalRequest.Kind) -> (no: String, yes: String) {
        switch kind {
        case .load, .reload, .switchedOn: (dontAllow, allow)
        case .install: (dontInstall, install)
        case .update: (notNow, update)
        case .newPermissions, .askAgain: (notNow, allow)
        }
    }

    // The line a Reload opens with, which an update that asks for more shows under its notes.
    static func more(_ name: String) -> String {
        "\(name) now asks for more. The new permissions are marked."
    }

    // An install's intro names the source as the panel shows it, which is the request's own
    // source when none is given.
    static func intro(_ approval: ApprovalRequest, source: String? = nil) -> String {
        let version = approval.version ?? ""
        let from = "Version \(version) from \(source ?? approval.source)."
        switch approval.kind {
        case .load: return loadIntro
        case .reload: return more(approval.name)
        case .switchedOn: return switchedOnIntro
        case .newPermissions:
            return startIntro(
                approval,
                why: "This version of Bifrost can give \(approval.name) something it asked for "
                    + "before.")
        case .askAgain:
            return startIntro(
                approval, why: "Bifrost has no saved answer for what \(approval.name) may do.")
        case .install:
            if approval.permissions.isEmpty { return "\(from) It asks for no permissions." }
            return "\(from) It asks for these permissions, and you can remove any of them later "
                + "in Settings > Modules."
        case .update:
            return "You're on \(approval.fromVersion ?? ""). Here's what the release says is new:"
        }
    }

    // Every permission the manifest asks for, in its order. A Reload, an update and a switch
    // turned back on mark the ones the user hasn't answered and put them first, while a Load and
    // an install mark nothing, as it's all new. A start that asks lists only what it asks, with
    // nothing to mark. off is the switches the user has off in the panel, or nil for the ones that
    // start off.
    static func rows(_ approval: ApprovalRequest, off: Set<ModulePermission>? = nil)
        -> [ApprovalRow]
    {
        let marks =
            switch approval.kind {
            case .load, .install, .newPermissions, .askAgain: false
            case .reload, .switchedOn, .update: true
            }
        let shownOff = approval.shownOff(off ?? approval.refused)
        let asks = approval.permissions.filter {
            !approval.kind.isAtStart || approval.new.contains($0.permission)
        }
        let rows = asks.map { asked in
            let permission = asked.permission
            let toggle = ApprovalRow.Switch(
                permission: permission, on: !shownOff.contains(permission),
                canSwitch: permission != .jobsAuto || !shownOff.contains(.jobs))
            return ApprovalRow(
                title: permission.title, reason: "\"\(asked.reason)\"",
                new: marks && approval.new.contains(permission), optional: asked.optional,
                note: note(asked, in: approval),
                toggle: approval.switches.contains(permission) ? toggle : nil)
        }
        return rows.filter(\.new) + rows.filter { !$0.new }
    }

    // Bifrost's own line under a permission's reason: the cap and model llm-jobs' jobs would run
    // with, what comes after an Allow of slack-read, and which links open-links opens without
    // asking.
    static func note(_ asked: PermissionRequest, in approval: ApprovalRequest) -> String? {
        switch asked.permission {
        case .jobs: approval.jobs.map(jobTerms)
        case .slackRead: approval.slackConnected.map(PermissionNotes.slack(connected:))
        case .openLinks: PermissionNotes.links(asked.hosts)
        case .notify, .readSessions, .readUsage, .readServiceStatus, .jobsAuto, .discuss: nil
        }
    }

    // The permissions the panel lists, with the never list under them: all of them, except that
    // an update asking for nothing new lists none and says so instead.
    static func listed(_ approval: ApprovalRequest, off: Set<ModulePermission>? = nil)
        -> [ApprovalRow]
    {
        let rows = rows(approval, off: off)
        guard approval.kind == .update else { return rows }
        return rows.contains(where: \.new) ? rows : []
    }

    // The release's notes as an update shows them, or nil for a release with none, which says so
    // in place of the box.
    static func notes(_ approval: ApprovalRequest) -> String? {
        guard let notes = approval.notes, !notes.allSatisfy(\.isWhitespace) else { return nil }
        return notes
    }

    let panels: HeimdallPanels
    let item: DeskItem.ID
    let approval: ApprovalRequest
    let style: PanelStyle

    var body: some View {
        let panels = self.panels
        let item = self.item
        let buttons = Self.buttons(approval.kind)
        VStack(spacing: 0) {
            ScrollView {
                ApprovalDetails(
                    approval: approval, source: panels.shown(folder: approval.source),
                    style: style, off: panels.switchedOff(item: item),
                    set: { panels.setPermission($0, on: $1, item: item) }
                )
                .padding(style.points(12))
            }
            HeimdallFooter(style: style) {
                Button(buttons.no) { panels.answer(false, item: item) }
                    .buttonStyle(DialogButtonStyle(style: style))
                Button(buttons.yes) { panels.answer(true, item: item) }
                    .buttonStyle(DialogButtonStyle(style: style, strong: true))
            }
        }
    }
}

// Everything in an approval above its buttons. An update that renames the module says so before
// its intro, in a line clipped like every other that holds a module's name, and shows the
// release's notes under its intro, then whether it asks for more. The permissions and the never
// list show whenever there's a permission to list, so an install asking for none, or an update
// asking for nothing new, has neither.
@MainActor
struct ApprovalDetails: View {
    let approval: ApprovalRequest
    // Where the module came from, as the panel shows it.
    let source: String
    let style: PanelStyle
    // The optional permissions whose switches are off, and what a press of one does.
    var off: Set<ModulePermission>? = nil
    var set: @MainActor (ModulePermission, Bool) -> Void = { _, _ in }

    var body: some View {
        let rows = ApprovalView.listed(approval, off: off)
        VStack(alignment: .leading, spacing: style.points(10)) {
            HeimdallHeading(
                text: ApprovalView.heading(approval), module: approval.module, source: source,
                style: style
            ) {
                TierBadge(text: approval.tier.badge, style: style)
            }
            if let renamed = ApprovalView.renamed(approval) {
                ModuleLine(text: renamed)
            }
            ApprovalIntro(approval: approval, source: source)
            if approval.kind == .update {
                if let notes = ApprovalView.notes(approval) {
                    ReleaseNotesBox(notes: notes, style: style)
                } else {
                    Text(verbatim: ApprovalView.noNotes)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ModuleLine(
                    text: rows.isEmpty ? ApprovalView.nothingNew : ApprovalView.more(approval.name))
            }
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        PermissionLine(row: row, style: style, set: set)
                    }
                }
                .overlay(alignment: .bottom) { EdgeLineView(metrics: style.metrics) }
                VStack(alignment: .leading, spacing: style.points(4)) {
                    Text(verbatim: ApprovalView.neverHeading)
                        .foregroundStyle(ThemeTokens.textStrong.color)
                    ForEach(ApprovalView.never, id: \.self) { line in
                        HStack(alignment: .top, spacing: style.points(8)) {
                            ButtonIcon(icon: .x, size: style.points(10))
                                .foregroundStyle(style.dim)
                                .padding(.top, style.points(3))
                            Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// The intro, picked by why the approval shows. A Reload's holds the module's name and an
// install's names the source as the heading shows it.
struct ApprovalIntro: View {
    let approval: ApprovalRequest
    var source: String? = nil

    var body: some View {
        ModuleLine(text: ApprovalView.intro(approval, source: source))
    }
}

// A line of the panel's own that holds something a module wrote, such as its name, so it's
// clipped to its frame like every other text a module wrote and can't paint over the permissions.
struct ModuleLine: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .fixedSize(horizontal: false, vertical: true)
            .clipped()
    }
}

// A release's notes, the author's own words, as plain text in a box of fixed height that scrolls.
// Text(verbatim:) shows a markdown link as the characters it's written with, never as a link, and
// the box clips what it holds, as combining marks pass cleanText and would otherwise paint over
// the lines around it.
struct ReleaseNotesBox: View {
    static let height = 76.0

    let notes: String
    let style: PanelStyle

    var body: some View {
        ScrollView { ReleaseNotesText(notes: notes, style: style) }
            .modifier(ReleaseNotesFrame(style: style))
    }
}

// The notes inside the box, with its padding.
struct ReleaseNotesText: View {
    let notes: String
    let style: PanelStyle

    var body: some View {
        Text(verbatim: notes)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, style.points(8))
            .padding(.vertical, style.points(6))
    }
}

// The box itself: its fixed height, the clip, the background colour and the edge.
struct ReleaseNotesFrame: ViewModifier {
    let style: PanelStyle

    func body(content: Content) -> some View {
        content
            .frame(height: style.points(ReleaseNotesBox.height))
            .clipped()
            .background(ThemeTokens.bg.color)
            .overlay {
                Rectangle().strokeBorder(style.edge, lineWidth: style.points(1))
                    .accessibilityHidden(true)
            }
    }
}

// A permission: its title in the strong colour, with the New mark at the right when it has one,
// and the author's reason under it, dim, with an edge line above, then Bifrost's note in the
// normal colour, as that line is Bifrost's own. The reason is the module's own text, so it's
// clipped to its frame and can't paint over the next permission. An optional one ends its first
// line with the same check box its row in Settings has, which the keyboard reaches too.
struct PermissionLine: View {
    let row: ApprovalRow
    let style: PanelStyle
    var set: @MainActor (ModulePermission, Bool) -> Void = { _, _ in }

    var body: some View {
        let set = self.set
        VStack(alignment: .leading, spacing: style.points(2)) {
            HStack(alignment: .top, spacing: style.points(8)) {
                Text(verbatim: row.title)
                    .foregroundStyle(ThemeTokens.textStrong.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if row.optional { TierBadge(text: ApprovalView.optionalMark, style: style) }
                if row.new { NewMark(style: style) }
                if let toggle = row.toggle {
                    Toggle(
                        isOn: Binding(
                            get: { toggle.on }, set: { on in set(toggle.permission, on) })
                    ) {
                        Text(verbatim: toggle.on ? "On" : "Off")
                    }
                    .toggleStyle(BifrostCheckboxStyle(metrics: style.metrics, keyboardFocus: true))
                    .fixedSize()
                    .disabled(!toggle.canSwitch)
                    .accessibilityLabel(row.title)
                }
            }
            Text(verbatim: row.reason)
                .foregroundStyle(style.dim)
                .fixedSize(horizontal: false, vertical: true)
                .clipped()
            if let note = row.note {
                Text(verbatim: note).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, style.points(6))
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { EdgeLineView(metrics: style.metrics) }
    }
}

// The tier as a small badge, the way the title bar shows its badges.
private struct TierBadge: View {
    let text: String
    let style: PanelStyle

    var body: some View {
        Text(verbatim: text)
            .font(style.font(10))
            .foregroundStyle(ThemeTokens.text.color)
            .padding(.horizontal, style.points(5))
            .padding(.vertical, style.points(1))
            .background(
                ThemeTokens.hover.color, in: RoundedRectangle(cornerRadius: style.points(3)))
            .fixedSize()
    }
}

// The New mark in Heimdall's purple, so it reads as Heimdall's and never the module's.
private struct NewMark: View {
    let style: PanelStyle

    var body: some View {
        Text(verbatim: ApprovalView.newMark)
            .font(style.font(10))
            .foregroundStyle(ThemeTokens.heimdall.color)
            .padding(.horizontal, style.points(5))
            .overlay {
                RoundedRectangle(cornerRadius: style.points(3))
                    .strokeBorder(ThemeTokens.heimdallEdge.color, lineWidth: style.points(1))
                    .accessibilityHidden(true)
            }
            .fixedSize()
            .padding(.top, style.points(1))
    }
}
