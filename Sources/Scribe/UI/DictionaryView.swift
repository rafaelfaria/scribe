import SwiftUI

struct DictionaryView: View {
    @EnvironmentObject var store: Store
    @State private var kind: DictionaryEntry.Kind = .word
    @State private var editing: DictionaryEntry?
    @State private var tryText = ""

    private var entries: [DictionaryEntry] { store.dictionary.filter { $0.kind == kind } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: "Dictionary", subtitle: "Teach Scribe your names, fixes and shortcuts.") {
                    Button {
                        editing = DictionaryEntry(kind: kind, phrase: "")
                    } label: { Label("Add", systemImage: "plus") }
                        .buttonStyle(PrimaryButtonStyle())
                }

                PillTabs(options: DictionaryEntry.Kind.allCases, selection: $kind, label: \.label) { k in
                    store.dictionary.filter { $0.kind == k }.count
                }

                HStack(spacing: 12) {
                    IconTile(symbol: kind.symbol, size: 30)
                    Text(kind.help).foregroundStyle(.secondary)
                }

                if entries.isEmpty {
                    Card(padding: 40) {
                        VStack(spacing: 10) {
                            IconTile(symbol: kind.symbol, size: 48)
                            Text("No \(kind.label.lowercased()) yet").font(Theme.display(20))
                            Text(example).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    Card(padding: 6) {
                        VStack(spacing: 0) {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 1).padding(.horizontal, 12) }
                                EntryRow(entry: entry) { editing = entry }
                            }
                        }
                    }
                }

                tryItCard
            }
            .padding(.horizontal, 32)
            .padding(.top, 40)
            .padding(.bottom, 32)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .sheet(item: $editing) { entry in
            EntryEditor(entry: entry) { saved in
                if let index = store.dictionary.firstIndex(where: { $0.id == saved.id }) {
                    store.dictionary[index] = saved
                } else {
                    store.dictionary.insert(saved, at: 0)
                }
                kind = saved.kind
            }
        }
    }

    private var example: String {
        switch kind {
        case .word: "e.g. Kubernetes, Ngozi, PostgreSQL"
        case .correction: "e.g. “cooper Netties” → Kubernetes"
        case .snippet: "e.g. say “my email” to insert your address"
        case .command: "e.g. say “new line” for a line break"
        }
    }

    private var tryItCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    IconTile(symbol: "play.circle", color: Theme.success)
                    Text("Try it").font(.headline)
                }
                Text("Type what the model might write and see what Scribe inserts (AI formatting not included).")
                    .font(.callout).foregroundStyle(.secondary)
                TextField("um so cooper netties new line my email", text: $tryText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                if !tryText.isEmpty {
                    Text(TextPipeline.preview(tryText, dictionary: store.dictionary))
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        .textSelection(.enabled)
                }
            }
        }
    }
}

private struct EntryRow: View {
    @EnvironmentObject var store: Store
    let entry: DictionaryEntry
    let edit: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            switch entry.kind {
            case .word:
                Text(entry.phrase).fontWeight(.medium)
            case .correction:
                FlowChips(items: entry.variants)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Text(entry.phrase).fontWeight(.medium)
                if entry.isRegex { Badge(text: "regex") }
            case .snippet, .command:
                Text("“\(entry.phrase)”").fontWeight(.medium)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Text(entry.replacement.replacingOccurrences(of: "\n", with: " ⏎ "))
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            HStack(spacing: 2) {
                HoverIconButton(symbol: "pencil", help: "Edit", action: edit)
                HoverIconButton(symbol: "trash", help: "Delete", tint: Theme.danger) {
                    store.dictionary.removeAll { $0.id == entry.id }
                }
            }
            .opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .background(hovering ? Theme.fill : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Theme.hover, value: hovering)
        .onTapGesture(count: 2, perform: edit)
    }
}

private struct FlowChips: View {
    let items: [String]
    var body: some View {
        HStack(spacing: 4) {
            ForEach(items.prefix(4), id: \.self) { Badge(text: $0) }
            if items.count > 4 { Text("+\(items.count - 4)").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct EntryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: Store
    @State var entry: DictionaryEntry
    let onSave: (DictionaryEntry) -> Void
    @State private var newVariant = ""
    @State private var sample = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(store.dictionary.contains { $0.id == entry.id } ? "Edit entry" : "New entry").font(Theme.display(22))

            Picker("Type", selection: $entry.kind) {
                ForEach(DictionaryEntry.Kind.allCases) { Text($0.label.dropLast().description).tag($0) }
            }
            .pickerStyle(.segmented)

            switch entry.kind {
            case .word:
                field("Word or name", "Kubernetes", $entry.phrase)
            case .correction:
                field("Correct spelling", "Kubernetes", $entry.phrase)
                VStack(alignment: .leading, spacing: 6) {
                    Text("What the model writes instead").font(.callout.weight(.medium))
                    HStack {
                        TextField(entry.isRegex ? "cooper ?net+ies" : "cooper netties", text: $newVariant)
                            .textFieldStyle(.roundedBorder).onSubmit(addVariant)
                        Button("Add", action: addVariant).disabled(newVariant.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    HStack(spacing: 6) {
                        ForEach(entry.variants, id: \.self) { variant in
                            HStack(spacing: 4) {
                                Text(variant)
                                Button { entry.variants.removeAll { $0 == variant } } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }.buttonStyle(.plain).foregroundStyle(.secondary)
                            }
                            .font(.callout).padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                    }
                    Toggle("Treat these as regular expressions", isOn: $entry.isRegex).font(.callout)
                }
            case .snippet, .command:
                field("When I say", entry.kind == .snippet ? "my email" : "new line", $entry.phrase)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Insert").font(.callout.weight(.medium))
                    TextEditor(text: $entry.replacement)
                        .font(.body).frame(height: 80)
                        .padding(4).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline))
                    if entry.kind == .command {
                        Text("Use \\n for a line break.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if entry.kind != .word {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Test").font(.callout.weight(.medium))
                    TextField("Type a sentence the model might produce", text: $sample).textFieldStyle(.roundedBorder)
                    if !sample.isEmpty {
                        Text(TextPipeline.preview(sample, dictionary: [entry]))
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    addVariant()
                    entry.phrase = entry.phrase.trimmingCharacters(in: .whitespaces)
                    onSave(entry)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
            }
        }
        .padding(24)
        .frame(width: 480)
    }

    private var isValid: Bool {
        let phrase = entry.phrase.trimmingCharacters(in: .whitespaces)
        switch entry.kind {
        case .word: return !phrase.isEmpty
        case .correction: return !phrase.isEmpty && !(entry.variants.isEmpty && newVariant.isEmpty)
        case .snippet, .command: return !phrase.isEmpty && !entry.replacement.isEmpty
        }
    }

    private func addVariant() {
        let v = newVariant.trimmingCharacters(in: .whitespaces)
        guard !v.isEmpty, !entry.variants.contains(v) else { return }
        entry.variants.append(v)
        newVariant = ""
    }

    private func field(_ label: String, _ placeholder: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.callout.weight(.medium))
            TextField(placeholder, text: text).textFieldStyle(.roundedBorder)
        }
    }
}
