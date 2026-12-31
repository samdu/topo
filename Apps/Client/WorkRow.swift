#if os(iOS)
import SwiftUI

/// What the guest did while it answered a person's turn, at three depths: the steps before the
/// reply's first word under that turn, and each run of steps after it between the reply's words
/// where they happened (`ReplyLayout`, `TurnRow.Between`).
///
/// Closed it is one quiet line: a chevron, a glyph per step and the count of calls. The glyphs
/// are too small to be targets of their own, so the line opens and closes as one. Open, it is a
/// line per step: a thought, or a call's name and summary with its outcome once that lands. Each
/// of those lines opens in turn to the step in full: the thought's text, or the call's input and
/// what came back. A long part shows its head and opens whole on a sheet, so the transcript's
/// scroll never holds a second vertical scroll inside it.
///
/// Each depth is a `DisclosureGroup`, drawn by `WorkDisclosure` so the chevron leads and the
/// whole label is the target. The row is its own view beside the words, between two of a
/// reply's parts, and never a gesture on a reply's words. While the turn runs the row is live: steps join it as they happen and an
/// outcome lands on its line in place.
struct WorkRow: View {
    let steps: [WorkStep]
    let live: Bool
    /// Asks for a hub's call in full as its line opens (`TurnWork.ask`), by the step's id.
    var ask: (@MainActor (String) -> Void)? = nil
    /// What is open, held where the row's view is not (`TurnWork.opened`); nil keeps it in the view.
    var held: WorkOpened? = nil
    @Environment(\.look) private var look
    @State private var own = WorkOpened()

    private var opened: WorkOpened { held ?? own }
    /// The row is known by its first step, which stays its first as the reply it is drawn in grows.
    private var key: String { steps.first?.id ?? "" }
    private var open: Bool { opened.rows.contains(key) }

    var body: some View {
        DisclosureGroup(isExpanded: Binding(
            get: { opened.rows.contains(key) },
            set: { now in
                withAnimation(.easeOut(duration: look.work.opening)) { if now { opened.rows.insert(key) } else { opened.rows.remove(key) } }
            }
        )) {
            VStack(alignment: .leading, spacing: look.work.spacing) {
                ForEach(steps) { line($0) }
            }
            .padding(.leading, look.work.indent)
        } label: {
            closed
        }
        .disclosureGroupStyle(WorkDisclosure(spacing: look.work.spacing))
        .accessibilityIdentifier("work-row")
    }

    private var closed: some View {
        HStack(spacing: look.work.glyphSpacing) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .font(look.work.chevronFont)
            ForEach(Array(steps.prefix(look.work.glyphsShown))) { step in
                Text(step.glyph)
                    .font(look.work.glyphFont)
                    .overlay(alignment: .bottomTrailing) {
                        if step.outcome?.ok == false {
                            Rectangle().fill(look.work.failed).frame(width: look.work.failedMark, height: look.work.failedMark)
                        }
                    }
            }
            if steps.count > look.work.glyphsShown { Text("+\(steps.count - look.work.glyphsShown)") }
            if live { ProgressView().controlSize(.mini) }
            Text(count)
            Spacer(minLength: 0)
        }
        .font(look.work.font)
        .foregroundStyle(look.work.ink)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count)
        .accessibilityHint(open ? "Collapse" : "Expand")
    }

    private var count: String {
        let calls = steps.filter(\.isCall).count
        if calls == 0 { return steps.count == 1 ? "1 step" : "\(steps.count) steps" }
        return calls == 1 ? "1 call" : "\(calls) calls"
    }

    private func line(_ step: WorkStep) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { opened.steps.contains(step.id) },
            set: { now in
                withAnimation(.easeOut(duration: look.work.opening)) { if now { opened.steps.insert(step.id) } else { opened.steps.remove(step.id) } }
            }
        )) {
            // A hub's step is asked for as it opens: a thought at once, a call once it ends if it opened
            // while running.
            WorkStepDetail(step: step, live: live)
                .task(id: step.outcome != nil || !live) {
                    if TurnWork.askable(step) { ask?(step.id) }
                }
        } label: {
            summary(step)
        }
        .disclosureGroupStyle(WorkDisclosure(spacing: look.work.spacing))
        .accessibilityIdentifier("work-step-\(step.id)")
    }

    private func summary(_ step: WorkStep) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: look.work.lineSpacing) {
            Text(step.glyph).font(look.work.glyphFont)
            switch step.kind {
            case .thought:
                Text("thought")
            case .call(let name, let summary, _):
                (Text(name).fontWeight(.semibold) + Text(summary.isEmpty ? "" : " — \(summary)"))
                    .lineLimit(2)
            }
            Spacer(minLength: look.work.glyphSpacing)
            if let outcome = step.outcome {
                Text(outcome.ok ? "✓ \(WorkStepDetail.size(outcome.bytes))" : "✗")
                    .foregroundStyle(outcome.ok ? look.work.ink : look.work.failed)
            } else if step.isCall, live {
                Text("…")
            }
        }
        .font(look.work.font)
        .foregroundStyle(look.work.ink)
    }
}

