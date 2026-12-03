import BifrostLook
import BifrostSessions
import SwiftUI

// One permission as the approval lists it: Bifrost's title for it, the author's reason in quotes,
// as that part is the module's own words, whether it's marked New, and for llm-jobs the cap and
// model its jobs run with.
struct ApprovalRow: Equatable {
    let title: String
    let reason: String
    let new: Bool
    var terms: String? = nil
}

// An approval in Heimdall's panel: the heading with the module's tier, its id and folder, an intro
// picked by why it shows, the permissions and the never list, which scroll, and Don't allow and
// Allow at the bottom. Allow is strong but isn't the default button, so Return allows nothing.
@MainActor
struct ApprovalView: View {
    // The texts the user approved with the mockup on 2026-12-01.
    static let allow = "Allow"
    static let dontAllow = "Don't allow"
    static let loadIntro =
        "It asks for these permissions. You can remove any of them later in Settings > Modules."
    static let newMark = "New"
    static let neverHeading = "What a module can never do"
    static let never = [
        "Access secrets: tokens, logins, keys, .env files, session transcripts, terminal output "
            + "or the clipboard.",
        "Use the network, or read files on this Mac.",
        "Start, read, type into or change a session.",
        "Change Bifrost's settings, skills, hooks or repo trust.",
        "Give itself additional permissions.",
    ]
    static let switchedOnIntro =
        "You turned the marked permission back on in Settings, so it needs your Allow again."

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

    static func heading(_ name: String) -> String { "Allow \(name)?" }

    static func intro(_ approval: ApprovalRequest) -> String {
        switch approval.kind {
        case .load: loadIntro
        case .reload: "\(approval.name) now asks for more. The new permissions are marked."
        case .switchedOn: switchedOnIntro
        }
    }

    // Every permission the manifest asks for, in its order. A Reload and a switch turned back on
    // mark the ones the user hasn't answered and put them first, and a Load marks nothing, as
    // it's all new. llm-jobs carries the cap and model the module's jobs would run with.
    static func rows(_ approval: ApprovalRequest) -> [ApprovalRow] {
        let marks = approval.kind != .load
        let rows = approval.permissions.map { asked in
            ApprovalRow(
                title: asked.permission.title, reason: "\"\(asked.reason)\"",
                new: marks && approval.new.contains(asked.permission),
                terms: asked.permission == .jobs ? approval.jobs.map(jobTerms) : nil)
        }
        return rows.filter(\.new) + rows.filter { !$0.new }
    }

    let panels: HeimdallPanels
    let item: DeskItem.ID
    let approval: ApprovalRequest
    let style: PanelStyle

    var body: some View {
        let panels = self.panels
        let item = self.item
        VStack(spacing: 0) {
            ScrollView {
                ApprovalDetails(
                    approval: approval, folder: panels.shown(folder: approval.folder), style: style
                )
                .padding(style.points(12))
            }
            HeimdallFooter(style: style) {
                Button(Self.dontAllow) { panels.answer(false, item: item) }
                    .buttonStyle(DialogButtonStyle(style: style))
                Button(Self.allow) { panels.answer(true, item: item) }
                    .buttonStyle(DialogButtonStyle(style: style, strong: true))
            }
        }
    }
}

// Everything in an approval above its buttons.
@MainActor
struct ApprovalDetails: View {
    let approval: ApprovalRequest
    // The folder as the panel shows it.
    let folder: String
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(10)) {
            HeimdallHeading(
                text: ApprovalView.heading(approval.name), module: approval.module, folder: folder,
                style: style
            ) {
                TierBadge(text: approval.tier.badge, style: style)
            }
            ApprovalIntro(approval: approval)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(ApprovalView.rows(approval).enumerated()), id: \.offset) { _, row in
                    PermissionLine(row: row, style: style)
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
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// The intro, picked by why the approval shows. A Reload's holds the module's name, so it's clipped
// to its frame like every other text a module wrote, and can't paint over the permissions.
struct ApprovalIntro: View {
    let approval: ApprovalRequest

    var body: some View {
        Text(verbatim: ApprovalView.intro(approval))
            .fixedSize(horizontal: false, vertical: true)
            .clipped()
    }
}

// A permission: its title in the strong colour, with the New mark at the right when it has one,
// and the author's reason under it, dim, with an edge line above, then for llm-jobs the cap and
// model in the normal colour, as that line is Bifrost's own. The reason is the module's own text,
// so it's clipped to its frame and can't paint over the next permission.
struct PermissionLine: View {
    let row: ApprovalRow
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(2)) {
            HStack(alignment: .top, spacing: style.points(8)) {
                Text(verbatim: row.title)
                    .foregroundStyle(ThemeTokens.textStrong.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if row.new { NewMark(style: style) }
            }
            Text(verbatim: row.reason)
                .foregroundStyle(style.dim)
                .fixedSize(horizontal: false, vertical: true)
                .clipped()
            if let terms = row.terms {
                Text(verbatim: terms).fixedSize(horizontal: false, vertical: true)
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
