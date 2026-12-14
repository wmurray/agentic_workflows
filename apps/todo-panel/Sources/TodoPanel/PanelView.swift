import SwiftUI
import TodoKit

/// The same list the page shows: header and count, the sections, and the proposed moves.
struct PanelView: View {
    let store: TodoStore
    @Bindable var pin: Pin
    @State private var asking: Asking?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    alert
                    if let view = store.view {
                        if view.date == nil {
                            Text("No list yet. /daily writes one.").foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(view.sections.enumerated()), id: \.offset) { _, section in
                                if !section.items.isEmpty { SectionView(section: section, store: store) }
                            }
                        }
                        if !view.proposals.isEmpty { moves(view) }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 300, idealWidth: 360, minHeight: 240, idealHeight: 560)
    }

    private var header: some View {
        let done = store.view?.confirmed ?? 0, total = store.view?.total ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(store.view?.heading ?? "To-do").font(.headline)
                Spacer()
                if total > 0 {
                    Text("\(done) of \(total) done").monospacedDigit().foregroundStyle(.secondary)
                }
                Toggle(isOn: $pin.isOn) {
                    Image(systemName: pin.isOn ? "pin.fill" : "pin")
                }
                .toggleStyle(.button)
                .buttonStyle(.borderless)
                .help(pin.isOn ? "On top of other windows. Click to let them cover it." : "Keep on top of other windows")
                .accessibilityLabel("Keep on top")
            }
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .progressViewStyle(.linear)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    @ViewBuilder private var alert: some View {
        if let message = store.actionError {
            AlertBox(message: message) { store.dismissError() }
        } else if let message = store.refreshError {
            AlertBox(message: message, dismiss: nil)
        }
    }

    private func moves(_ view: TodoView) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            SectionTitle(text: "Proposed moves")
            Text("Only the moves you click are applied, by the next /daily.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(view.proposals, id: \.id) { proposal in
                MoveCard(proposal: proposal, offers: view.offers, store: store, asking: $asking)
            }
        }
    }
}

struct Asking: Equatable {
    let id: String
    let move: String
}

private struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.caption).fontWeight(.semibold).foregroundStyle(.secondary)
    }
}

private struct AlertBox: View {
    let message: String
    let dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(message).textSelection(.enabled)
            Spacer()
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Dismiss")
            }
        }
        .foregroundStyle(.red)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(.red.opacity(0.1)))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

private struct SectionView: View {
    let section: TodoView.Section
    let store: TodoStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(text: section.name)
            if section.ticks {
                let numbered = section.name == "Step-by-step order"
                ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                    ItemRow(item: item, number: numbered ? index + 1 : nil, store: store)
                }
            } else {
                // Redrawn each minute, so a meeting goes quiet when it ends.
                TimelineView(.everyMinute) { context in
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(section.items, id: \.id) { item in
                            MeetingRow(item: item, passed: store.view?.passed(item, now: context.date) ?? false, store: store)
                        }
                    }
                }
            }
        }
    }
}

/// A meeting: no tick box, dimmed once it has ended, and a Missed control for the one you skipped.
private struct MeetingRow: View {
    let item: TodoView.Item
    let passed: Bool
    let store: TodoStore
    @State private var hovering = false

    var body: some View {
        let text = ItemText(item.text)
        let look = MeetingLook(item, passed: passed)
        let mark = { Task { await store.mark(item, missed: look.marksMissed) } }
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Words(text: text, done: look.struck)
                if look.chip != nil || text.estimate != nil {
                    HStack(spacing: 4) {
                        if let chip = look.chip { Chip(text: chip) }
                        if let estimate = text.estimate { Chip(text: "~\(estimate)") }
                    }
                }
            }
            Spacer(minLength: 4)
            Button(look.control) { _ = mark() }
                .buttonStyle(.link)
                .font(.caption)
                .opacity(look.quiet && !hovering ? 0 : 1)
                .disabled(store.busy)
                .accessibilityHidden(true)
        }
        .opacity(passed ? 0.45 : 1)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityValue(look.value)
        // The control hides until the pointer is over the row, so VoiceOver gets it as an action.
        .accessibilityAction(named: look.control) { _ = mark() }
    }
}

private struct ItemRow: View {
    let item: TodoView.Item
    let number: Int?
    let store: TodoStore

    var body: some View {
        let text = ItemText(item.text)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let number {
                Text("\(number).").monospacedDigit().foregroundStyle(.secondary)
            }
            Toggle(isOn: Binding(get: { item.confirmed }, set: { _ in Task { await store.toggle(item) } })) {
                VStack(alignment: .leading, spacing: 3) {
                    Words(text: text, done: item.confirmed)
                    chips(text.estimate)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(store.busy)
            .help(item.byRun ? "The run ticked this. Tick it to confirm it is done." : "")
        }
    }

    @ViewBuilder private func chips(_ estimate: String?) -> some View {
        let kicked = item.attrs["kicked"]
        if estimate != nil || item.when != nil || kicked != nil || item.byRun {
            HStack(spacing: 4) {
                if item.byRun { Chip(text: "run ticked: confirm", strong: true) }
                if let estimate { Chip(text: "~\(estimate)") }
                if let when = item.when { Chip(text: when, strong: when == "due today" && !item.confirmed) }
                if let kicked { Chip(text: "kicked \(kicked)x") }
            }
        }
    }
}

struct Words: View {
    let text: ItemText
    let done: Bool

