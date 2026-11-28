import SwiftUI
import JustTypeKit

/// Words anywhere in the book's working text, best matches first.
///
/// Searched as the writer types, a moment after they stop, as on the web.
/// Choosing a result opens the scene with the words selected, so the hunt ends
/// with the caret where it was going anyway.
struct FindView: View {
    let context: ToolContext

    @EnvironmentObject private var session: SessionStore
    @State private var query = ""
    @State private var hits: [API.SceneHit]?
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            TextField("Find in this book…", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .accessibilityLabel("Find in the book")
                .padding(.horizontal)
                .padding(.vertical, 8)
            results
        }
        .onAppear { focused = true }
        .task(id: query) { await search() }
    }

    private var results: some View {
        List {
            if let problem {
                PanelError(text: problem)
            } else if let hits, hits.isEmpty {
                PanelMessage(text: "Nothing matches.")
            }
            ForEach(hits ?? [], id: \.sceneId) { hit in
                Button {
                    // The page takes the keyboard back, so the words found
                    // show as selected rather than hidden behind this field.
                    focused = false
                    context.openScene(hit.sceneId, query)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title(of: hit)).font(.headline)
                        Text(Self.snippet(hit.snippet))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the scene with the words selected.")
            }
        }
        .listStyle(.plain)
    }

    private func search() async {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else {
            hits = nil
            problem = nil
            return
        }
        // A moment after the last keystroke; a new one cancels this.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        do {
            let found = try await session.client.search(workId: context.workId, query: wanted)
            guard !Task.isCancelled else { return }
            hits = found
            problem = nil
        } catch {
            guard !Task.isCancelled else { return }
            problem = ToolProblem.message(error, fallback: "Could not search.")
        }
    }

    private func title(of hit: API.SceneHit) -> String {
        let trimmed = hit.title.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? context.name(ofScene: hit.sceneId) : trimmed
    }

    /// The server marks the matched words with U+0002 and U+0003. Bold, not
    /// colour alone, so the match stands out to everyone.
    static func snippet(_ raw: String) -> AttributedString {
        var out = AttributedString()
        var matched = false
        var run = ""
        func flush() {
            guard !run.isEmpty else { return }
            var part = AttributedString(run)
            if matched {
                part.inlinePresentationIntent = .stronglyEmphasized
                part.foregroundColor = .primary
            }
            out += part
            run = ""
        }
        for character in raw {
            switch character {
            case "\u{2}":
                flush()
                matched = true
            case "\u{3}":
                flush()
                matched = false
            default:
                run.append(character)
            }
        }
        flush()
        return out
    }
}
