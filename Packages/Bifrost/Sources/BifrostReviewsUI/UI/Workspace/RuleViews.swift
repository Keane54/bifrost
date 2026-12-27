// The line that's left of a finding you've just dismissed in the code, and the rules of the
// repository in Feedback (docs/behaviour/review-window.md, "Huginn's findings").
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

struct DismissedLine: View {
    let id: String
    let page: ReviewPage
    private var findings: ReviewFindings { page.findings }

    var body: some View {
        HStack(spacing: 9) {
            AgentMark(isQuiet: true)
            if let rule = findings.rule(from: id) {
                Text("Rule added").foregroundStyle(WritingLook.dim).fixedSize()
                Text(verbatim: rule.text).lineLimit(1).help(rule.text)
                Spacer(minLength: 0)
                Button("View rules") {
                    findings.ruling.showsRules = true
                    page.showInFeedback(.rules)
                }
            } else {
                Text("Dismissed").foregroundStyle(WritingLook.dim).fixedSize()
                RuleField(
                    name: "Reason", text: Bindable(findings).ruling.reason, submit: add
                ) {
                    findings.dropLine()
                    page.focusCode()
                }
                .frame(minWidth: 60, maxWidth: 360)
                Button("Add rule", action: add).disabled(!findings.canAddRule)
                    .help(findings.hasRoom ? "" : "\(ReviewRules.limit) rules at most")
                Spacer(minLength: 0)
            }
            Button("Bring back") { findings.bringBack(id) }
        }
        // As high as the first line of the card it was.
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        .padding(.leading, WritingLook.side).padding(.trailing, WritingLook.end)
    }

    private func add() {
        guard findings.canAddRule else { return }
        findings.addRule()
        page.focusCode()
    }
}

// The words of a rule, on one line.
private struct RuleField: View {
    let name: String
    @Binding var text: String
    var takesFocus = false
    let submit: () -> Void
    let leave: () -> Void
    @FocusState private var isTyping: Bool

    var body: some View {
        TextField(
            name,
            text: Binding(get: { text }, set: { text = $0.cut(utf16: ReviewRule.maxText) }),
            prompt: Text(name).foregroundStyle(SoftLook.faint.color)
        )
        .textFieldStyle(.plain)
        .focused($isTyping)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(WritingLook.box)
        .overlay {
            Rectangle()
                .strokeBorder((isTyping ? Look.accent : Look.controlEdge).color, lineWidth: 1)
                .accessibilityHidden(true)
        }
        .onSubmit(submit)
        .onExitCommand(perform: leave)
        .onAppear { if takesFocus { isTyping = true } }
    }
}

// The words of the rule that a finding goes with.
struct RuleWords: View {
    let name: String
    let rule: ReviewRule

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text(name).foregroundStyle(WritingLook.dim).fixedSize()
            Text(verbatim: rule.text).foregroundStyle(SoftLook.text.color)
        }
    }
}

struct RulesView: View {
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: WritingLook.space) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: "Rules for \(page.pr?.repo.name ?? "")")
                    .font(WritingLook.text(.name, .semibold)).foregroundStyle(SoftLook.strong.color)
                Text("Bugs always show.").font(WritingLook.text(.note))
                    .foregroundStyle(WritingLook.dim)
            }
            VStack(alignment: .leading, spacing: 0) {
                HairLine()
                ForEach(page.findings.rules) { rule in
                    RuleRow(rule: rule, page: page)
                    HairLine()
                }
            }
        }
    }
}

private struct RuleRow: View {
    let rule: ReviewRule
    let page: ReviewPage
    private var findings: ReviewFindings { page.findings }

    var body: some View {
        if findings.ruling.editing == rule.id {
            HStack(spacing: 7) {
                RuleField(
                    name: "Rule", text: Bindable(findings).ruling.text, takesFocus: true,
                    submit: save, leave: cancel)
                Button("Save", action: save).disabled(!findings.canSaveRule)
                Button("Cancel", action: cancel)
            }
            .padding(.vertical, 10)
        } else {
            HStack(alignment: .top, spacing: 15) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: rule.text).fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: "\(rule.title), #\(rule.number)")
                        .font(WritingLook.text(.note)).foregroundStyle(WritingLook.dim)
                        .lineLimit(1).help(rule.title)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 7) {
                    Button("Edit") { findings.edit(rule) }
                    Button("Delete") { findings.delete(rule) }
                }
            }
            .padding(.top, 11).padding(.bottom, 12)
        }
    }

    private func save() {
        guard findings.canSaveRule else { return }
        findings.saveRule()
        page.focusCode()
    }

    private func cancel() {
        findings.cancelRule()
        page.focusCode()
    }
}
