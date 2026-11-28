import SwiftUI
import JustTypeKit

/// Characters, places, things, groups and continuity notes; their sketches;
/// and which scenes they appear in.
///
/// Whoever is in the scene open now comes first, so a writer checking an eye
/// colour mid-sentence does not have to go looking. Each kind is in the
/// writer's own order, the same order the web shows.
struct NotebookView: View {
    let context: ToolContext

    @EnvironmentObject private var session: SessionStore
    @State private var entries: [API.EntryView] = []
    @State private var templates: [API.SketchTemplate] = []
    @State private var kind: API.NotebookKind = .character
    @State private var loaded = false
    @State private var problem: String?
    @State private var adding = false
    @State private var arranging = false
    /// The entry open now. Kept here rather than pushed: the panel sits in
    /// the page's own stack on an iPad, and must not push onto it.
    @State private var opened: String?

    /// Singulars spelled out rather than derived: "people" does not lose an "s".
    static let kinds: [(kind: API.NotebookKind, label: String, one: String)] = [
        (.character, "People", "person"),
        (.place, "Places", "place"),
        (.thing, "Things", "thing"),
        (.group, "Groups", "group"),
        (.note, "Notes", "note"),
    ]

    private var canKeep: Bool { context.outline?.canKeepNotebook ?? true }
    private var here: [API.EntryView] {
        guard let id = context.scene?.id else { return [] }
        return entries.filter { $0.sceneIds.contains(id) }
    }
    private var shown: [API.EntryView] { entries.filter { $0.kind == kind } }
    private var one: String { Self.kinds.first { $0.kind == kind }?.one ?? "entry" }

    var body: some View {
        Group {
            if let id = opened, let entry = entries.first(where: { $0.id == id }) {
                EntryDetailView(
                    entry: entry,
                    context: context,
                    canKeep: canKeep,
                    onSaved: replace,
                    onDeleted: {
                        entries.removeAll { $0.id == id }
                        opened = nil
                    },
                    back: { opened = nil }
                )
            } else {
                list
            }
        }
        .sheet(isPresented: $adding) {
            NewEntryView(
                workId: context.workId,
                kind: kind,
                one: one,
                templates: templates.filter { $0.kind == kind }
            ) { created in
                adding = false
                entries.append(created)
                opened = created.id
            }
        }
        .task { await load() }
        .onChange(of: kind) { arranging = false }
    }

    private var list: some View {
        List {
            if let problem { PanelError(text: problem) }

            if !here.isEmpty && !arranging {
                Section("In this scene") {
                    ForEach(here, id: \.id) { entry in row(entry) }
                }
            }

            Section {
                Picker("Kind", selection: $kind) {
                    ForEach(Self.kinds, id: \.kind) { option in
                        Text(option.label).tag(option.kind)
                    }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)

                if loaded && shown.isEmpty {
                    PanelMessage(text: "Nothing here yet. Add the ones you keep having to look up.")
                }
                ForEach(shown, id: \.id) { entry in row(entry) }
                    .onMove(perform: canKeep ? move : nil)

                HStack {
                    if canKeep && !arranging {
                        Button("Add \(one)", systemImage: "plus") { adding = true }
                    }
                    Spacer()
                    if canKeep && shown.count > 1 {
                        Button(arranging ? "Done" : "Arrange") { arranging.toggle() }
                            .accessibilityHint(arranging ? "" : "Change the order of these entries.")
                    }
                }
                .buttonStyle(.borderless)
            }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(arranging ? .active : .inactive))
        #endif
    }

