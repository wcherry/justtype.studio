import SwiftUI
import JustTypeKit

/// The writing assistant: Claude, asked to continue from the cursor, rewrite
/// or proofread the selected passage, or answer a question about it.
///
/// Off until the writer turns it on, and the panel says what that means first.
/// What comes back is shown here, and goes into the scene only when the writer
/// puts it there — as one step, so Undo takes it out again.
struct AssistantView: View {
    let context: ToolContext

    /// Rewrites a writer reaches for often enough to be a tap. The web's list.
    static let rewrites: [(label: String, instruction: String)] = [
        ("Tighter", "Tighten it: cut what is not pulling its weight, keep everything that is."),
        ("More vivid", "Make it more vivid and concrete: sharper sensory detail, stronger verbs."),
        ("Plainer", "Make it plainer and clearer, without losing the voice."),
        ("More tension", "Raise the tension."),
        ("Vary the rhythm", "Vary the length and rhythm of the sentences."),
        ("Show, don’t tell", "Show rather than tell: turn stated feelings into action, detail and dialogue."),
    ]

    struct Result: Equatable {
        let task: API.AssistTask
        let instruction: String
        let text: String
        let model: String
        let range: EditorHandle.Range
        /// For a proofread: what the passage was, to show what changed.
        let passage: String
    }

    @EnvironmentObject private var session: SessionStore
    @State private var busy: API.AssistTask?
    @State private var running: Task<Void, Never>?
    @State private var result: Result?
    @State private var problem: String?
    /// The suggestion could not go where it was meant to: the text moved on.
    @State private var misplaced = false
    @State private var instruction = ""
    @State private var question = ""
    @State private var copied = false

    private var allowed: Bool { session.user?.assistantAllowedAt != nil }
    private var hasSelection: Bool { !(context.selection?.isEmpty ?? true) }

    var body: some View {
        Form {
            if !(session.features?.assistant ?? false) {
                PanelMessage(text: "This server does not have the writing assistant.")
            } else if !allowed {
                consent
            } else if context.scene == nil {
                PanelMessage(text: "Open a scene to use the assistant.")
            } else if !context.writable {
                PanelMessage(text: "The assistant works on scenes you can change.")
            } else {
                tools
            }
        }
    }

    // MARK: Consent

