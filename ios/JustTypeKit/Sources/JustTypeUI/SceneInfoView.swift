import SwiftUI
import JustTypeKit

/// About this scene: its card, what has been proposed for it, and its history.
/// The web's ⓘ panel, with the same three tabs.
struct SceneInfoView: View {
    let context: ToolContext

    enum Tab: String, CaseIterable, Identifiable {
        case details = "Details"
        case changes = "Proposed changes"
        case history = "History"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .details

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            if let scene = context.scene {
                switch tab {
                case .details: SceneDetailsForm(scene: scene, context: context).id(scene.id)
                case .changes: ChangesList(scene: scene, context: context).id(scene.id)
                case .history: HistoryList(scene: scene, context: context).id(scene.id)
                }
            }
        }
    }
}

// MARK: - Details

/// The card behind the scene: what it is about, who is in it, where and when.
/// None of it is in the finished book, and all of it is what the corkboard
/// filters on.
private struct SceneDetailsForm: View {
    let scene: API.SceneWithContent
    let context: ToolContext

    @EnvironmentObject private var session: SessionStore
    @State private var summary = ""
    @State private var pov = ""
    @State private var location = ""
    @State private var storyDate = ""
    @State private var busy = false
    @State private var saved = false
    @State private var problem: String?
    @State private var generating = false
    @State private var asking = false
    /// What the summary said before Claude wrote one, to put back.
    @State private var replaced: String?

    /// Edits not yet saved: the button stands out while there are some (#87).
    private var dirty: Bool {
        summary != (scene.summary ?? "") || pov != (scene.pov ?? "")
            || location != (scene.location ?? "") || storyDate != (scene.storyDate ?? "")
    }

    private var canGenerate: Bool { (session.features?.summaries ?? false) && context.writable }

