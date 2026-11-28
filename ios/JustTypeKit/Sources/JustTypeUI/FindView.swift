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
    /// Where the writer is among the matches in the open scene, once they
    /// step through them: "2 of 5", or that there are none here.
    @State private var position: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                TextField("Find in this book…", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Find in the book")
                    // Return steps to the next match in the open scene, as find
                    // does everywhere; ⇧Return to the one before.
                    .onSubmit {
                        step(backwards: false)
                        focused = true
                    }
                Button { step(backwards: true) } label: {
                    Image(systemName: "chevron.up").frame(minWidth: 30, minHeight: 30)
                }
                .accessibilityLabel("Previous match in this scene")
                .keyboardShortcut(.return, modifiers: [.shift])
                .disabled(empty)
                Button { step(backwards: false) } label: {
                    Image(systemName: "chevron.down").frame(minWidth: 30, minHeight: 30)
                }
                .accessibilityLabel("Next match in this scene")
                .disabled(empty)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal)
            .padding(.top, 8)
            if let position {
                Text(position)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.top, 4)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            Spacer().frame(height: 8)
            results
        }
        .onAppear { focused = true }
        .task(id: query) {
            position = nil
            await search()
        }
    }

    private var empty: Bool { query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The next or previous match in the scene open now.
    private func step(backwards: Bool) {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return }
        Task {
            if let found = await context.handle.findNext(wanted, backwards: backwards) {
                position = "\(found.index + 1) of \(found.count) in this scene"
            } else {
                position = "Not in this scene"
            }
            #if os(iOS)
                if let position { UIAccessibility.post(notification: .announcement, argument: position) }
            #endif
        }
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