/// A `DisclosureGroup` as the work row draws one: the label is the whole target, its chevron
/// (where it has one) its own to draw, and the content under it.
struct WorkDisclosure: DisclosureGroupStyle {
    let spacing: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            Button { configuration.isExpanded.toggle() } label: {
                configuration.label.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if configuration.isExpanded { configuration.content.transition(.opacity) }
        }
    }
}

/// One step opened: a thought's text, or a call's input and its result, each part whole when it
/// is short and its head with "show all" when it is not.
struct WorkStepDetail: View {
    let step: WorkStep
    let live: Bool
    @Environment(\.look) private var look
    @State private var full: Part?

    struct Part: Identifiable {
        let title: String
        let text: String
        var id: String { title }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: look.work.spacing) {
            switch step.kind {
            case .call(_, _, let input) where step.remote == .pending:
                part("input", input.isEmpty ? "(none)" : input)
                note("No result yet.")
            case _ where step.remote != nil:
                switch step.remote {
                case .gone(let why)?: note(why)
                case .unreached?: note("The Mac could not be reached for this step. Close and open it to ask again.")
                case .waiting? where step.isCall && live && step.outcome == nil: note("running…")
                default:
                    HStack(spacing: look.work.lineSpacing) {
                        ProgressView().controlSize(.mini)
                        note("Asking the Mac…")
                    }
                }
            case .thought(let text):
                if let text { part("thought", text) }
                else { note("The model thought here and kept no words of it.") }
            case .call(_, _, let input):
                part("input", input.isEmpty ? "(none)" : input)
                if let outcome = step.outcome {
                    part(outcome.ok ? "result · \(Self.size(outcome.bytes))" : "error · \(Self.size(outcome.bytes))",
                         outcome.text.isEmpty ? "(empty)" : outcome.text, failed: !outcome.ok)
                } else {
                    note(live ? "running…" : "No result came back.")
                }
            }
        }
        .padding(look.work.detailPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(look.work.detailBackground)
        .overlay(alignment: .leading) { Rectangle().fill(look.work.accent).frame(width: look.work.ruleWidth) }
        .sheet(item: $full) { WorkFullText(part: $0) }
    }

    private func note(_ s: String) -> some View {
        Text(s).font(look.work.detailFont).foregroundStyle(look.work.ink)
    }

    private func part(_ title: String, _ text: String, failed: Bool = false) -> some View {
        let (head, cut) = Self.head(text, characters: look.work.inlineCharacters, lines: look.work.inlineLines)
        return VStack(alignment: .leading, spacing: look.work.headingSpacing) {
            Text(title.uppercased())
                .font(look.work.headingFont)
                .foregroundStyle(failed ? look.work.failed : look.work.ink)
            Text(head)
                .font(look.work.detailFont)
                .foregroundStyle(look.work.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if cut {
                Button("show all") { full = Part(title: title, text: text) }
                    .font(look.work.headingFont)
                    .foregroundStyle(look.work.accent)
                    .buttonStyle(.plain)
            }
        }
    }

    /// The first `lines` lines of `text`, within `characters`, and whether that left any out.
    static func head(_ text: String, characters: Int, lines: Int) -> (String, Bool) {
        var kept = text.prefix(characters)
        var seen = 0
        if let end = kept.firstIndex(where: { c in
            if c == "\n" { seen += 1 }
            return seen >= lines
        }) {
            kept = kept[..<end]
        }
        guard kept.endIndex < text.endIndex else { return (text, false) }
        return (kept.trimmingCharacters(in: .newlines) + "\n…", true)
    }

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// A step's part in full on its own sheet: the one place a long result scrolls.
private struct WorkFullText: View {
    let part: WorkStepDetail.Part
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(part.text)
                    .font(look.work.detailFont)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(look.work.detailPadding)
            }
            .navigationTitle(part.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
    }
}
#endif
