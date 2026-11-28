import SwiftUI
import JustTypeKit

/// A work: its outline, and whatever scene is open.
///
/// It is pushed onto the desk's `NavigationStack`, so it cannot be a
/// `NavigationSplitView`: SwiftUI does not support one inside a stack, and on
/// a phone it drew an empty page. A phone pushes the scene onto the same stack;
/// an iPad (regular width) keeps the outline beside the page, so a writer can
/// see where they are in the book while they work on a paragraph of it.
struct WorkView: View {
    let workId: String
    let title: String

    @EnvironmentObject private var session: SessionStore
    @State private var outline: API.OutlineResponse?
    @State private var selected: API.Scene?
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// The open scene as the editor holds it, for the tools beside it.
    @StateObject private var editorState = EditorState()
    @State private var handle = EditorHandle()
    /// The tool open beside the page, kept across scenes as the web keeps it.
    @State private var tool: EditorTool?
    /// The writing room: nothing on screen but the words.
    @State private var room = false
    /// Kept on the device, as the web keeps them in the browser.
    @AppStorage("editor.focusMode") private var focusMode = false
    @AppStorage("editor.typewriter") private var typewriter = false
    /// The scene being renamed, and the name being typed for it.
    @State private var renaming: API.Scene?
    @State private var newName = ""
    /// Something the outline could not do — add a chapter, rename a scene.
    @State private var outlineProblem: String?

