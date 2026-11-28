import SwiftUI
import JustTypeKit

/// The mobile writing surface.
///
/// It edits the document, not a flattening of it: marks, headings, quotes and
/// lists all survive a round trip, because the thing doing the editing is the
/// same ProseMirror the browser runs. A scene written on the web opens here
/// and goes back with every mark intact — which is what 4.1 was for.
struct SceneEditorView: View {
    let sceneId: String
    let title: String
    /// False for someone on the book to read or suggest, or handed other
    /// chapters: the text opens without a caret rather than refusing saves.
    var editable = true
    /// Shared with the tools beside the page.
    @ObservedObject var state: EditorState
    let handle: EditorHandle
    @Binding var tool: EditorTool?
    @Binding var room: Bool
    @Binding var focusMode: Bool
    @Binding var typewriter: Bool

    @EnvironmentObject private var session: SessionStore
    @State private var scene: API.SceneWithContent?
    @State private var document = API.DocNode.empty
    @State private var words = 0
    @State private var activeMarks: Set<String> = []
    @State private var command: WebEditorView.Command?
    @State private var issued = 0
    @State private var problem: String?
    @State private var saveState: SaveState = .idle
    @State private var saveTask: Task<Void, Never>?
    /// The hash this document was built on top of, sent with every save so the
    /// server can refuse a write whose base has moved.
    @State private var baseHash: String?
    @State private var showConflict = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// The writing room's bar, brought down by a tap at the top edge.
    @State private var showRoomBar = false
    @State private var hideRoomBar: Task<Void, Never>?
    @State private var keyboardUp = false

    enum SaveState {
        case idle, dirty, saving, saved, queued, conflict

        var label: String {
            switch self {
            case .idle: ""
            case .dirty: "Unsaved"
            case .saving: "Saving…"
            case .saved: "Saved"
            // Not a failure. The words are on the phone and they will go up.
            case .queued: "Kept on this phone"
            case .conflict: "Changed elsewhere"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem, !room {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.yellow.opacity(0.15))
            }

            if !editable && !room {
                Label("Read only — this chapter is not yours to change.", systemImage: "lock")
                    .font(.footnote)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.secondary.opacity(0.1))
            }

            WebEditorView(
                document: document,
                command: command,
                editable: editable,
                onChange: { doc, count in
                    document = doc
                    words = count
                    scheduleSave()
                },
                onSelection: { selection in
                    activeMarks = selection.marks
                    state.selection = selection
                },
                onProblem: { problem = $0 },
                options: WebEditorView.Options(focus: focusMode, typewriter: typewriter, room: room),
                handle: handle,
                onKey: { key in
                    switch key {
                    case "room": room.toggle()
                    case "escape": if room { room = false }
                    case "find": if !room { tool = .find }
                    default: break
                    }
                }
            )

