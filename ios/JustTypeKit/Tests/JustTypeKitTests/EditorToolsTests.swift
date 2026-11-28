import XCTest
@testable import JustTypeKit
@testable import JustTypeUI

/// The editor's tools (epic #94): what each one decides without a server or
/// a screen — who may use it, how a search reaches the server, and how a
/// proofread is shown.
final class EditorToolsTests: XCTestCase {
    // MARK: - Proofread diff, the web's `wordDiff`

    func testSplitsLikeJavaScript() {
        // "a b".split(/(\s+)/) and friends, as the browser gives them.
        XCTAssertEqual(WordDiff.pieces("a b"), ["a", " ", "b"])
        XCTAssertEqual(WordDiff.pieces(" a"), ["", " ", "a"])
        XCTAssertEqual(WordDiff.pieces("a "), ["a", " ", ""])
        XCTAssertEqual(WordDiff.pieces(""), [""])
        XCTAssertEqual(WordDiff.pieces("a  b\nc"), ["a", "  ", "b", "\n", "c"])
    }

    func testProofreadShowsWhatChanged() {
        let parts = WordDiff.diff("Their going too the shop.", "They're going to the shop.")
        XCTAssertEqual(parts, [
            .init(.del, "Their"), .init(.add, "They're"),
            .init(.same, " going "),
            .init(.del, "too"), .init(.add, "to"),
            .init(.same, " the shop."),
        ])
    }

    func testNothingCorrectedIsAllTheSame() {
        XCTAssertEqual(WordDiff.diff("As it was.", "As it was."), [.init(.same, "As it was.")])
    }

    func testDiffPutsBackBothSides() throws {
        let before = "The rain had stopped, but the street was still wet."
        let after = "The rain stopped; the street stayed wet and bright."
        let parts = try XCTUnwrap(WordDiff.diff(before, after))
        XCTAssertEqual(parts.filter { $0.kind != .add }.map(\.text).joined(), before)
        XCTAssertEqual(parts.filter { $0.kind != .del }.map(\.text).joined(), after)
    }

    func testTooLongToCompareIsShownWhole() {
        let long = Array(repeating: "word", count: 2_100).joined(separator: " ")
        XCTAssertNil(WordDiff.diff(long, long + " more"))
    }

    // MARK: - Search reaches the server as a query

    func testSearchWordsStayOneQueryValue() {
        let client = APIClient(
            baseURL: URL(string: "https://example.test/api")!,
            tokens: TokenManager(store: MemoryTokenStore())
        )
        let value = APIClient.queryValue("salt & pepper? 100% #1 a+b=c")
        let url = client.url(for: "works/w1/search?q=\(value)")
        XCTAssertEqual(url.path, "/api/works/w1/search")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(items?.count, 1)
        XCTAssertEqual(items?.first?.name, "q")
        XCTAssertEqual(items?.first?.value, "salt & pepper? 100% #1 a+b=c")
    }

    // MARK: - Who may use what, as the web decides it

    private func outline(role: String, chapters: [String]? = nil) throws -> API.OutlineResponse {
        var access: [String: Any] = [
            "role": role, "creator": false,
            "owner": ["id": "u1", "displayName": "Owner"],
        ]
        if let chapters { access["chapterIds"] = chapters }
        let json: [String: Any] = [
            "id": "w1", "title": "Book", "kind": "novel", "status": "draft", "ownerId": "u1",
            "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z",
            "wordCount": 0, "chapters": [], "access": access,
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(API.OutlineResponse.self, from: data)
    }

    func testOwnerMayDoEverything() throws {
        let book = try outline(role: "owner")
        XCTAssertTrue(book.canWrite(chapterId: "c1"))
        XCTAssertTrue(book.canSuggest(chapterId: "c1"))
        XCTAssertTrue(book.canKeepTasks)
        XCTAssertTrue(book.canKeepNotebook)
        XCTAssertTrue(book.isOwner)
    }

    func testWriterHandedSomeChaptersSuggestsOnlyThere() throws {
        let book = try outline(role: "writer", chapters: ["c1"])
        XCTAssertTrue(book.canWrite(chapterId: "c1"))
        XCTAssertFalse(book.canWrite(chapterId: "c2"))
        XCTAssertTrue(book.canSuggest(chapterId: "c1"))
        XCTAssertFalse(book.canSuggest(chapterId: "c2"))
        XCTAssertTrue(book.canKeepNotebook)
        XCTAssertFalse(book.isOwner)
    }

    func testEditorProposesButDoesNotWrite() throws {
        let book = try outline(role: "editor")
        XCTAssertFalse(book.canWrite(chapterId: "c1"))
        XCTAssertTrue(book.canSuggest(chapterId: "c1"))
        XCTAssertTrue(book.canKeepTasks)
        XCTAssertFalse(book.canKeepNotebook)
    }

    func testReaderOnlyReads() throws {
        let book = try outline(role: "reader")
        XCTAssertFalse(book.canWrite(chapterId: "c1"))
        XCTAssertFalse(book.canSuggest(chapterId: "c1"))
        XCTAssertFalse(book.canKeepTasks)
        XCTAssertFalse(book.canKeepNotebook)
    }

    func testOnlyWritersOfTheWholeBookAddChapters() throws {
        XCTAssertTrue(try outline(role: "owner").canShape)
        XCTAssertTrue(try outline(role: "writer").canShape)
        XCTAssertFalse(try outline(role: "writer", chapters: ["c1"]).canShape)
        XCTAssertFalse(try outline(role: "editor").canShape)
        XCTAssertFalse(try outline(role: "reader").canShape)
    }

    // MARK: - Renaming a scene (#93), by the web's rules

    func testRenameKeepsWhatWasTyped() {
        XCTAssertEqual(Naming.renamed(typed: "  The Arrival ", shown: "Scene 3", current: ""), "The Arrival")
        XCTAssertEqual(Naming.renamed(typed: "Landfall", shown: "The Arrival", current: "The Arrival"), "Landfall")
    }

    func testEmptiedGoesBackToItsNumber() {
        XCTAssertEqual(Naming.renamed(typed: "   ", shown: "The Arrival", current: "The Arrival"), "")
    }

    func testLeftAsShownChangesNothing() {
        // The default it was shown as is not a name to save.
        XCTAssertNil(Naming.renamed(typed: "Scene 3", shown: "Scene 3", current: ""))
        XCTAssertNil(Naming.renamed(typed: "The Arrival", shown: "The Arrival", current: "The Arrival"))
        XCTAssertNil(Naming.renamed(typed: "", shown: "Scene 3", current: ""))
    }

    // MARK: - Search snippets

    func testSnippetMarksBecomeBold() {
        let snippet = FindView.snippet("the \u{2}lantern\u{3} swung")
        XCTAssertEqual(String(snippet.characters), "the lantern swung")
        let bold = snippet.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
        XCTAssertEqual(bold.count, 1)
        XCTAssertEqual(bold.first.map { String(snippet[$0.range].characters) }, "lantern")
    }

    // MARK: - Tools, in the web's order

    func testToolsAreInTheWebsOrder() {
        XCTAssertEqual(EditorTool.allCases, [.find, .notebook, .tasks, .assistant, .room, .scene])
        XCTAssertFalse(EditorTool.room.isPanel)
        XCTAssertTrue(EditorTool.allCases.filter { $0 != .room }.allSatisfy(\.isPanel))
    }
}
