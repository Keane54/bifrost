// The evidence behind a draft (DailyEvidence). It stands in a part of its own, so nothing in the
// draft moves when a sentence is picked, and it stays quieter than the draft: what it does is a
// link and not a button, except for the offer of newer words, which waits for an answer.
import BifrostDailyUpdate
import BifrostLook
import SwiftUI

struct DailyEvidenceView: View {
    let model: DailyUpdatePanelModel
    let tab: DailySnapshot.Tab
    let style: PanelStyle

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: style.points(12)) {
                if model.showsSent {
                    sent
                } else {
                    evidence
                }
            }
            .frame(maxWidth: style.points(620), alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(style.points(DailySize.side))
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - The evidence

    @ViewBuilder
    private var evidence: some View {
        let canChange = model.canChange(tab)
        let place = model.place(in: tab)
        if model.snapshot?.day?.isEmpty == true { Text(DailyEvidence.emptyDay).note(style) }
        if tab.canUndo {
            link(DailyEvidence.undo) { model.undoChange(tab.id) }.disabled(!canChange)
        }
        ForEach(tab.work?.newer ?? []) { offer in
            VStack(alignment: .leading, spacing: style.points(4)) {
                heading(DailyEvidence.newerText)
                Text(verbatim: offer.sentence.text).note(style)
                HStack(spacing: style.points(DailySize.gap)) {
                    Button(DailyEvidence.useNewer) { model.useNewer(offer.id, in: tab.id) }
                    Button(DailyEvidence.keepOwn) { model.keepOwn(offer.id, in: tab.id) }
                }
                .buttonStyle(LookButtonStyle(style: style, small: true))
                .disabled(!canChange)
            }
        }
        ForEach(model.toCheck(tab)) { sentence in
            VStack(alignment: .leading, spacing: style.points(2)) {
                heading(DailyEvidence.checkText)
                Text(verbatim: sentence.text).note(style)
                Text(DailyEvidence.checkReason).note(style, Look.second)
            }
        }
        let picked = place.flatMap { $0.isChanged ? nil : $0.sentences.first }
        ForEach(model.notes(tab)) { note($0, isPicked: $0.sentence.id == picked?.id) }
        if let place {
            VStack(alignment: .leading, spacing: style.points(4)) {
                if place.isChanged {
                    heading(DailyEvidence.changedText)
                } else if let sentence = place.sentences.first {
                    Text(verbatim: sentence.text).note(style, Look.strong)
                    if sentence.work.isEmpty {
                        Text(DailyEvidence.noWorkText).note(style, Look.second)
                    }
                }
                link(DailyEvidence.redoPart) { model.redoPart(place.heading, of: tab.id) }
                    .disabled(!canChange)
            }
        } else {
            Text(DailyEvidence.pickText).note(style, Look.second)
        }
        ForEach(model.shownPieces(tab)) { piece in
            line
            PieceView(model: model, tab: tab, piece: piece, style: style, canChange: canChange)
        }
        others(canChange)
        line
        if tab.sentAt == nil {
            NoteField(model: model, tab: tab, style: style).disabled(!canChange)
        }
        link(DailyEvidence.sent) { model.toggleSent() }
    }

    // A click on it shows what's behind the sentence, further down. The sentence is there too once
    // it's picked, so the note doesn't quote it then.
    private func note(_ note: DraftNote, isPicked: Bool) -> some View {
        HStack(alignment: .top, spacing: style.points(DailySize.gap)) {
            Button {
                model.inspect(note, of: tab.id)
            } label: {
                VStack(alignment: .leading, spacing: style.points(1)) {
                    Text(verbatim: note.text).fixedSize(horizontal: false, vertical: true)
                    if !isPicked {
                        Text(verbatim: "\u{201C}\(note.sentence.text)\u{201D}").lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PressTintStyle())
            .background(TipAnchor(text: DailyEvidence.noteTip, side: .top))
            Button {
                model.closeNote(note, of: tab.id)
            } label: {
                ButtonIcon(icon: .x, size: style.points(12))
                    .frame(width: style.points(16), height: style.points(16))
            }
            .buttonStyle(IconButtonStyle(style: style, colour: Look.second.color))
            .accessibilityLabel(DailyEvidence.closeNote)
        }
        .font(style.font(.note))
        .foregroundStyle(Look.second.color)
    }

    @ViewBuilder
    private func others(_ canChange: Bool) -> some View {
        let pieces = model.otherPieces(tab)
        if !pieces.isEmpty {
            line
            VStack(alignment: .leading, spacing: style.points(6)) {
                heading(DailyEvidence.notInDraft)
                ForEach(pieces) { piece in
                    HStack(alignment: .firstTextBaseline, spacing: style.points(DailySize.gap)) {
                        Text(verbatim: piece.kind == .said ? piece.what : PlainSentence.text(piece))
                            .note(style)
                        Spacer(minLength: 0)
                        link(DailyEvidence.add) { model.add(piece.id, to: tab.id) }
                            .disabled(!canChange)
                    }
                }
            }
        }
    }

    // MARK: - What was sent

    @ViewBuilder
    private var sent: some View {
        let texts = model.snapshot?.sent ?? []
        link(DailyEvidence.sentBack) { model.toggleSent() }
        if !texts.isEmpty { Text(DailyEvidence.sentHint).note(style, Look.second) }
        if let board = DailyEvidence.board(model.snapshot?.day?.tickets ?? []) {
            Text(verbatim: board).note(style, Look.second)
        }
        if texts.isEmpty {
            Text(
                model.snapshot?.day?.isEmpty == true
                    ? DailyEvidence.sentNothing : DailyEvidence.sentNone
            )
            .note(style, Look.second)
        }
        ForEach(Array(texts.enumerated()), id: \.offset) { _, sent in
            line
            Text(verbatim: sent)
                .font(style.font(.code))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - The parts

    private var line: some View {
        Rectangle().fill(Look.rowLine.color).frame(height: style.points(1))
            .accessibilityHidden(true)
    }

    private func heading(_ words: String) -> some View {
        Text(words)
            .font(style.font(.name, weight: .semibold))
            .foregroundStyle(Look.strong.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func link(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(title, action: act).buttonStyle(DailyLinkStyle()).font(style.font(.second))
    }
}

// One piece of work: what it is, why, and how far it got.
private struct PieceView: View {
    let model: DailyUpdatePanelModel
    let tab: DailySnapshot.Tab
    let piece: Piece
    let style: PanelStyle
    let canChange: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(4)) {
            Text(verbatim: piece.what)
                .font(style.font(.name, weight: .medium))
                .foregroundStyle(Look.strong.color)
                .fixedSize(horizontal: false, vertical: true)
            if let why = piece.why { Text(verbatim: why).note(style, Look.second) }
            if let milestone = piece.milestone {
                Text(verbatim: DailyEvidence.milestone(milestone))
                    .foregroundStyle(Look.second.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if piece.kind == .work {
                let known = DailyEvidence.known(of: piece)
                VStack(alignment: .leading, spacing: style.points(2)) {
                    if known.isEmpty {
                        Text(DailyEvidence.noStage).foregroundStyle(Look.second.color)
                    }
                    ForEach(known, id: \.self) { fact in
                        HStack(alignment: .top, spacing: style.points(DailySize.gap)) {
                            Text(DailyEvidence.name(fact))
                                .foregroundStyle(Look.second.color)
                                .frame(width: style.points(80), alignment: .leading)
                            Text(verbatim: model.fact(piece.facts[fact]))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: style.points(DailySize.gap)) {
                WrapLayout(gap: style.points(DailySize.gap)) {
                    ForEach(piece.links, id: \.self) { link in
                        Button(link.label) { model.open(link) }
                    }
                }
                Spacer(minLength: 0)
                Button(DailyEvidence.leaveOut) { model.leaveOut(piece.id, of: tab.id) }
                    .fixedSize()
                    .background(TipAnchor(text: DailyEvidence.leaveOutTip(piece), side: .top))
                    .disabled(!canChange)
            }
            .buttonStyle(DailyLinkStyle())
        }
        .font(style.font(.second))
    }
}

// The model has the words, so they're still there after a run, which turns the field off.
private struct NoteField: View {
    let model: DailyUpdatePanelModel
    let tab: DailySnapshot.Tab
    let style: PanelStyle
    @Environment(\.isEnabled) private var enabled
    @FocusState private var isWriting: Bool

    var body: some View {
        HStack(spacing: style.points(DailySize.gap)) {
            TextField(
                DailyEvidence.missed,
                text: Binding(
                    get: { model.missedText(tab.id) }, set: { model.typeMissed($0, in: tab.id) }),
                prompt: Text(DailyEvidence.missed).foregroundStyle(Look.faint.color)
            )
            .textFieldStyle(.plain)
            .font(style.font(.note))
            .focused($isWriting)
            .padding(.horizontal, style.points(6))
            .frame(height: style.points(DailySize.control))
            .background(Look.field.color)
            .overlay {
                Rectangle()
                    .strokeBorder(
                        (isWriting ? Look.accent : Look.controlEdge).color,
                        lineWidth: style.points(1)
                    )
                    .accessibilityHidden(true)
            }
            .opacity(enabled ? 1 : DailySize.off)
            .onSubmit { model.addMissed(to: tab) }
            Button(DailyEvidence.add) { model.addMissed(to: tab) }
                .buttonStyle(LookButtonStyle(style: style, small: true))
                .disabled(!model.canAddMissed(tab))
        }
    }
}
