import SwiftUI
import JustTypeKit

/// The tools beside the page: the web editor's toolbar, in its order and under
/// its names, so a writer moving between a laptop and a tablet finds each one
/// where they left it.
///
/// On an iPad they are buttons in the editor's toolbar and open as a sidebar,
/// so the page stays in view and can still be typed in. On an iPhone there is
/// no room for six buttons, and they live in the More menu and open as sheets.
public enum EditorTool: String, CaseIterable, Identifiable, Sendable {
    case find, notebook, tasks, assistant, room, scene

    public var id: String { rawValue }

    /// What the button is called, and what VoiceOver reads first.
    var title: String {
        switch self {
        case .find: "Find in the book"
        case .notebook: "Notebook"
        case .tasks: "To do"
        case .assistant: "Writing assistant"
        case .room: "Writing room"
        case .scene: "About this scene"
        }
    }

    /// The rest of the web's tooltip, read after the name.
    var hint: String {
        switch self {
        case .find: "Search every scene in this book."
        case .notebook: "Characters, places and continuity notes."
        case .tasks: "What this draft still owes."
        case .assistant: "Continue, rewrite, proofread or ask."
        case .room: "Nothing but the words."
        case .scene: "Details, proposed changes, history."
        }
    }

    var icon: String {
        switch self {
        case .find: "magnifyingglass"
        case .notebook: "book.closed"
        case .tasks: "checklist"
        case .assistant: "sparkles"
        case .room: "arrow.up.left.and.arrow.down.right"
        case .scene: "info.circle"
        }
    }

    /// The writing room is a way of looking at the page, not a panel beside it.
    var isPanel: Bool { self != .room }
}

/// The open scene as the editor holds it, shared with the tools beside it.
///
/// Owned by the work rather than the editor: an iPad builds a new editor for
/// every scene it opens, and a panel that went with it would forget a search
/// the moment one of its results was opened.
@MainActor
final class EditorState: ObservableObject {
    @Published var scene: API.SceneWithContent?
    @Published var selection: WebEditorView.Selection?
    @Published var words = 0
    /// "Saved", "Kept on this phone" — what the toolbar says about the words.
    @Published var saveLabel = ""
    /// The words are not on the server: shown even in the writing room.
    @Published var unsent = false
    /// Set by the editor showing now. They answer for whichever scene is open.
    var flush: () async -> Bool = { true }
    var reload: () async -> Void = {}
}

/// What a tool's panel knows about the editor it sits beside.
///
/// A value rather than the editor itself: the panels ask for what they need —
/// open that scene, save now, read the page again — and the editor decides how.
struct ToolContext {
    let workId: String
    let outline: API.OutlineResponse?
    /// The scene open now, as last loaded. Nil while it loads.
    let scene: API.SceneWithContent?
    /// What the writer has selected, if anything.
    let selection: WebEditorView.Selection?
    let handle: EditorHandle
    /// Whether this person may change the open scene's text.
    let writable: Bool
    /// A phone: panels are sheets, and opening a scene from one closes it.
    let compact: Bool
    /// Opens a scene, and finds these words in it when there are some.
    let openScene: (_ sceneId: String, _ find: String?) -> Void
    /// Lands unsaved typing on the server. False when it could not — offline,
    /// or the scene changed elsewhere — and whatever was about to happen to the
    /// text on the server should wait.
    let flush: () async -> Bool
    /// Reads the scene again after the server changed its text.
    let reload: () async -> Void
    /// The scene's card changed: its summary, point of view and the rest.
    let sceneUpdated: (API.Scene) -> Void

    /// "Scene 2" for an untitled scene, as the outline shows it.
    func name(ofScene sceneId: String) -> String {
        guard let outline else { return "Scene" }
        for chapter in outline.chapters {
            if let index = chapter.scenes.firstIndex(where: { $0.id == sceneId }) {
                let scene = chapter.scenes[index]
                return Naming.scene(scene.title, number: index + 1, role: chapter.role)
            }
        }
        return "Scene"
    }

    var canSuggest: Bool {
        guard let scene else { return false }
        return outline?.canSuggest(chapterId: scene.chapterId) ?? true
    }
}

/// Says what went wrong in words a writer can act on. Losing the connection
/// is the common case, and it is not a failure of theirs or of their words.
enum ToolProblem {
    static func message(_ error: Error, fallback: String = "That did not work.") -> String {
        if let api = error as? APIError {
            if case .transport = api {
                return "This needs a connection. Your writing is safe on this device."
            }
            return api.errorDescription ?? fallback
        }
        return error.localizedDescription.isEmpty ? fallback : error.localizedDescription
    }
}

/// One tool's panel, with its title and a way to close it.
///
/// In a sheet it has a navigation bar of its own. In the iPad's column it
/// draws its own header instead: a navigation stack inside the page pushed
/// onto the desk's stack is one SwiftUI does not support, and it took the whole
/// book off the screen.
struct ToolPanel: View {
    let tool: EditorTool
    let context: ToolContext
    /// A column beside the page rather than a sheet over it.
    var embedded = false
    let close: () -> Void

    @EnvironmentObject private var session: SessionStore

    var body: some View {
        if embedded {
            VStack(spacing: 0) {
                HStack {
                    Text(tool.title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    closeButton
                }
                .padding(.horizontal)
                .padding(.vertical, 12)
                Divider()
                content
            }
            .background(Color(white: 0.5, opacity: 0.04))
        } else {
            NavigationStack {
                content
                    .navigationTitle(tool.title)
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { closeButton }
                    }
            }
        }
    }

    private var closeButton: some View {
        Button("Close \(tool.title)", systemImage: "xmark", action: close)
            .labelStyle(.iconOnly)
            .keyboardShortcut(.cancelAction)
    }

    @ViewBuilder
    private var content: some View {
        switch tool {
        case .find:
            FindView(context: context)
        case .notebook:
            NotebookView(context: context)
        case .tasks:
            TasksView(context: context)
        case .assistant:
            AssistantView(context: context)
        case .scene:
            if context.scene != nil {
                SceneInfoView(context: context)
            } else {
                ContentUnavailableView("Open a scene to see about it", systemImage: "info.circle")
            }
        case .room:
            EmptyView()
        }
    }
}

/// A message in place of a list: nothing yet, nothing found, or no connection.
struct PanelMessage: View {
    let text: String
    var systemImage: String?

    var body: some View {
        Group {
            if let systemImage {
                Label(text, systemImage: systemImage)
            } else {
                Text(text)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An error under a form, said once and announced.
struct PanelError: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .foregroundStyle(.orange)
            .accessibilityAddTraits(.isStaticText)
            .onAppear {
                #if os(iOS)
                    UIAccessibility.post(notification: .announcement, argument: text)
                #endif
            }
    }
}
