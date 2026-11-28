import SwiftUI
import JustTypeKit

/// What this draft still owes.
///
/// A review ends with forty notes and no plan; this is the step between. Tasks
/// for the scene open now come first, because that is the work in front of
/// the writer. Ticking one off is the whole point, so it is one tap.
struct TasksView: View {
    let context: ToolContext

    @EnvironmentObject private var session: SessionStore
    @State private var tasks: [API.TaskView] = []
    @State private var loaded = false
    @State private var showDone = false
    @State private var draft = ""
    @State private var forThisScene = true
    @State private var problem: String?
    @State private var editing: API.TaskView?
    @State private var editText = ""
    @State private var dropping: API.TaskView?

    private var canKeep: Bool { context.outline?.canKeepTasks ?? true }
    private var sceneId: String? { context.scene?.id }

    private var open: [API.TaskView] { tasks.filter { $0.state == API.TaskState.open.rawValue } }
    private var done: [API.TaskView] { tasks.filter { $0.state == API.TaskState.done.rawValue } }
    private var here: [API.TaskView] { open.filter { $0.sceneId != nil && $0.sceneId == sceneId } }
    private var elsewhere: [API.TaskView] { open.filter { $0.sceneId == nil || $0.sceneId != sceneId } }

    var body: some View {
        List {
            if let problem { PanelError(text: problem) }

            if canKeep {
                Section {
                    HStack {
                        TextField("Chapter two needs to be colder", text: $draft)
                            .onSubmit { Task { await add() } }
                            .submitLabel(.done)
                            .accessibilityLabel("New task")
                        Button("Add") { Task { await add() } }
                            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if context.scene != nil {
                        Toggle("For this scene", isOn: $forThisScene)
                            .font(.callout)
                    }
                }
            } else {
                PanelMessage(text: "You can read this list, not change it.")
            }

            if loaded && tasks.isEmpty {
                PanelMessage(text: "Nothing on the list. Notes you accept from a review land here.")
            }

            if !here.isEmpty {
                Section("In this scene") { ForEach(here, id: \.id, content: row) }
            }
            if !elsewhere.isEmpty {
                Section(here.isEmpty ? "\(open.count) to do" : "Elsewhere") {
                    ForEach(elsewhere, id: \.id, content: row)
                }
            }
            Section {
                Button(showDone ? "Hide finished" : "Show finished") { showDone.toggle() }
                    .font(.callout)
                if showDone {
                    ForEach(done, id: \.id, content: row)
                }
            } header: {
                if showDone && !done.isEmpty { Text("Done") }
            }
        }
        .task(id: showDone) { await load() }
        .alert("Edit task", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Task", text: $editText)
            Button("Save") {
                if let task = editing { Task { await rename(task) } }
            }
            Button("Cancel", role: .cancel) { editing = nil }
        }
        .confirmationDialog(
            "Drop this task?",
            isPresented: Binding(get: { dropping != nil }, set: { if !$0 { dropping = nil } }),
            titleVisibility: .visible,
            presenting: dropping
        ) { task in
            Button("Drop", role: .destructive) { Task { await remove(task) } }
        } message: { task in
            Text(task.body)
        }
    }

    @ViewBuilder
    private func row(_ task: API.TaskView) -> some View {
        let finished = task.state == API.TaskState.done.rawValue
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Button {
                    Task { await toggle(task) }
                } label: {
                    Image(systemName: finished ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(finished ? Color.accentColor : .secondary)
                        .imageScale(.large)
                }
                .buttonStyle(.plain)
                .disabled(!canKeep)
                .accessibilityLabel(finished ? "Done" : "Not done")
                .accessibilityHint(finished ? "Marks it as still to do." : "Marks it as done.")

                Text(task.body)
                    .strikethrough(finished)
                    .foregroundStyle(finished ? .secondary : .primary)
            }
            if let quote = task.source?.quote ?? task.quote, !quote.isEmpty {
                Text(quote)
                    .font(.footnote)
                    .italic()
                    .foregroundStyle(.secondary)
                    .padding(.leading, 34)
            }
            HStack(spacing: 12) {
                if let source = task.source {
                    Text("from \(source.author.displayName)")
                }
                if let target = task.sceneId, target != sceneId {
                    Button("Go to \(context.name(ofScene: target))") {
                        context.openScene(target, nil)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.leading, 34)
        }
        .swipeActions(edge: .trailing) {
            if canKeep {
                Button("Drop", systemImage: "trash", role: .destructive) {
                    dropping = task
                }
                Button("Edit", systemImage: "pencil") {
                    editText = task.body
                    editing = task
                }
            }
        }
        .contextMenu {
            if canKeep {
                Button("Edit", systemImage: "pencil") {
                    editText = task.body
                    editing = task
                }
                Button("Drop", systemImage: "trash", role: .destructive) {
                    dropping = task
                }
            }
        }
    }

    private func load() async {
        do {
            tasks = try await session.client.tasks(workId: context.workId, includeDone: showDone)
            problem = nil
        } catch {
            problem = ToolProblem.message(error, fallback: "Could not load the list.")
        }
        loaded = true
    }

    private func perform(_ work: () async throws -> Void, failing: String) async {
        do {
            try await work()
            problem = nil
        } catch {
            problem = ToolProblem.message(error, fallback: failing)
        }
        await load()
    }

    private func add() async {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        await perform({
            _ = try await session.client.createTask(
                workId: context.workId,
                body: body,
                sceneId: forThisScene ? sceneId : nil
            )
            draft = ""
        }, failing: "Could not add that.")
    }

    private func toggle(_ task: API.TaskView) async {
        let next: API.TaskState = task.state == API.TaskState.done.rawValue ? .open : .done
        await perform({ _ = try await session.client.updateTask(id: task.id, state: next) },
                      failing: "Could not change that.")
    }

    private func rename(_ task: API.TaskView) async {
        let body = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        editing = nil
        guard !body.isEmpty, body != task.body else { return }
        await perform({ _ = try await session.client.updateTask(id: task.id, body: body) },
                      failing: "Could not change that.")
    }

    /// Asked first: a swipe on glass is easier to make by accident than a
    /// click on the web, and a dropped task cannot be brought back.
    private func remove(_ task: API.TaskView) async {
        await perform({ try await session.client.removeTask(id: task.id) }, failing: "Could not drop that.")
    }
}
