import Foundation

/// The editor's tools: what the web's toolbar reaches, beside the page.
///
/// Every one of these needs the server. Writing does not — that goes through
/// the sync engine — but searching a book or asking the assistant is a question
/// only the server can answer, so these call the client directly and a caller
/// says plainly when there is no connection.
public extension APIClient {
    /// Escapes a value for a query string, including the characters that would
    /// otherwise end it (`&`, `=`, `+`, `#`).
    static func queryValue(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#?")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// What this server can do: the assistant, and summaries.
    func features() async throws -> API.Features {
        try await send("GET", "features")
    }

    // MARK: - Find

    /// Words anywhere in the work's working text, best matches first.
    func search(workId: String, query: String) async throws -> [API.SceneHit] {
        try await send("GET", "works/\(workId)/search?q=\(Self.queryValue(query))")
    }

    // MARK: - About this scene

    /// The card behind the scene. Each one given is saved; nil leaves it alone.
    func updateSceneDetails(
        id: String,
        summary: String? = nil,
        pov: String? = nil,
        location: String? = nil,
        storyDate: String? = nil
    ) async throws -> API.Scene {
        struct Body: Encodable {
            let summary: String?
            let pov: String?
            let location: String?
            let storyDate: String?
        }
        return try await send(
            "PATCH", "scenes/\(id)",
            body: Body(summary: summary, pov: pov, location: location, storyDate: storyDate)
        )
    }

    /// Turns summaries on for this writer; they send the scene to Anthropic.
    func allowSummaries() async throws -> API.User {
        try await send("POST", "me/summaries", body: [String: String]())
    }

    func summarize(sceneId: String) async throws -> API.SummaryView {
        try await send("POST", "scenes/\(sceneId)/summary", body: [String: String]())
    }

    func revisions(sceneId: String) async throws -> [API.SceneRevision] {
        try await send("GET", "scenes/\(sceneId)/revisions")
    }

    func revision(sceneId: String, revisionId: String) async throws -> API.RevisionWithContent {
        try await send("GET", "scenes/\(sceneId)/revisions/\(revisionId)")
    }

    func changes(sceneId: String, state: API.ChangeState = .pending) async throws -> [API.TrackedChange] {
        try await send("GET", "scenes/\(sceneId)/changes?state=\(state.rawValue)")
    }

    /// A proposal against the selected words: to replace them, or with an
    /// empty replacement to delete them.
    func proposeChange(
        sceneId: String,
        from: Int,
        to: Int,
        quote: String,
        replacement: String,
        note: String?,
        baseHash: String
    ) async throws -> API.TrackedChange {
        struct Body: Encodable {
            let kind: String
            let anchorFrom: Int
            let anchorTo: Int
            let quote: String
            let payload: String
            let note: String?
            let baseHash: String
        }
        let deleting = replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return try await send(
            "POST", "scenes/\(sceneId)/changes",
            body: Body(
                kind: deleting ? API.ChangeKind.delete.rawValue : API.ChangeKind.replace.rawValue,
                anchorFrom: from, anchorTo: to, quote: quote,
                payload: replacement, note: note, baseHash: baseHash
            )
        )
    }

    func acceptChange(id: String) async throws -> API.ResolveResponse {
        try await send("POST", "changes/\(id)/accept", body: [String: String]())
    }

    func rejectChange(id: String) async throws -> API.ResolveResponse {
        try await send("POST", "changes/\(id)/reject", body: [String: String]())
    }

    /// Every pending proposal in the scene at once. Those that can no longer be
    /// placed stay pending, and come back as `stale` with the reason.
    func resolveAllChanges(sceneId: String, accept: Bool) async throws -> API.BulkResolveResponse {
        try await send(
            "POST", "scenes/\(sceneId)/changes/resolve",
            body: ["action": accept ? "accept" : "reject"]
        )
    }

    // MARK: - Notebook

    func notebook(workId: String) async throws -> [API.EntryView] {
        try await send("GET", "works/\(workId)/notebook")
    }

    func sketchTemplates() async throws -> [API.SketchTemplate] {
        try await send("GET", "notebook/templates")
    }

    func createEntry(
        workId: String,
        kind: API.NotebookKind,
        name: String,
        summary: String?,
        templateId: String?
    ) async throws -> API.EntryView {
        struct Body: Encodable {
            let kind: String
            let name: String
            let summary: String?
            let templateId: String?
        }
        return try await send(
            "POST", "works/\(workId)/notebook",
            body: Body(kind: kind.rawValue, name: name, summary: summary, templateId: templateId)
        )
    }

    func updateEntry(
        id: String,
        summary: String?,
        body: String?,
        fields: [API.SketchField]
    ) async throws -> API.EntryView {
        struct Body: Encodable {
            let summary: String?
            let body: String?
            let fields: [API.SketchField]
        }
        return try await send("PATCH", "notebook/\(id)", body: Body(summary: summary, body: body, fields: fields))
    }

    func removeEntry(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "notebook/\(id)")
    }

    /// One kind's entries in this order; any left out follow, as they were.
    func reorderEntries(workId: String, kind: API.NotebookKind, ids: [String]) async throws -> [API.EntryView] {
        struct Body: Encodable {
            let kind: String
            let ids: [String]
        }
        return try await send("POST", "works/\(workId)/notebook/reorder", body: Body(kind: kind.rawValue, ids: ids))
    }

    func link(entryId: String, sceneId: String) async throws -> API.EntryView {
        try await send("POST", "notebook/\(entryId)/links", body: ["sceneId": sceneId])
    }

    func unlink(entryId: String, sceneId: String) async throws -> API.EntryView {
        try await send("DELETE", "notebook/\(entryId)/links/\(sceneId)")
    }

    // MARK: - To do

    /// Open tasks, or with `includeDone` the finished ones too.
    func tasks(workId: String, includeDone: Bool = false) async throws -> [API.TaskView] {
        try await send("GET", "works/\(workId)/tasks?state=\(includeDone ? "all" : "open")")
    }

    func createTask(workId: String, body: String, sceneId: String?) async throws -> API.TaskView {
        struct Body: Encodable {
            let body: String
            let sceneId: String?
        }
        return try await send("POST", "works/\(workId)/tasks", body: Body(body: body, sceneId: sceneId))
    }

    func updateTask(id: String, body: String? = nil, state: API.TaskState? = nil) async throws -> API.TaskView {
        struct Body: Encodable {
            let body: String?
            let state: String?
        }
        return try await send("PATCH", "tasks/\(id)", body: Body(body: body, state: state?.rawValue))
    }

    func removeTask(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "tasks/\(id)")
    }

    // MARK: - Writing assistant

    /// Turns the assistant on for this writer; it sends what they hand it to
    /// Anthropic, and only when they ask.
    func allowAssistant() async throws -> API.User {
        try await send("POST", "me/assistant", body: [String: String]())
    }

    func assist(sceneId: String, request: API.AssistRequest) async throws -> API.AssistView {
        try await send("POST", "scenes/\(sceneId)/assist", body: request)
    }
}