    var body: some View {
        Group {
            if sizeClass == .regular {
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        // The page keeps a readable width: with a panel open on an
                        // iPad in portrait, the outline steps aside rather than
                        // leaving the paragraph a word or two wide.
                        if !room && (tool?.isPanel != true || geometry.size.width >= 320 + 360 + 480) {
                            outlineList
                                .frame(width: 320)
                            Divider()
                        }
                        detail
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if let open = tool, open.isPanel {
                            Divider()
                            ToolPanel(tool: open, context: context, embedded: true) { tool = nil }
                                .frame(width: 360)
                                .transition(.move(edge: .trailing))
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: tool)
                }
            } else {
                outlineList
                    .navigationDestination(item: $selected) { scene in
                        editor(for: scene)
                            .toolPanel(tool: $tool, context: context)
                    }
            }
        }
        .task { await load() }
        .task { await session.loadFeatures() }
        // Keyboard shortcuts, for an iPad with a keyboard attached. Moving
        // between scenes without reaching for the screen is most of what makes
        // one usable for a day's work — in the writing room too, where the
        // outline is put away.
        .background {
            VStack {
                Button("Next scene") { step(1) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Button("Previous scene") { step(-1) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                if outline?.canShape == true {
                    Button("Add chapter") { Task { await addChapter() } }
                        .keyboardShortcut("n", modifiers: [.command, .shift])
                }
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        .onChange(of: room) {
            // The room is the page alone; a panel beside it is not.
            if room { tool = nil }
            #if os(iOS)
                UIAccessibility.post(
                    notification: .announcement,
                    argument: room ? "Writing room. Nothing but the words." : "Left the writing room."
                )
            #endif
        }
        // No scene, no room: it is a way of looking at one.
        .onChange(of: selected) { if selected == nil { room = false } }
    }

    /// What the tools are told about the editor, built fresh each time either
    /// changes.
    private var context: ToolContext {
        let scene = editorState.scene
        return ToolContext(
            workId: workId,
            outline: outline,
            scene: scene?.id == selected?.id ? scene : nil,
            selection: editorState.selection,
            handle: handle,
            writable: scene.map { outline?.canWrite(chapterId: $0.chapterId) ?? true } ?? false,
            compact: sizeClass != .regular,
            openScene: { id, find in open(sceneId: id, find: find) },
            flush: { await editorState.flush() },
            reload: { await editorState.reload() },
            sceneUpdated: { updated in
                editorState.scene?.summary = updated.summary
                editorState.scene?.pov = updated.pov
                editorState.scene?.location = updated.location
                editorState.scene?.storyDate = updated.storyDate
                Task { await load() }
            }
        )
    }

    /// Opens a scene from a tool — a search result, a task — and finds the
    /// words in it when there are some. On a phone the panel is a sheet over
    /// the page, so it gets out of the way.
    private func open(sceneId: String, find: String?) {
        guard let target = scenes.first(where: { $0.id == sceneId }) else { return }
        if sizeClass != .regular { tool = nil }
        if target.id == selected?.id {
            if let find { Task { await handle.selectText(find) } }
        } else {
            if let find { handle.findWhenLoaded(find) }
            selected = target
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let selected {
            editor(for: selected)
        } else {
            ContentUnavailableView(
                "Pick a scene",
                systemImage: "text.alignleft",
                description: Text("Or add one. A chapter with nothing in it is still a plan.")
            )
        }
    }

    private func editor(for scene: API.Scene) -> some View {
        SceneEditorView(
            sceneId: scene.id,
            title: name(of: scene),
            editable: outline?.canWrite(chapterId: scene.chapterId) ?? true,
            state: editorState,
            handle: handle,
            tool: $tool,
            room: $room,
            focusMode: $focusMode,
            typewriter: $typewriter
        )
        .id(scene.id)
    }

    /// A new scene is untitled — shown as "Scene 3" for where it falls — rather
    /// than asked for a name, so adding one never stops the writing; it opens
    /// straight away.
    private func addScene(to chapter: API.OutlineChapter) async {
        guard let created = try? await session.client.createScene(chapterId: chapter.id, title: "")
        else { return }
        await load()
        selected = created
    }

    /// A new chapter is untitled too — "Chapter 4" — and opens on a first
    /// scene, so the writer lands on a page rather than on an empty heading.
    /// Adding one needs the network, as adding a scene does.
    private func addChapter() async {
        let chapter: API.Chapter
        do {
            chapter = try await session.client.createChapter(workId: workId, title: "")
        } catch {
            outlineProblem = ToolProblem.message(error, fallback: "Could not add a chapter.")
            return
        }
        // A chapter and its first scene are one step to the writer: if the
        // scene cannot be made, the chapter is taken back rather than left
        // half-made in the outline.
        do {
            let scene = try await session.client.createScene(chapterId: chapter.id, title: "")
            await load()
            selected = scene
        } catch {
            try? await session.client.deleteChapter(id: chapter.id)
            await load()
            outlineProblem = ToolProblem.message(error, fallback: "Could not add a chapter.")
        }
    }

    /// The web's rules for a scene's name. Trimmed; left as the default it was
    /// shown as ("Scene 3"), or emptied, it stays untitled; unchanged, nothing
    /// is sent.
    private func rename(_ scene: API.Scene, to typed: String) async {
        guard let next = Naming.renamed(typed: typed, shown: name(of: scene), current: scene.title)
        else { return }
        do {
            let updated = try await session.client.updateScene(id: scene.id, title: next)
            if selected?.id == scene.id {
                selected = updated
                // The open editor shows the new name without reloading — the
                // caret and anything unsaved stay where they are.
                editorState.scene?.title = updated.title
            }
            await load()
        } catch {
            outlineProblem = ToolProblem.message(error, fallback: "Could not rename that scene.")
        }
    }

    /// A scene's title, or "Scene 2" for where it sits in its chapter.
    private func name(of scene: API.Scene) -> String {
        guard Naming.isUntitled(scene.title) else { return scene.title }
        let chapter = outline?.chapters.first(where: { $0.id == scene.chapterId })
        let siblings = chapter?.scenes ?? []
        let number = (siblings.firstIndex(where: { $0.id == scene.id }) ?? siblings.count) + 1
        return Naming.scene(scene.title, number: number, role: chapter?.role ?? "chapter")
    }

    private var outlineList: some View {
        List {
            if let outline {
                let names = Naming.chapters(outline.chapters.map { ($0.title, $0.role) })
                ForEach(Array(outline.chapters.enumerated()), id: \.element.id) { chapterIndex, chapter in
                    Section {
                        ForEach(Array(chapter.scenes.enumerated()), id: \.element.id) { sceneIndex, scene in
                            Button {
                                selected = scene
                            } label: {
                                HStack {
                                    Text(Naming.scene(scene.title, number: sceneIndex + 1, role: chapter.role))
                                        .foregroundStyle(Naming.isUntitled(scene.title) ? .secondary : .primary)
                                        .italic(Naming.isUntitled(scene.title))
                                    Spacer()
                                    Text("\(scene.wordCount)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if sizeClass != .regular {
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(
                                sizeClass == .regular && selected?.id == scene.id
                                    ? Color.accentColor.opacity(0.15) : nil
                            )
                            // A long press, a right-click, or VoiceOver's actions:
                            // one menu for all three, with room for more later.
                            .contextMenu {
                                if outline.canWrite(chapterId: chapter.id) {
                                    Button("Rename", systemImage: "pencil") { startRenaming(scene) }
                                }
                            }
                            .accessibilityActions {
                                if outline.canWrite(chapterId: chapter.id) {
                                    Button("Rename") { startRenaming(scene) }
                                }
                            }
                        }
                        Button {
                            Task { await addScene(to: chapter) }
                        } label: {
                            Label("Add scene", systemImage: "plus")
                                .font(.footnote)
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text(names[chapterIndex])
                            if let badge = Naming.roleBadge(chapter.role) {
                                Text(badge)
                                    .font(.caption2)
                                    .textCase(nil)
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(.quaternary, in: Capsule())
                                    .accessibilityLabel("Role: \(badge)")
                            }
                        }
                    }
                }
                // After the last chapter's "Add scene": where the next chapter goes.
                if outline.canShape {
                    Section {
                        Button {
                            Task { await addChapter() }
                        } label: {
                            Label("Add chapter", systemImage: "plus")
                                .font(.footnote)
                        }
                        .accessibilityIdentifier("outline.addChapter")
                    }
                }
            } else {
                ProgressView()
            }
        }
        .sheet(item: $renaming) { scene in
            RenameSceneSheet(shown: name(of: scene), name: $newName) {
                renaming = nil
                Task { await rename(scene, to: newName) }
            } cancel: {
                renaming = nil
            }
        }
        .alert("That did not work", isPresented: Binding(
            get: { outlineProblem != nil },
            set: { if !$0 { outlineProblem = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(outlineProblem ?? "")
        }
        .navigationTitle(outline?.title ?? title)
        .toolbar {
            NavigationLink {
                BookDetailsView(workId: workId)
            } label: {
                Label("Publishing details", systemImage: "info.circle")
            }
            NavigationLink {
                VersionsView(workId: workId)
            } label: {
                Label("Versions", systemImage: "clock.arrow.circlepath")
            }
        }
        .refreshable { await load() }
    }

    private func startRenaming(_ scene: API.Scene) {
        // The name as it is shown, selected, so typing replaces it and
        // emptying it goes back to the number — as on the web.
        newName = name(of: scene)
        renaming = scene
    }

    /// Scenes in reading order, which is the order the keyboard walks them in.
    private var scenes: [API.Scene] {
        (outline?.chapters ?? []).flatMap(\.scenes)
    }

    private func step(_ by: Int) {
        guard !scenes.isEmpty else { return }
        guard let current = selected.flatMap({ chosen in scenes.firstIndex(where: { $0.id == chosen.id }) })
        else {
            selected = scenes.first
            return
        }
        let next = current + by
        guard scenes.indices.contains(next) else { return }
        selected = scenes[next]
    }

    private func load() async {
        outline = await session.sync.outline(workId: workId)?.outline
    }
}

extension View {
    /// The open tool as a sheet over the page, for a phone — or wherever there
    /// is no room for a column beside it. An iPad lays the column out itself:
    /// an inspector inside a pushed page took the page off the stack with it.
    func toolPanel(tool: Binding<EditorTool?>, context: ToolContext) -> some View {
        sheet(item: Binding(
            get: { tool.wrappedValue?.isPanel == true ? tool.wrappedValue : nil },
            set: { if $0 == nil { tool.wrappedValue = nil } }
        )) { open in
            ToolPanel(tool: open, context: context) { tool.wrappedValue = nil }
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
    }
}

/// The editor on its own, as "start writing" opens it: no outline beside it,
/// but the same tools and the same room. Opening another scene from a tool
/// opens it here.
struct StandaloneSceneEditor: View {
    let sceneId: String
    let title: String

    @EnvironmentObject private var session: SessionStore
    @StateObject private var editorState = EditorState()
    @State private var handle = EditorHandle()
    @State private var tool: EditorTool?
    @State private var room = false
    @State private var outline: API.OutlineResponse?
    /// The scene showing now: the one asked for, until a tool opens another.
    @State private var openId: String?
    @AppStorage("editor.focusMode") private var focusMode = false
    @AppStorage("editor.typewriter") private var typewriter = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var current: String { openId ?? sceneId }

    var body: some View {
        SceneEditorView(
            sceneId: current,
            title: current == sceneId ? title : name(of: current),
            editable: editable,
            state: editorState,
            handle: handle,
            tool: $tool,
            room: $room,
            focusMode: $focusMode,
            typewriter: $typewriter
        )
        .id(current)
        .toolPanel(tool: $tool, context: context)
        .task(id: editorState.scene?.workId) {
            guard let workId = editorState.scene?.workId, outline?.id != workId else { return }
            outline = await session.sync.outline(workId: workId)?.outline
        }
        .task { await session.loadFeatures() }
        .onChange(of: room) { if room { tool = nil } }
    }

    private var editable: Bool {
        guard let chapterId = editorState.scene?.chapterId else { return true }
        return outline?.canWrite(chapterId: chapterId) ?? true
    }

    private func name(of id: String) -> String {
        for chapter in outline?.chapters ?? [] {
            if let index = chapter.scenes.firstIndex(where: { $0.id == id }) {
                return Naming.scene(chapter.scenes[index].title, number: index + 1, role: chapter.role)
            }
        }
        return "Scene"
    }

    private var context: ToolContext {
        let scene = editorState.scene?.id == current ? editorState.scene : nil
        return ToolContext(
            workId: scene?.workId ?? outline?.id ?? "",
            outline: outline,
            scene: scene,
            selection: editorState.selection,
            handle: handle,
            writable: scene != nil && editable,
            compact: sizeClass != .regular,
            openScene: { id, find in
                if sizeClass != .regular { tool = nil }
                if id == current {
                    if let find { Task { await handle.selectText(find) } }
                } else {
                    if let find { handle.findWhenLoaded(find) }
                    openId = id
                }
            },
            flush: { await editorState.flush() },
            reload: { await editorState.reload() },
            sceneUpdated: { updated in
                editorState.scene?.summary = updated.summary
                editorState.scene?.pov = updated.pov
                editorState.scene?.location = updated.location
                editorState.scene?.storyDate = updated.storyDate
            }
        )
    }
}

/// A scene's name, to change. The whole name is selected when it opens, so
/// typing replaces it; Return saves, Escape or Cancel leaves it as it was.
private struct RenameSceneSheet: View {
    let shown: String
    @Binding var name: String
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SelectedTextField(placeholder: shown, text: $name, onSubmit: save)
                        .accessibilityLabel("Scene name")
                } footer: {
                    Text("Leave it empty to go back to its number.")
                }
            }
            .navigationTitle("Rename scene")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Rename", action: save)
                }
            }
        }
        .presentationDetents([.height(220)])
    }
}

#if os(iOS)
    /// A text field that takes the keyboard and selects all it holds as soon as
    /// it is on screen. SwiftUI's own focus could not be made to do either
    /// reliably in a sheet; UIKit's first responder can.
    struct SelectedTextField: UIViewRepresentable {
        let placeholder: String
        @Binding var text: String
        let onSubmit: () -> Void

        func makeUIView(context: Context) -> UITextField {
            let field = UITextField()
            field.placeholder = placeholder
            field.text = text
            field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true
            field.returnKeyType = .done
            field.clearButtonMode = .whileEditing
            field.delegate = context.coordinator
            field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
            context.coordinator.focus(field)
            return field
        }

        func updateUIView(_ field: UITextField, context: Context) {
            context.coordinator.parent = self
            if field.text != text { field.text = text }
        }

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        final class Coordinator: NSObject, UITextFieldDelegate {
            var parent: SelectedTextField

            init(_ parent: SelectedTextField) { self.parent = parent }

            /// Tried until the field is in a window and has the keyboard: a
            /// sheet is still arriving when the field is made.
            func focus(_ field: UITextField, attempt: Int = 0) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak field] in
                    guard let field else { return }
                    if field.window != nil, field.becomeFirstResponder() {
                        field.selectAll(nil)
                    } else if attempt < 20 {
                        self.focus(field, attempt: attempt + 1)
                    }
                }
            }

            @objc func changed(_ field: UITextField) {
                parent.text = field.text ?? ""
            }

            func textFieldShouldReturn(_ field: UITextField) -> Bool {
                parent.onSubmit()
                return false
            }
        }
    }
#else
    struct SelectedTextField: View {
        let placeholder: String
        @Binding var text: String
        let onSubmit: () -> Void

        var body: some View {
            TextField(placeholder, text: $text).onSubmit(onSubmit)
        }
    }
#endif