    private func row(_ entry: API.EntryView) -> some View {
        Button {
            opened = entry.id
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(entry.name)
                    Spacer()
                    Text("\(entry.sceneIds.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("in \(entry.sceneIds.count) scenes")
                }
                if let summary = entry.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens it.")
    }

    private func load() async {
        do {
            entries = try await session.client.notebook(workId: context.workId)
            problem = nil
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not open the notebook.")
        }
        loaded = true
        if templates.isEmpty {
            templates = (try? await session.client.sketchTemplates()) ?? []
        }
    }

    private func replace(_ updated: API.EntryView) {
        if let index = entries.firstIndex(where: { $0.id == updated.id }) {
            entries[index] = updated
        }
    }

    /// Shows the new order at once and keeps it; puts it back if it cannot be kept.
    private func move(from source: IndexSet, to destination: Int) {
        var ids = shown.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        let rank = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let others = entries.filter { $0.kind != kind }
        let ofKind = entries.filter { $0.kind == kind }.sorted { (rank[$0.id] ?? 0) < (rank[$1.id] ?? 0) }
        entries = others + ofKind
        // The kind as it is now, should the writer switch tabs before this lands.
        let movedKind = kind
        Task {
            do {
                _ = try await session.client.reorderEntries(workId: context.workId, kind: movedKind, ids: ids)
            } catch {
                problem = ToolProblem.message(error, fallback: "Could not keep that order.")
                await load()
            }
        }
    }
}

/// One entry opened: its sketch, its notes, and its place in the scene.
private struct EntryDetailView: View {
    let entry: API.EntryView
    let context: ToolContext
    let canKeep: Bool
    let onSaved: (API.EntryView) -> Void
    let onDeleted: () -> Void
    let back: () -> Void

    @EnvironmentObject private var session: SessionStore
    @State private var editing = false
    @State private var summary = ""
    @State private var fields: [API.SketchField] = []
    @State private var notes = ""
    @State private var newField = ""
    @State private var busy = false
    @State private var confirmingDelete = false
    @State private var problem: String?

