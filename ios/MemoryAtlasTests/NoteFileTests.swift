import XCTest
@testable import MemoryAtlas

/// The phone and the Mac (atlas.py) share one file format; these pin it down.
@MainActor
final class NoteFileTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Vault")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Memories"), withIntermediateDirectories: true)
    }

    /// A file exactly as atlas.py writes it: front matter, then the id marker, then the text, then the links block.
    private let macFile = """
    ---
    name: ask-dont-guess
    description: The user wants questions
    ---
    <!-- memory-atlas:eyJpZCI6ICJuLTdlODIyODA0MDZjOWU3IiwgInRpdGxlIjogImFzay1kb250LWd1ZXNzIiwgImtpbmQiOiAibWVtb3J5In0 -->
    Ask first.

    <!-- memory-atlas-links:start -->
    - [[../Rules/global-rules-live-0dd8f1|Global rules (live)]]
    <!-- memory-atlas-links:end -->

    """

    func testParsesWhatTheMacWrites() {
        let url = dir.appendingPathComponent("Memories/ask-dont-guess-06c9e7.md")
        let n = NoteFile.parse(macFile, url: url, vault: dir, modified: .now)
        XCTAssertEqual(n.id, "n-7e82280406c9e7")
        XCTAssertEqual(n.title, "ask-dont-guess")
        XCTAssertEqual(n.kind, .memory)
        XCTAssertEqual(n.body, "---\nname: ask-dont-guess\ndescription: The user wants questions\n---\nAsk first.")
        XCTAssertEqual(n.related.map(\.target), ["../Rules/global-rules-live-0dd8f1"])
        XCTAssertEqual(n.excerpt, "The user wants questions")
    }

    func testRenderRoundTripsAndKeepsMarkerAfterFrontMatter() {
        let url = dir.appendingPathComponent("Memories/ask-dont-guess-06c9e7.md")
        let n = NoteFile.parse(macFile, url: url, vault: dir, modified: .now)
        let text = NoteFile.render(n, links: [], at: url, vault: dir)
        XCTAssertTrue(text.hasPrefix("---\nname: ask-dont-guess\ndescription: The user wants questions\n---\n<!-- memory-atlas:"))
        XCTAssertTrue(text.hasSuffix("<!-- memory-atlas-links:start -->\n<!-- memory-atlas-links:end -->\n"))
        let back = NoteFile.parse(text, url: url, vault: dir, modified: .now)
        XCTAssertEqual([back.id, back.title, back.body], [n.id, n.title, n.body])
    }

    func testSlugAndPathMatchAtlasPy() {
        XCTAssertEqual(NoteFile.slug("Tell Haya to take care of herself"), "tell-haya-to-take-care-of-herself")
        XCTAssertEqual(NoteFile.slug("Global rules (live)"), "global-rules-live")
        XCTAssertEqual(NoteFile.slug("!!!"), "memory")
        XCTAssertEqual(NoteFile.relativePath(from: dir.appendingPathComponent("Memories"), to: dir.appendingPathComponent("Rules/x")), "../Rules/x")
    }

    func testSaveLinkDeleteAndRestore() throws {
        let vault = Vault()
        vault.open(at: dir)
        let a = try vault.save(id: nil, title: "Keeper", kind: .memory, body: "stays", connect: [])
        let b = try vault.save(id: nil, title: "Doomed", kind: .rule, body: "goes [[Keeper]]", connect: ["Keeper"])
        XCTAssertEqual(b.url.path, dir.appendingPathComponent("Rules/doomed-\(b.id.suffix(6)).md").path)
        XCTAssertEqual(vault.neighbours(of: a.id).map(\.id), [b.id])

        try vault.delete(b)
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.url.path))
        XCTAssertEqual(vault.trash.map(\.id), [b.id])
        vault.open(at: dir)  // a fresh scan must not pick the trashed file up as a memory
        XCTAssertNil(vault.byID[b.id])

        let back = try vault.restore(vault.trashed(id: b.id)!)
        XCTAssertEqual(back.url.path, b.url.path)
        vault.open(at: dir)
        XCTAssertEqual(vault.neighbours(of: a.id).map(\.id), [b.id])
        XCTAssertTrue(vault.trash.isEmpty)
    }

    func testCaptureGoesToNamedNoteOrToday() throws {
        let vault = Vault()
        vault.open(at: dir)
        try vault.save(id: nil, title: "watchlist", kind: .personal, body: "Shows:\n- [ ] Bleach\n\nMore later.", connect: [])
        let w = try vault.capture("Watchlist: Frieren")
        XCTAssertTrue(w.body.contains("- [ ] Bleach\n- [ ] Frieren\n\nMore later."))
        let d = try vault.capture("call the bank")
        XCTAssertEqual(d.title, Vault.stamp("yyyy-MM-dd"))
        XCTAssertTrue(d.body.contains("call the bank"))
        let ticked = try vault.toggleTask(vault.byID[w.id]!, line: 2)
        XCTAssertTrue(ticked.body.contains("- [x] Frieren"))
    }
}
