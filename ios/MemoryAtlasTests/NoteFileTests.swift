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

    /// The same cases atlas.py is tested on, so the phone and the Mac sort a note alike.
    func testSorterMatchesTheMac() throws {
        struct Case: Decodable { let why: String; let notes: [[String]]; let title: String; let expect: String? }
        struct Group: Decodable { let why: String; let unsorted: [[String]]; let title: String; let expect: Expect?
            struct Expect: Decodable { let name: String, ids: [String]
                init(from d: Decoder) throws { var c = try d.unkeyedContainer(); name = try c.decode(String.self); ids = try c.decode([String].self) } }
        }
        struct Cases: Decodable { let sort: [Case]; let group: [Group] }
        let file = try XCTUnwrap(Bundle(for: NoteFileTests.self).url(forResource: "sorter_cases", withExtension: "json"))
        let cases = try JSONDecoder().decode(Cases.self, from: Data(contentsOf: file))
        for c in cases.sort {
            XCTAssertEqual(Sorter.collection(for: c.title, among: c.notes.map { ($0[0], $0[1]) }), c.expect, c.why)
        }
        for c in cases.group {
            let got = Sorter.group(c.title, unsorted: c.unsorted.map { ($0[0], $0[1]) })
            XCTAssertEqual(got?.name, c.expect?.name, c.why); XCTAssertEqual(got?.ids, c.expect?.ids, c.why)
        }
    }

    func testNewNotesSortThemselvesAndKeepTheirCollection() throws {
        let vault = Vault()
        vault.open(at: dir)
        let a = try vault.capture("watch naruto")
        let b = try vault.capture("watch one piece\nafter work")
        XCTAssertEqual([a.kind, b.kind], [.personal, .personal])
        XCTAssertEqual([a.collection, b.collection], ["Watch list", "Watch list"])
        XCTAssertEqual(b.body, "after work\n")
        XCTAssertEqual(vault.collections.map(\.name), ["Watch list"])
        // The collection is in the file, so the Mac (and a reload) sees it.
        vault.open(at: dir)
        XCTAssertEqual(vault.byID[a.id]?.collection, "Watch list")
        // Moving teaches the sorter; editing the text keeps the note where it is; "" is Unsorted.
        for n in [a, b] { try vault.move(vault.byID[n.id]!, to: "Anime") }
        XCTAssertEqual(try vault.capture("watch frieren").collection, "Anime")
        XCTAssertEqual(try vault.update(vault.byID[a.id]!, body: "edited").collection, "Anime")
        XCTAssertNil(try vault.move(vault.byID[a.id]!, to: "").collection)
        XCTAssertNil(try vault.capture("random thought").collection)
        // Nothing fits, so sharing a word with an Unsorted note starts a collection for both; the sort pass sorts what fits.
        let love = try vault.save(id: nil, title: "I love haya", kind: .personal, body: "", connect: [], collection: "")
        let old = try vault.save(id: nil, title: "watchlist", kind: .personal, body: "", connect: [], collection: "")
        try vault.move(vault.byID[a.id]!, to: "Watch list")
        XCTAssertEqual(try vault.capture("haya is cool").collection, "Haya")
        XCTAssertEqual(vault.byID[love.id]?.collection, "Haya")
        XCTAssertEqual(try vault.sortUnsorted(), 1)
        XCTAssertEqual(vault.byID[old.id]?.collection, "Watch list")
        XCTAssertNil(try vault.save(id: nil, title: "watch this", kind: .memory, body: "", connect: []).collection)
        XCTAssertThrowsError(try vault.capture("  "))
        // Links and tasks still work on a note made this way.
        let more = try vault.link(vault.byID[b.id]!, to: [a, a])
        XCTAssertEqual(vault.connected(more).map(\.id), [a.id])
        XCTAssertEqual(vault.byID[b.id]?.collection, "Anime")
    }

    func testReadsTheCollectionTheMacWrites() {
        // {"id": "n-1", "title": "watch naruto", "kind": "personal", "by": "claude", "collection": "Watch list"} as atlas.py encodes it.
        let token = Data(#"{"id": "n-1", "title": "watch naruto", "kind": "personal", "by": "claude", "collection": "Watch list"}"#.utf8)
            .base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let n = NoteFile.parse("<!-- memory-atlas:\(token) -->\nx\n", url: dir.appendingPathComponent("Personal/watch-naruto-n-1.md"), vault: dir, modified: .now)
        XCTAssertEqual(n.collection, "Watch list")
        XCTAssertNil(NoteFile.parse(macFile, url: dir.appendingPathComponent("Memories/a.md"), vault: dir, modified: .now).collection)
    }

    /// atlas.py `today_tasks`: overdue, today, within a week, or `!`; the due tag and `!` are left out of the text.
    func testDueGroupsLikeTheMac() throws {
        let vault = Vault()
        vault.open(at: dir)
        let day = Vault.stamp("yyyy-MM-dd"), late = Vault.stamp("yyyy-MM-dd", .now.addingTimeInterval(-86400)), far = Vault.stamp("yyyy-MM-dd", .now.addingTimeInterval(30 * 86400))
        try vault.save(id: nil, title: "Chores", kind: .personal, body: """
        - [ ] pay rent due:\(late)
        - [ ] call mum due:\(day)
        - [ ] ! renew passport
        - [ ] someday due:\(far)
        - [x] done already due:\(day)
        - [ ] bad date due:2026-13-45
        """, connect: [])
        try vault.save(id: nil, title: "Log", kind: .history, body: "- [ ] ! not mine", connect: [])
        let due = vault.due()
        XCTAssertEqual(due.map(\.text), ["pay rent", "call mum", "renew passport"])
        XCTAssertEqual(due.map(\.group), [.overdue, .today, .top])
        let ticked = try vault.toggleTask(due[1].note, line: due[1].line)
        XCTAssertTrue(ticked.body.contains("- [x] call mum"))
    }

    func testHealthAndAttachmentFromFilesAlone() throws {
        let vault = Vault()
        vault.open(at: dir)
        try vault.save(id: nil, title: "Alone", kind: .memory, body: "x", connect: [])
        try vault.save(id: nil, title: "Pair", kind: .rule, body: "x", connect: [])
        try vault.save(id: nil, title: "pair", kind: .rule, body: "[[Alone]]", connect: [])
        try vault.save(id: nil, title: Vault.stamp("yyyy-MM-dd"), kind: .note, body: "day", connect: [])
        let h = vault.health
        XCTAssertEqual(h.unlinked.map(\.title), ["Pair"])
        XCTAssertEqual(Set(h.sameTitle.map(\.title)), ["Pair", "pair"])

        // The Mac names some PDFs .md; the preview copy is named by what the bytes are.
        let att = dir.appendingPathComponent("Attachments")
        try FileManager.default.createDirectory(at: att, withIntermediateDirectories: true)
        try Data("%PDF-1.4 x".utf8).write(to: att.appendingPathComponent("n-1.md"))
        let file = "<!-- memory-atlas:\(Data(#"{"id":"n-1","title":"Shelf","kind":"personal"}"#.utf8).base64EncodedString()) -->\nPDF\n\n<!-- memory-atlas-attachment:start -->\n[Open attachment](../Attachments/n-1.md)\n<!-- memory-atlas-attachment:end -->\n"
        let n = NoteFile.parse(file, url: dir.appendingPathComponent("Personal/shelf-n-1.md"), vault: dir, modified: .now)
        XCTAssertEqual(vault.attachment(of: n)?.path, att.appendingPathComponent("n-1.md").path)
        XCTAssertEqual(try vault.preview(n).pathExtension, "pdf")
    }

    /// A 500-note vault (ios/scripts/scratch-vault.py's shape) must open and search without a visible wait.
    func testFiveHundredNotesStayQuick() throws {
        let vault = Vault()
        vault.open(at: dir)
        for i in 0..<500 { try vault.save(id: nil, title: "Note \(i) river", kind: [.memory, .rule, .history][i % 3], body: "- [ ] task \(i) due:\(Vault.stamp("yyyy-MM-dd"))\nSee [[Note \((i * 7) % 500) river]] " + String(repeating: "words ", count: 200), connect: []) }
        let start = Date()
        vault.open(at: dir)
        _ = vault.search("river 42"); _ = vault.due(); _ = vault.health
        XCTAssertEqual(vault.notes.count, 500)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.5)
    }

    /// Pins and dismissals live in `.atlas/state.json`, the file the Mac reads and writes too.
    func testSharedStateFile() throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".atlas"), withIntermediateDirectories: true)
        try Data(#"{"dismissed": ["orphan:n-x"], "pinned": ["n-mac"], "future": 1}"#.utf8).write(to: Vault.stateURL(dir))
        let vault = Vault()
        vault.open(at: dir)
        XCTAssertEqual(vault.pinned, ["n-mac"])
        let a = try vault.save(id: nil, title: "Alone", kind: .memory, body: "x", connect: [])
        XCTAssertEqual(vault.health.unlinked.map(\.id), [a.id])
        try vault.togglePin(a.id)
        try vault.dismiss("orphan:\(a.id)")
        XCTAssertTrue(vault.health.unlinked.isEmpty)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: Vault.stateURL(dir))) as! [String: Any]
        XCTAssertEqual(json["pinned"] as? [String], [a.id, "n-mac"].sorted())
        XCTAssertEqual(json["dismissed"] as? [String], ["orphan:\(a.id)", "orphan:n-x"].sorted())
        XCTAssertEqual(json["future"] as? Int, 1)
        try vault.togglePin("n-mac")
        vault.open(at: dir)
        XCTAssertEqual(vault.pinned, [a.id])

        // The marker's "by" says who wrote the file last; the phone writes "you".
        XCTAssertEqual(vault.byID[a.id]?.by, "you")
        XCTAssertEqual(NoteFile.parse(try String(contentsOf: a.url, encoding: .utf8), url: a.url, vault: dir, modified: .now).by, "you")
    }
}