            // In the writing room the bar comes back only while the on-screen
            // keyboard is up: a hardware keyboard has the shortcuts.
            if editable && (!room || keyboardUp) {
                FormatBar(active: activeMarks) { send($0) }
            }
        }
        .overlay(alignment: .top) {
            if room { roomBar }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardUp = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardUp = false
        }
        .toolbar(room ? .hidden : .automatic, for: .navigationBar, .tabBar)
        .statusBarHidden(room)
        .persistentSystemOverlays(room ? .hidden : .automatic)
        #endif
        // The shortcuts a writer with a keyboard already has muscle memory
        // for. The web view swallows ⌘B itself when it has focus; these are
        // for the rest of the time, and for an iPad's Command key overlay.
        .background {
            VStack {
                Button("Bold") { send("bold") }.keyboardShortcut("b")
                Button("Italic") { send("italic") }.keyboardShortcut("i")
                Button("Underline") { send("underline") }.keyboardShortcut("u")
                Button("Save now") { Task { await save(createRevision: true) } }
                    .keyboardShortcut("s")
                Button("Find in the book") { tool = .find }
                    .keyboardShortcut("f")
                // The web's shortcut, for when the page does not have the keyboard.
                Button("Writing room") { room.toggle() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                if room {
                    Button("Leave the writing room") { room = false }
                        .keyboardShortcut(.escape, modifiers: [])
                }
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        // An untitled scene keeps the name it was opened under, "Scene 2".
        // The shared copy first: a rename in the outline lands there, and the
        // title follows it without the scene being read again.
        .navigationTitle(
            (state.scene?.id == sceneId ? state.scene?.title : scene?.title)
                .map { Naming.isUntitled($0) ? title : $0 } ?? title
        )
        .alert("This scene changed somewhere else", isPresented: $showConflict) {
            Button("Reload it") {
                Task {
                    await session.sync.discardMine(sceneId: sceneId)
                    await load()
                }
            }
            Button("Keep mine", role: .destructive) {
                Task {
                    // Rebase onto whatever the server has now, which is how a
                    // client says "I have seen theirs and still mean this".
                    let outcome = await session.sync.keepMine(sceneId: sceneId)
                    if case .saved(let hash) = outcome {
                        baseHash = hash
                        saveState = .saved
                    }
                    await session.refreshPendingCount()
                }
            }
        } message: {
            Text("Another device saved this scene while you were editing. Your text is still here until you choose.")
        }
        .toolbar {
            if !room {
                ToolbarItem(placement: .automatic) {
                    HStack(spacing: 10) {
                        Text("\(words) words")
                        Text(saveState.label)
                            .foregroundStyle(saveState == .conflict ? .orange : .secondary)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                ToolbarItemGroup(placement: .primaryAction) { toolButtons }
            }
        }
        .onAppear {
            state.flush = { await flush() }
            state.reload = { await load() }
        }
        .onChange(of: words) { state.words = words }
        .onChange(of: saveState) {
            state.saveLabel = saveState.label
            state.unsent = saveState == .queued || saveState == .conflict
        }
        .task { await load() }
        .onDisappear {
            saveTask?.cancel()
            if saveState == .dirty { Task { await save(createRevision: true) } }
        }
    }

    // MARK: - Tools

    private var assistantOn: Bool { session.features?.assistant ?? false }

    private func available(_ candidate: EditorTool) -> Bool {
        candidate != .assistant || assistantOn
    }

    private func choose(_ candidate: EditorTool) {
        if candidate == .room {
            room = true
        } else {
            tool = tool == candidate ? nil : candidate
        }
    }

    /// An iPad has room for the web's six buttons; a phone gets them in More.
    @ViewBuilder
    private var toolButtons: some View {
        if sizeClass == .regular {
            ForEach(EditorTool.allCases.filter(available)) { candidate in
                Button {
                    choose(candidate)
                } label: {
                    Label(candidate.title, systemImage: candidate.icon)
                }
                .disabled(candidate == .scene && scene == nil)
                .accessibilityHint(candidate.hint)
                .accessibilityAddTraits(tool == candidate ? .isSelected : [])
                .accessibilityIdentifier("tool.\(candidate.rawValue)")
            }
            Menu {
                roomMenu
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .accessibilityIdentifier("tool.more")
        } else {
            Menu {
                ForEach(EditorTool.allCases.filter(available)) { candidate in
                    Button {
                        choose(candidate)
                    } label: {
                        Label(candidate.title, systemImage: candidate.icon)
                    }
                    .disabled(candidate == .scene && scene == nil)
                }
                Divider()
                Toggle("Focus on the paragraph", isOn: $focusMode)
                Toggle("Typewriter scrolling", isOn: $typewriter)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .accessibilityIdentifier("tool.more")
        }
    }

    /// The web's View menu: the room, and the two ways of writing in it.
    @ViewBuilder
    private var roomMenu: some View {
        Button {
            room = true
        } label: {
            Label("Writing room", systemImage: EditorTool.room.icon)
        }
        .keyboardShortcut("f", modifiers: [.command, .shift])
        Toggle("Focus on the paragraph", isOn: $focusMode)
        Toggle("Typewriter scrolling", isOn: $typewriter)
    }

    /// The writing room's one control. Out of the way until a tap at the top
    /// edge brings it down; always there for VoiceOver, which cannot tap a
    /// strip it cannot see. The words' safety is never hidden.
    @ViewBuilder
    private var roomBar: some View {
        let visible = showRoomBar || voiceOver
        VStack(spacing: 6) {
            if visible {
                HStack(spacing: 12) {
                    Text("\(words) words")
                    if !saveState.label.isEmpty { Text(saveState.label) }
                    Spacer()
                    Button {
                        room = false
                    } label: {
                        Label("Leave the writing room", systemImage: "arrow.down.right.and.arrow.up.left")
                            .labelStyle(.iconOnly)
                            .padding(8)
                    }
                    .accessibilityLabel("Leave the writing room")
                    .accessibilityIdentifier("room.leave")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .background(.thinMaterial, in: Capsule())
                .padding(.horizontal)
                .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                // A strip to tap, not a control to look at.
                Color.clear
                    .frame(height: 28)
                    .contentShape(Rectangle())
                    .onTapGesture { revealRoomBar() }
                    .accessibilityHidden(true)
            }
            if saveState == .queued || saveState == .conflict {
                Label(saveState.label, systemImage: saveState == .conflict ? "exclamationmark.triangle" : "icloud.slash")
                    .font(.caption)
                    .foregroundStyle(saveState == .conflict ? .orange : .secondary)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(.thinMaterial, in: Capsule())
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(.yellow.opacity(0.2), in: Capsule())
            }
        }
        .padding(.top, 4)
        .animation(.easeOut(duration: 0.2), value: visible)
    }

    private func revealRoomBar() {
        showRoomBar = true
        hideRoomBar?.cancel()
        hideRoomBar = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            showRoomBar = false
        }
    }

    /// Lands unsaved typing now, as a checkpoint. False when the words are
    /// still only on this device, or the scene changed elsewhere.
    private func flush() async -> Bool {
        guard editable else { return true }
        saveTask?.cancel()
        if saveState == .dirty || saveState == .saving || saveState == .queued {
            await save(createRevision: true)
        }
        return saveState == .saved || saveState == .idle
    }

    private func send(_ name: String) {
        // The shortcuts outlive the format bar; a command is an edit.
        guard editable else { return }
        issued += 1
        command = WebEditorView.Command(name: name, issue: issued)
    }

    private func load() async {
        // Through the sync engine, so an unsent edit wins over the server's
        // older copy — handing a writer their own work back, undone, is the
        // worst thing an offline mode can do.
        guard let loaded = await session.sync.scene(id: sceneId) else { return }
        scene = loaded.scene
        state.scene = loaded.scene
        baseHash = loaded.scene.contentHash
        document = loaded.scene.content
        words = loaded.scene.content.wordCount
        saveState = await session.sync.pending(for: sceneId) == nil ? .idle : .queued
        // The state is the work's, and still says what the last scene said.
        state.words = words
        state.saveLabel = saveState.label
        state.unsent = saveState == .queued
        await session.refreshPendingCount()
        // So "start writing" comes back here, and the widget knows whose
        // words it is counting.
        await session.publishWritingSnapshot(
            lastScene: (
                id: loaded.scene.id,
                title: Naming.isUntitled(loaded.scene.title) ? title : loaded.scene.title,
                workId: loaded.scene.workId
            )
        )
    }

    /// Debounced autosave, with a checkpoint revision when the writer pauses.
    private func scheduleSave() {
        guard scene != nil, editable else { return }
        saveState = .dirty
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            await save(createRevision: false)
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            await save(createRevision: true)
        }
    }

    private func save(createRevision: Bool) async {
        guard let scene, editable else { return }
        saveState = .saving
        let outcome = await session.sync.save(
            sceneId: scene.id,
            content: document,
            baseHash: baseHash,
            createRevision: createRevision
        )
        switch outcome {
        case .saved(let hash):
            baseHash = hash
            saveState = .saved
            await session.publishWritingSnapshot()
        case .queued:
            saveState = .queued
        case .conflict:
            // Not a failure to retry: retrying unchanged can only fail again.
            saveState = .conflict
            showConflict = true
        }
        await session.refreshPendingCount()
    }
}

/// The formatting a thumb can reach.
///
/// Deliberately short. A phone is where a writer adds a line on a train, not
/// where they lay out a book, and a row of twenty buttons would cost more
/// screen than the paragraph it is formatting.
private struct FormatBar: View {
    let active: Set<String>
    let send: (String) -> Void

    private static let buttons: [(name: String, icon: String, label: String)] = [
        ("bold", "bold", "Bold"),
        ("italic", "italic", "Italic"),
        ("underline", "underline", "Underline"),
        ("h2", "textformat.size", "Heading"),
        ("quote", "text.quote", "Quote"),
        ("bullet", "list.bullet", "List"),
        // A phone has no ⌘Z, and shaking it at a paragraph is not a design.
        ("undo", "arrow.uturn.backward", "Undo"),
        ("redo", "arrow.uturn.forward", "Redo"),
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.buttons, id: \.name) { button in
                Button {
                    send(button.name)
                } label: {
                    Image(systemName: button.icon)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(active.contains(button.name) ? Color.accentColor.opacity(0.18) : .clear)
                }
                .accessibilityLabel(button.label)
                .accessibilityIdentifier("format.\(button.name)")
            }
        }
        .buttonStyle(.plain)
        .background(.thinMaterial)
        .overlay(alignment: .top) { Divider() }
    }
}
