// One failed job of GitHub Actions in Checks: its name and step, and under it the reason with the
// part of the log that says so (docs/behaviour/review-window.md, "Checks").
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

struct FailedCheckView: View {
    let page: ReviewPage
    let check: HeadCheck
    let job: JobID

    // So much of a long line is drawn. Copy has all of it.
    private static let width = 240

    private var isOptional: Bool { check.need == .notRequired }
    private var log: CheckLog? {
        if case .read(let log)? = page.logs.logs[job] { log } else { nil }
    }

    var body: some View {
        let isOpen = page.logs.isOpen(job)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                page.logs.fold(job)
            } label: {
                HStack(spacing: 10) {
                    StateIcon(state: isOptional ? .warning : .failed)
                    Text(check.name).font(OverviewLook.font(.name, .semibold))
                        .lineLimit(1).truncationMode(.middle).help(check.name)
                    Text(CheckText.facts(check, log)).foregroundStyle(Look.second.color)
                        .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Look.second.color)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .frame(height: 40)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Shown" : "Hidden")
            if isOpen {
                VStack(alignment: .leading, spacing: 12) { content }
                    .padding(EdgeInsets(top: 2, leading: 24, bottom: 16, trailing: 0))
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch page.logs.logs[job] {
        case nil, .loading: note("Loading log\u{2026}")
        case .failed(let why):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Couldn\u{2019}t load the log")
                    Button("Try again") { page.logs.read(job) }
                        .buttonStyle(SheetButton(small: true))
                }
                if let why { note(why) }
            }
            foot(nil)
        case .read(let log):
            switch log.body {
            case .gone: note("The log is no longer on GitHub")
            case .none: note("The job failed before its first step")
            case .text(let text):
                if text.lines.isEmpty {
                    note("The log is empty")
                } else {
                    reason(text)
                    lines(text)
                }
            }
            foot(log.text?.reason)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(Look.second.color).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - The reason

    @ViewBuilder
    private func reason(_ text: LogText) -> some View {
        if let reason = text.reason {
            VStack(alignment: .leading, spacing: 3) {
                if let test = reason.test {
                    Text(test).font(OverviewLook.font(.name, .semibold))
                        .foregroundStyle(Look.strong.color)
                }
                Text(reason.message)
                if let file = reason.file {
                    HStack(spacing: 10) {
                        Text(reason.line.map { "\(file):\($0)" } ?? file)
                            .lineLimit(1).truncationMode(.head).help(file)
                        if page.logs.place(reason) == .elsewhere {
                            Text("Not changed in this pull request").fixedSize()
                        }
                    }
                    .foregroundStyle(Look.second.color)
                }
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            note(text.pointsTo.map { "The log refers to \($0)" } ?? "No clear reason found")
        }
    }

    // MARK: - The log

    private func lines(_ text: LogText) -> some View {
        let shown = page.logs.shown(job, text)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text(CheckText.lines(shown, text)).foregroundStyle(Look.second.color)
                Spacer(minLength: 0)
                if shown.count < text.lines.count {
                    Button("Show more") { page.logs.showMore(job) }.buttonStyle(QuietLink())
                }
                Button("Copy") { page.logs.copy(job, text) }.buttonStyle(QuietLink())
                    .accessibilityLabel("Copy the log of \(check.name)")
            }
            .font(OverviewLook.font(.second))
            .padding(.bottom, 6)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(shown, id: \.self) { at in line(at, text) }
            }
            .padding(.vertical, 6)
            .background(Look.field.color)
            .overlay { Rectangle().strokeBorder(Look.hairline.color) }
        }
    }

    private func line(_ at: Int, _ text: LogText) -> some View {
        let isReason = text.reason?.lines.contains(at) == true
        let line = text.lines[at]
        // Counting all of a line of some megabytes would take a while at each drawing.
        let start = line.prefix(Self.width + 1)
        return HStack(alignment: .top, spacing: 12) {
            Text(verbatim: "\(at + 1)").foregroundStyle(Look.faint.color)
                .frame(width: 44, alignment: .trailing)
                .accessibilityHidden(true)
            Text(start.count > Self.width ? start.prefix(Self.width) + "\u{2026}" : start)
                .foregroundStyle(isReason ? Look.strong.color : Look.text.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .font(OverviewLook.font(.code))
        .padding(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 10))
        .background(isReason ? Look.removedLine.color : .clear)
    }

    // MARK: - What to do with it

    private func foot(_ reason: FailureReason?) -> some View {
        HStack(spacing: 8) {
            if let reason, case .here = page.logs.place(reason) {
                Button("Show in Files") { page.showInFiles(reason) }
                    .buttonStyle(SheetButton(small: true))
            }
            if let url = check.url {
                Link("Open on GitHub", destination: url).buttonStyle(SheetButton(small: true))
                    .accessibilityLabel("Open \(check.name) on GitHub")
            }
        }
    }
}

enum CheckText {
    // "unit tests · optional · 1m 12s". With a step, that it failed goes without saying.
    static func facts(_ check: HeadCheck, _ log: CheckLog?) -> String {
        let outcome = PRText.outcome(check)
        let need: String? =
            switch check.need {
            case .required: "required"
            case .notRequired: "optional"
            case .notKnown: nil
            }
        let step = log?.step
        return [
            step, step == nil || outcome != "Failed" ? outcome : nil, need,
            log?.job.time.map(time),
        ].compactMap(\.self).joined(separator: " \u{00B7} ")
    }

    static func time(_ time: TimeInterval) -> String {
        let seconds = Int(time)
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds / 3600)h \(seconds / 60 % 60)m"
    }

    // "Lines 21-32 of 37" or "Line 1 of 1", and how many secrets Bifrost took out.
    static func lines(_ shown: Range<Int>, _ text: LogText) -> String {
        let which =
            shown.count == 1
            ? "Line \(shown.upperBound)" : "Lines \(shown.lowerBound + 1)-\(shown.upperBound)"
        let all = "\(which) of \(text.lines.count)"
        switch text.hidden {
        case 0: return all
        case 1: return all + ", 1 secret hidden"
        default: return all + ", \(text.hidden) secrets hidden"
        }
    }
}