    var body: some View {
        Form {
            Section {
                TextField("What happens, in one or two lines", text: $summary, axis: .vertical)
                    .lineLimit(2...6)
                    .accessibilityLabel("Summary")
                    .onChange(of: summary) { saved = false }
                if let replaced {
                    HStack {
                        Text("Written by Claude — save to keep it.")
                        Spacer()
                        Button("Put back what was there") {
                            summary = replaced
                            self.replaced = nil
                        }
                        .buttonStyle(.borderless)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            } header: {
                HStack {
                    Text("Summary")
                    Spacer()
                    if canGenerate {
                        Button(generating ? "Reading…" : "AI Generate", systemImage: "sparkles") {
                            if session.user?.summariesAllowedAt != nil {
                                Task { await generate() }
                            } else {
                                asking = true
                            }
                        }
                        .font(.caption)
                        .textCase(nil)
                        .disabled(generating)
                        .accessibilityHint("Claude reads the scene and writes a summary for you to keep or change.")
                    }
                }
            }

            if asking && session.user?.summariesAllowedAt == nil {
                Section {
                    Text("""
                    Summaries are written by Claude, a model Anthropic runs. Turning them on means \
                    the text of a scene is sent to Anthropic when you ask for its summary, and only \
                    then. You can turn them off again in your account.
                    """)
                    .font(.callout)
                    Button("Turn on and write one") { Task { await allowAndGenerate() } }
                    Button("Not now", role: .cancel) { asking = false }
                }
            }

            Section {
                TextField("Point of view", text: $pov).onChange(of: pov) { saved = false }
                TextField("Location", text: $location).onChange(of: location) { saved = false }
                TextField("When: the third day of the siege", text: $storyDate)
                    .accessibilityLabel("When")
                    .onChange(of: storyDate) { saved = false }
            } footer: {
                Text("“When” is free text — fiction rarely runs on a calendar.")
            }

            if let problem { PanelError(text: problem) }

            Section {
                Button {
                    Task { await save() }
                } label: {
                    Text(saved && !dirty ? "Saved" : "Save details")
                        .fontWeight(dirty ? .semibold : .regular)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(dirty ? .accentColor : .secondary)
                .disabled(busy || !dirty || !context.writable)
            }
        }
        .disabled(!context.writable && !asking)
        .onAppear(perform: reset)
    }

    private func reset() {
        summary = scene.summary ?? ""
        pov = scene.pov ?? ""
        location = scene.location ?? ""
        storyDate = scene.storyDate ?? ""
    }

    private func save() async {
        busy = true
        defer { busy = false }
        do {
            let updated = try await session.client.updateSceneDetails(
                id: scene.id, summary: summary, pov: pov, location: location, storyDate: storyDate
            )
            context.sceneUpdated(updated)
            saved = true
            replaced = nil
            problem = nil
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not save the details.")
        }
    }

    /// A draft like anything typed in the field: kept only when saved.
    private func generate() async {
        generating = true
        defer { generating = false }
        problem = nil
        // The summary should be of the words on the page, not the last save.
        guard await context.flush() else {
            problem = "Your latest words have not reached the server yet, so a summary would miss them."
            return
        }
        do {
            let view = try await session.client.summarize(sceneId: scene.id)
            replaced = summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : summary
            summary = view.summary
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not write a summary.")
        }
    }

    private func allowAndGenerate() async {
        do {
            session.replaceUser(try await session.client.allowSummaries())
            asking = false
            await generate()
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not turn them on.")
        }
    }
}

// MARK: - Proposed changes

/// Proposed edits, and what happens to them. Accepting applies the change on
/// the server, so the scene is read again afterwards rather than patched here.
private struct ChangesList: View {
    let scene: API.SceneWithContent
    let context: ToolContext

    @EnvironmentObject private var session: SessionStore
    @State private var changes: [API.TrackedChange] = []
    @State private var stale: [API.StaleChange] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var problem: String?
    @State private var proposing: WebEditorView.Selection?

    var body: some View {
        List {
            if let problem { PanelError(text: problem) }

            if !context.canSuggest {
                PanelMessage(text: "You can read what has been proposed here, not add to it.")
            } else {
                if let selection = context.selection, !selection.isEmpty {
                    Button("Suggest a change to “\(Self.short(selection.quote))”", systemImage: "pencil.line") {
                        proposing = selection
                    }
                } else {
                    PanelMessage(text: "Select a passage in the scene to suggest a change to it.")
                }
            }

            if context.writable && !changes.isEmpty {
                Section {
                    HStack {
                        Button("Accept all \(changes.count)") { Task { await resolveAll(accept: true) } }
                        Spacer()
                        Button("Reject all", role: .destructive) { Task { await resolveAll(accept: false) } }
                    }
                    .buttonStyle(.bordered)
                    .disabled(busy)
                }
            }

            if !stale.isEmpty {
                Section("\(stale.count) could not be placed and are still waiting") {
                    ForEach(stale, id: \.changeId) { Text($0.reason).font(.footnote) }
                }
            }

            if loaded && changes.isEmpty {
                PanelMessage(text: "No changes proposed.")
            }

            ForEach(changes, id: \.id) { change in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(Self.kindLabel(change.kind))
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                        if let note = change.note, !note.isEmpty {
                            Text(note).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if let quote = change.quote, !quote.isEmpty {
                        Text(quote)
                            .strikethrough()
                            .foregroundStyle(.red)
                            .accessibilityLabel("Was: \(quote)")
                    }
                    let replacement = Self.payloadText(change.payload)
                    if change.kind != .delete, !replacement.isEmpty {
                        Text(replacement)
                            .underline()
                            .foregroundStyle(.green)
                            .accessibilityLabel("Becomes: \(replacement)")
                    }
                    if context.writable {
                        HStack {
                            Button("Accept") { Task { await resolve(change, accept: true) } }
                            Button("Reject", role: .destructive) { Task { await resolve(change, accept: false) } }
                        }
                        .buttonStyle(.bordered)
                        .disabled(busy)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .task { await load() }
        .sheet(item: Binding(
            get: { proposing.map(ProposalTarget.init) },
            set: { if $0 == nil { proposing = nil } }
        )) { target in
            ProposeForm(scene: scene, selection: target.selection) {
                proposing = nil
                Task { await load() }
            }
        }
    }

    private struct ProposalTarget: Identifiable {
        let selection: WebEditorView.Selection
        var id: String { "\(selection.from)-\(selection.to)" }
    }

    static func short(_ quote: String) -> String {
        quote.count > 30 ? String(quote.prefix(30)) + "…" : quote
    }

    static func kindLabel(_ kind: API.ChangeKind) -> String {
        switch kind {
        case .replace: "Replace"
        case .insert: "Insert"
        case .delete: "Delete"
        case .format: "Format"
        }
    }

    /// The replacement is stored as JSON, so a plain string arrives quoted.
    /// Parsing it back is the difference between `untroubled` and `"untroubled"`.
    static func payloadText(_ payload: String?) -> String {
        guard let payload, payload != "null", !payload.isEmpty else { return "" }
        if let data = payload.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String {
            return parsed
        }
        return payload
    }

    private func load() async {
        do {
            changes = try await session.client.changes(sceneId: scene.id)
            problem = nil
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not load the proposals.")
        }
        loaded = true
    }

    /// The server is about to change the text: land the writer's own first, so
    /// the change is made to what they see, and nothing typed is lost.
    private func applying(_ work: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        guard await context.flush() else {
            problem = "Your latest words have not reached the server yet. Try again when they have."
            return
        }
        do {
            try await work()
            problem = nil
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not do that.")
        }
        await context.reload()
        await load()
    }

    private func resolve(_ change: API.TrackedChange, accept: Bool) async {
        await applying {
            _ = accept
                ? try await session.client.acceptChange(id: change.id)
                : try await session.client.rejectChange(id: change.id)
        }
    }

    private func resolveAll(accept: Bool) async {
        await applying {
            // Stale ones stay pending; saying which and why is the point of
            // refusing rather than guessing.
            stale = try await session.client.resolveAllChanges(sceneId: scene.id, accept: accept).stale
        }
    }
}

/// A proposal against the selected words.
private struct ProposeForm: View {
    let scene: API.SceneWithContent
    let selection: WebEditorView.Selection
    let onDone: () -> Void

    @EnvironmentObject private var session: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var replacement = ""
    @State private var note = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("The passage") { Text(selection.quote).italic() }
                Section {
                    TextField("Leave empty to suggest deleting it", text: $replacement, axis: .vertical)
                        .lineLimit(2...8)
                } header: {
                    Text("Replace with")
                }
                Section("Why") {
                    TextField("Optional", text: $note)
                }
                if let problem { PanelError(text: problem) }
            }
            .navigationTitle("Suggest a change")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Propose") { Task { await propose() } }.disabled(busy)
                }
            }
            .onAppear { replacement = selection.quote }
        }
        .presentationDetents([.medium, .large])
    }

    private func propose() async {
        busy = true
        defer { busy = false }
        do {
            // The hash is read fresh: it decides whether the proposal's
            // positions can be trusted later.
            let fresh = try await session.client.scene(id: scene.id)
            _ = try await session.client.proposeChange(
                sceneId: scene.id,
                from: selection.from,
                to: selection.to,
                quote: selection.quote,
                replacement: replacement,
                note: note.isEmpty ? nil : note,
                baseHash: fresh.contentHash
            )
            onDone()
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not propose that.")
        }
    }
}

// MARK: - History

/// The scene's own drafting history. Restoring is itself a save, so the text
/// being replaced is kept too, and a restore can be undone by restoring what
/// it superseded.
private struct HistoryList: View {
    let scene: API.SceneWithContent
    let context: ToolContext

    @EnvironmentObject private var session: SessionStore
    @State private var revisions: [API.SceneRevision] = []
    @State private var loaded = false
    @State private var expanded: String?
    @State private var preview: API.RevisionWithContent?
    @State private var restoring: API.SceneRevision?
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        List {
            if let problem { PanelError(text: problem) }
            if loaded && revisions.isEmpty {
                PanelMessage(text: "No checkpoints yet. One is kept every half minute while you write.")
            }
            ForEach(Array(revisions.enumerated()), id: \.element.id) { index, revision in
                DisclosureGroup(isExpanded: Binding(
                    get: { expanded == revision.id },
                    set: { open in
                        expanded = open ? revision.id : nil
                        if open { Task { await show(revision) } }
                    }
                )) {
                    if let preview, preview.id == revision.id {
                        RevisionDiff(blocks: preview.blocks)
                    } else {
                        ProgressView()
                    }
                    if context.writable {
                        Button("Restore this version") { restoring = revision }
                            .disabled(busy)
                    }
                } label: {
                    HStack {
                        Text(Self.when(revision.createdAt))
                        Spacer()
                        Text("\(revision.wordCount) words").foregroundStyle(.secondary)
                        if index == 0 {
                            Text("latest")
                                .font(.caption2)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    .font(.callout)
                }
            }
        }
        .task { await load() }
        .confirmationDialog(
            "Restore this version?",
            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
            titleVisibility: .visible,
            presenting: restoring
        ) { revision in
            Button("Restore") { Task { await restore(revision) } }
        } message: { _ in
            Text("The scene as it is now is kept as a checkpoint first, so you can come back to it.")
        }
    }

    static func when(_ iso: String) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = parser.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
        return date?.formatted(date: .abbreviated, time: .shortened) ?? iso
    }

    private func load() async {
        do {
            revisions = try await session.client.revisions(sceneId: scene.id)
            problem = nil
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not load the history.")
        }
        loaded = true
    }

    private func show(_ revision: API.SceneRevision) async {
        preview = nil
        preview = try? await session.client.revision(sceneId: scene.id, revisionId: revision.id)
    }

    private func restore(_ revision: API.SceneRevision) async {
        busy = true
        defer { busy = false }
        // Unsaved typing goes up first, as a checkpoint of its own: restoring
        // over words the server never saw would lose them for good.
        guard await context.flush() else {
            problem = "Your latest words have not reached the server yet. Try again when they have."
            return
        }
        do {
            _ = try await session.client.restoreRevision(sceneId: scene.id, revisionId: revision.id)
            problem = nil
            expanded = nil
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not restore that version.")
        }
        await context.reload()
        await load()
    }
}

/// What restoring a revision would change, paragraph by paragraph, against the
/// scene as it stands now.
private struct RevisionDiff: View {
    let blocks: [API.BlockDiff]

    var body: some View {
        let changed = blocks.filter { $0.kind != .unchanged }
        if changed.isEmpty {
            PanelMessage(text: "Identical to the scene as it stands.")
        } else {
            ForEach(Array(changed.enumerated()), id: \.offset) { _, block in
                Text(text(for: block)).font(.callout)
            }
        }
    }

    private func text(for block: API.BlockDiff) -> AttributedString {
        switch block.kind {
        case .modified:
            var out = AttributedString()
            for change in block.changes ?? [] {
                var part = AttributedString(change.value)
                switch change.op {
                case .insert:
                    part.foregroundColor = .green
                    part.underlineStyle = .single
                case .delete:
                    part.foregroundColor = .red
                    part.strikethroughStyle = .single
                default:
                    break
                }
                out += part
            }
            return out
        case .added:
            var part = AttributedString(block.after)
            part.foregroundColor = .green
            part.underlineStyle = .single
            return part
        case .removed:
            var part = AttributedString(block.before)
            part.foregroundColor = .red
            part.strikethroughStyle = .single
            return part
        default:
            var part = AttributedString(block.after)
            part.foregroundColor = .secondary
            return part
        }
    }
}