    @ViewBuilder
    private var consent: some View {
        Section {
            Text("""
            The writing assistant is Claude, a model Anthropic runs. It can continue from the \
            cursor, rewrite or proofread a passage, or answer a question about it. Turning it on \
            means that what you hand it — the passage you select, or the scene up to the cursor, \
            with some of the scene around it — is sent to Anthropic when you ask, and only then.
            """)
            Text("""
            What it writes is a suggestion. Nothing goes into your manuscript unless you put it \
            there, and you can take it out again with Undo.
            """)
            Text("This is separate from summaries. You can turn it off again in Settings.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if let problem { PanelError(text: problem) }
        Section {
            Button("Turn on the writing assistant") {
                Task {
                    do {
                        session.replaceUser(try await session.client.allowAssistant())
                        problem = nil
                    } catch {
                        problem = ToolProblem.message(error, fallback: "Could not turn it on.")
                    }
                }
            }
        }
    }

    // MARK: Tools

    @ViewBuilder
    private var tools: some View {
        Section("At the cursor") {
            Button(busy == .continue ? "Writing on…" : "Continue from here") { run(.continue) }
                .disabled(busy != nil)
        }

        Section {
            if !hasSelection {
                Text("Select a passage in the scene to rewrite or proofread it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button(busy == .proofread ? "Proofreading…" : "Proofread") { run(.proofread) }
                .disabled(!hasSelection || busy != nil)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(Self.rewrites, id: \.label) { preset in
                        Button(preset.label) {
                            instruction = preset.instruction
                            run(.rewrite, preset.instruction)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!hasSelection || busy != nil)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Rewrite it")
            TextField(
                "Or say how: “in her voice, not his”, “less formal”, “cut to half”…",
                text: $instruction, axis: .vertical
            )
            .lineLimit(1...4)
            .onChange(of: instruction) { if instruction.count > 500 { instruction = String(instruction.prefix(500)) } }
            Button(busy == .rewrite ? "Rewriting…" : "Rewrite") {
                run(.rewrite, instruction.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .disabled(!hasSelection || instruction.trimmingCharacters(in: .whitespaces).isEmpty || busy != nil)
        } header: {
            Text("The selected passage")
        }

        Section("Ask") {
            TextField(
                hasSelection ? "About the selected passage: “does this drag?”"
                    : "About this scene: “a name for the innkeeper?”",
                text: $question, axis: .vertical
            )
            .lineLimit(1...4)
            .onChange(of: question) { if question.count > 500 { question = String(question.prefix(500)) } }
            Button(busy == .ask ? "Thinking…" : "Ask") {
                run(.ask, question.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || busy != nil)
        }

        if busy != nil {
            Section {
                HStack {
                    ProgressView()
                    Spacer()
                    Button("Cancel", role: .cancel) {
                        running?.cancel()
                        busy = nil
                    }
                }
            }
        }

        if let problem {
            Section {
                PanelError(text: problem)
                if misplaced, let result, result.task != .ask {
                    Button("Insert at the cursor instead") { Task { await insertAtCaret(result) } }
                }
            }
        }

        if let result { resultView(result) }
    }

    @ViewBuilder
    private func resultView(_ result: Result) -> some View {
        let unchanged = result.task == .proofread
            && result.passage.trimmingCharacters(in: .whitespacesAndNewlines)
                == result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        Section {
            if unchanged {
                Text("Nothing to correct.").foregroundStyle(.secondary)
            } else if result.task == .proofread, let parts = WordDiff.diff(result.passage, result.text) {
                Text(Self.render(parts))
            } else {
                Text(result.text).textSelection(.enabled)
            }
            Text("Suggested by \(result.model). Nothing has changed in your scene.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if result.task != .ask && !unchanged {
                Button(result.task == .continue ? "Insert at the cursor" : "Replace the passage") {
                    Task { await apply(result) }
                }
            }
            HStack {
                Button(copied ? "Copied" : "Copy") { copy(result.text) }
                if result.task != .proofread {
                    Spacer()
                    Button("Try again") {
                        Task {
                            // Asked again of the same passage, wherever the selection is now.
                            await context.handle.select(from: result.range.from, to: result.range.to)
                            run(result.task, result.instruction)
                        }
                    }
                    .disabled(busy != nil)
                }
                Spacer()
                Button("Discard", role: .destructive) { self.result = nil }
            }
            .buttonStyle(.borderless)
        } header: {
            Text("Suggestion")
        }
        .accessibilityElement(children: .contain)
    }

    /// Added words underlined and green, removed ones struck through and red:
    /// never colour alone.
    static func render(_ parts: [WordDiff.Part]) -> AttributedString {
        var out = AttributedString()
        for part in parts {
            var piece = AttributedString(part.text)
            switch part.kind {
            case .same:
                break
            case .add:
                piece.foregroundColor = .green
                piece.underlineStyle = .single
            case .del:
                piece.foregroundColor = .red
                piece.strikethroughStyle = .single
            }
            out += piece
        }
        return out
    }

    // MARK: Asking

    private func run(_ task: API.AssistTask, _ said: String = "") {
        guard let scene = context.scene else { return }
        running?.cancel()
        busy = task
        problem = nil
        misplaced = false
        result = nil
        copied = false
        running = Task {
            defer { if !Task.isCancelled { busy = nil } }
            guard let taken = await context.handle.snapshot() else {
                problem = "The editor is not ready."
                return
            }
            do {
                let view = try await session.client.assist(
                    sceneId: scene.id,
                    request: API.AssistRequest(
                        after: taken.after,
                        before: taken.before,
                        instruction: said,
                        selection: task == .continue ? "" : taken.selection,
                        task: task
                    )
                )
                guard !Task.isCancelled else { return }
                result = Result(
                    task: task,
                    instruction: said,
                    text: view.text,
                    model: view.model,
                    // Continuing writes at the caret, and leaves a selection alone.
                    range: task == .continue
                        ? EditorHandle.Range(from: taken.range.to, to: taken.range.to, original: "")
                        : taken.range,
                    passage: taken.selection
                )
                #if os(iOS)
                    UIAccessibility.post(notification: .announcement, argument: "Suggestion ready.")
                #endif
            } catch {
                guard !Task.isCancelled else { return }
                problem = ToolProblem.message(error, fallback: "The assistant could not answer that.")
            }
        }
    }

    private func apply(_ result: Result) async {
        if let reason = await context.handle.apply(result.text, at: result.range, continuing: result.task == .continue) {
            problem = reason
            misplaced = true
        } else {
            self.result = nil
            problem = nil
        }
    }

    /// The words it was written for have gone; put it where the writer is now.
    private func insertAtCaret(_ result: Result) async {
        guard let now = await context.handle.snapshot() else { return }
        let caret = EditorHandle.Range(from: now.range.to, to: now.range.to, original: "")
        if let reason = await context.handle.apply(result.text, at: caret, continuing: true) {
            problem = reason
        } else {
            self.result = nil
            problem = nil
            misplaced = false
        }
    }

    private func copy(_ text: String) {
        #if os(iOS)
            UIPasteboard.general.string = text
        #else
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        #endif
        copied = true
    }
}