    var body: some View {
        Text(attributed)
            .foregroundStyle(done ? .secondary : .primary)
            .strikethrough(done)
            .fixedSize(horizontal: false, vertical: true)
            // A Text holds one tooltip, so it names every site the item links to.
            .help(text.linkHosts.isEmpty ? "" : "Links to " + text.linkHosts.joined(separator: ", "))
    }

    private var attributed: AttributedString {
        text.runs.reduce(into: AttributedString()) { out, run in
            switch run {
            case .text(let words):
                out += AttributedString(words)
            case .link(let words, let url):
                var link = AttributedString(words)
                link.link = url
                out += link
            case .code(let words):
                var code = AttributedString(words)
                code.font = .system(.body, design: .monospaced)
                out += code
            }
        }
    }
}

private struct Chip: View {
    let text: String
    var strong = false

    var body: some View {
        Text(text)
            .font(.caption)
            .fontWeight(strong ? .semibold : .regular)
            .foregroundStyle(strong ? Color.accentColor : .secondary)
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .overlay(Capsule().strokeBorder(strong ? Color.accentColor : Color.secondary.opacity(0.4)))
    }
}

private struct MoveCard: View {
    let proposal: TodoView.Proposal
    let offers: [TodoView.Offer]
    let store: TodoStore
    @Binding var asking: Asking?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Words(text: ItemText(proposal.text), done: false)
            why.font(.caption).foregroundStyle(.secondary)
            FlowLayout(spacing: 6) {
                ForEach(offers, id: \.move) { offer in
                    let proposed = offer.move == proposal.move
                    let chosen = proposal.choice?.move == offer.move
                    Button(proposed && Self.asks(offer.move) ? proposal.label : offer.label) { click(offer) }
                        .buttonStyle(MoveButtonStyle(proposed: proposed, chosen: chosen))
                        .help(proposed ? "Proposed" : "")
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .disabled(store.busy)
                }
            }
            if let open = asking, open.id == proposal.id, let offer = offers.first(where: { $0.move == open.move }) {
                AskRow(proposal: proposal, offer: offer, earliest: offers.first?.date, store: store, asking: $asking)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.25)))
    }

    private var why: Text {
        let also = proposal.alsoProposed.isEmpty ? "" : " · Also proposed \(proposal.alsoProposed.joined(separator: ", "))"
        let proposed = Text("Proposed: \(proposal.label)\(also)")
        if let skipped = proposal.skipped { return Text("\(proposed) · Not filed: \(skipped)") }
        guard let chosen = proposal.choice else { return proposed }
        return Text("\(proposed) · Chosen: \(Text(chosen.label).bold())")
    }

    private static func asks(_ move: String) -> Bool { move == "warm" || move == "ice" }

    private func click(_ offer: TodoView.Offer) {
        if Self.asks(offer.move) && offer.move != proposal.move {
            asking = Asking(id: proposal.id, move: offer.move)
        } else {
            Task { await store.choose(proposal.id, move: offer.move) }
        }
    }
}

/// The inline question a Warm or Ice that was not the proposal asks: the next look, or why.
private struct AskRow: View {
    let proposal: TodoView.Proposal
    let offer: TodoView.Offer
    let earliest: String?
    let store: TodoStore
    @Binding var asking: Asking?
    @State private var next = Date()
    @State private var reason = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            if offer.move == "warm" {
                let from = earliest.flatMap(ISODay.date) ?? Date()
                DatePicker("Next look", selection: $next, in: from..., displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.field)
                    .environment(\.calendar, ISODay.calendar)
                    .environment(\.timeZone, ISODay.calendar.timeZone)
                    .onAppear { next = from }
            } else {
                TextField("Why on ice?", text: $reason)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(set)
                    .onAppear { focused = true }
            }
            Button("Set", action: set)
                .keyboardShortcut(.defaultAction)
                .disabled(offer.move == "ice" && reason.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel") { asking = nil }
                .keyboardShortcut(.cancelAction)
        }
        .controlSize(.small)
    }

    private func set() {
        let reason = reason.trimmingCharacters(in: .whitespaces)
        if offer.move == "ice" && reason.isEmpty { return }
        let (id, move, next) = (proposal.id, offer.move, ISODay.string(next))
        asking = nil
        Task {
            if move == "warm" {
                await store.choose(id, move: move, next: next)
            } else {
                await store.choose(id, move: move, reason: reason)
            }
        }
    }
}

struct MoveButtonStyle: ButtonStyle {
    let proposed: Bool
    let chosen: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        return configuration.label
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(chosen ? Color.white : Color.primary)
            .background(shape.fill(chosen ? Color.accentColor : Color.clear))
            .overlay(shape.strokeBorder(
                chosen ? Color.accentColor : Color.secondary.opacity(proposed ? 0.9 : 0.4),
                style: StrokeStyle(lineWidth: 1, dash: proposed && !chosen ? [3, 2] : [])))
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if extra > width && !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            let row = rows.count - 1
            rows[row].width = rows[row].indices.isEmpty ? size.width : rows[row].width + spacing + size.width
            rows[row].height = max(rows[row].height, size.height)
            rows[row].indices.append(index)
        }
        return rows
    }
}