    private var filled: [API.SketchField] {
        entry.fields.filter { !($0.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    private var linked: Bool {
        guard let id = context.scene?.id else { return false }
        return entry.sceneIds.contains(id)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if editing {
                    Button("Cancel") { editing = false }
                } else {
                    Button("Notebook", systemImage: "chevron.backward", action: back)
                        .accessibilityLabel("Back to the notebook")
                }
                Spacer()
                Text(entry.name).font(.headline).lineLimit(1)
                Spacer()
                if canKeep {
                    if editing {
                        Button("Save") { Task { await save() } }
                            .fontWeight(.semibold)
                            .disabled(busy)
                    } else {
                        Button(entry.fields.isEmpty ? "Edit" : "Fill in") { startEditing() }
                    }
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal)
            .padding(.vertical, 8)
            Form {
                if let problem { PanelError(text: problem) }
                if editing { editor } else { reading }
            }
        }
        .confirmationDialog("Delete \(entry.name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await delete() } }
        } message: {
            Text("Its sketch and notes go too. The scenes it appears in are not changed.")
        }
    }

    @ViewBuilder
    private var reading: some View {
        if let line = entry.summary, !line.isEmpty {
            Section { Text(line) }
        }
        if !filled.isEmpty {
            Section("Sketch") {
                ForEach(filled, id: \.key) { field in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(field.label).font(.caption).foregroundStyle(.secondary)
                        Text(field.value ?? "")
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        if entry.fields.count > filled.count {
            Text("\(entry.fields.count - filled.count) of \(entry.fields.count) questions still open.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if let body = entry.body, !body.isEmpty {
            Section("Notes") { Text(body) }
        }
        Section {
            Text("Appears in \(entry.sceneIds.count) scene\(entry.sceneIds.count == 1 ? "" : "s").")
                .foregroundStyle(.secondary)
            if canKeep, context.scene != nil {
                Button(linked ? "Remove from this scene" : "Add to this scene") {
                    Task { await toggleLink() }
                }
                .disabled(busy)
            }
            if canKeep {
                Button("Delete", role: .destructive) { confirmingDelete = true }
            }
        }
    }

    @ViewBuilder
    private var editor: some View {
        Section("One line") {
            TextField("What you keep having to look up", text: $summary)
        }
        if !fields.isEmpty {
            Section("Sketch") {
                ForEach($fields, id: \.key) { $field in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(field.label).font(.caption).foregroundStyle(.secondary)
                        TextField(
                            field.prompt ?? "",
                            text: Binding(get: { field.value ?? "" }, set: { field.value = $0 }),
                            axis: .vertical
                        )
                        .lineLimit(1...6)
                        .accessibilityLabel(field.label)
                    }
                }
            }
        }
        Section {
            HStack {
                TextField("A question of your own", text: $newField)
                    .onSubmit(addField)
                Button("Add field", action: addField)
                    .disabled(newField.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        Section("Notes") {
            TextField("Notes", text: $notes, axis: .vertical)
                .lineLimit(4...12)
        }
    }

    private func startEditing() {
        summary = entry.summary ?? ""
        fields = entry.fields
        notes = entry.body ?? ""
        newField = ""
        editing = true
    }

    private func addField() {
        let label = newField.trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return }
        // A key of its own from the start, as on the web; the server keeps
        // whatever unique key it is given.
        let key = "own-\(String(Int(Date().timeIntervalSince1970 * 1000), radix: 36))"
        fields.append(API.SketchField(key: key, label: label, value: ""))
        newField = ""
    }

    private func save() async {
        busy = true
        defer { busy = false }
        do {
            let saved = try await session.client.updateEntry(
                id: entry.id, summary: summary, body: notes, fields: fields
            )
            onSaved(saved)
            editing = false
            problem = nil
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not save that.")
        }
    }

    private func toggleLink() async {
        guard let sceneId = context.scene?.id else { return }
        busy = true
        defer { busy = false }
        do {
            let updated = linked
                ? try await session.client.unlink(entryId: entry.id, sceneId: sceneId)
                : try await session.client.link(entryId: entry.id, sceneId: sceneId)
            onSaved(updated)
            problem = nil
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not change that link.")
        }
    }

    private func delete() async {
        do {
            try await session.client.removeEntry(id: entry.id)
            onDeleted()
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not delete that.")
        }
    }
}

/// A new entry: a name, a line, and the sketch to start from.
private struct NewEntryView: View {
    let workId: String
    let kind: API.NotebookKind
    let one: String
    let templates: [API.SketchTemplate]
    let onDone: (API.EntryView) -> Void

    @EnvironmentObject private var session: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var summary = ""
    /// What the writer picked; nil until they pick, and then the first
    /// template for the kind, when there is one — a blank page is the thing a
    /// sketch exists to avoid. Empty means a blank page. Worked out when asked
    /// rather than fixed when the sheet is made, as the templates may still be
    /// on their way then.
    @State private var picked: String?
    private var templateId: String { picked ?? templates.first?.id ?? "" }
    @State private var busy = false
    @State private var problem: String?

    init(
        workId: String,
        kind: API.NotebookKind,
        one: String,
        templates: [API.SketchTemplate],
        onDone: @escaping (API.EntryView) -> Void
    ) {
        self.workId = workId
        self.kind = kind
        self.one = one
        self.templates = templates
        self.onDone = onDone
    }

    var body: some View {
        NavigationStack {
            Form {
                if let problem { PanelError(text: problem) }
                TextField("Name", text: $name)
                TextField("One line: what you keep having to look up", text: $summary)
                if !templates.isEmpty {
                    Section {
                        Picker("Start from", selection: Binding(get: { templateId }, set: { picked = $0 })) {
                            ForEach(templates, id: \.id) { Text($0.name).tag($0.id) }
                            Text("A blank page").tag("")
                        }
                    } footer: {
                        if let chosen = templates.first(where: { $0.id == templateId }) {
                            Text("\(chosen.description) \(chosen.fields.map(\.label).joined(separator: " · "))")
                        }
                    }
                }
            }
            .navigationTitle("New \(one)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await add() } }
                        .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add() async {
        busy = true
        defer { busy = false }
        do {
            let created = try await session.client.createEntry(
                workId: workId,
                kind: kind,
                name: name.trimmingCharacters(in: .whitespaces),
                summary: summary.isEmpty ? nil : summary,
                templateId: templateId.isEmpty ? nil : templateId
            )
            onDone(created)
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not add that.")
        }
    }
}
