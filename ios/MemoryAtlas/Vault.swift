import Foundation
import Observation

/// The vault folder and everything in it. Files are the truth; this keeps a parsed copy and the links between notes.
@MainActor @Observable
final class Vault {
    private(set) var root: URL?
    private(set) var inCloud = false
    private(set) var notes: [Note] = []
    private(set) var byID: [String: Note] = [:]
    /// Directed links, source id → target ids, from the links block and from `[[wikilinks]]` in the text.
    private(set) var links: [String: Set<String>] = [:]
    private(set) var trash: [Note] = []
    /// Shared with the Mac through `<vault>/.atlas/state.json`, which is the truth for both.
    private(set) var pinned: [String] = []
    private(set) var dismissed: Set<String> = []
    private(set) var loaded = false
    /// Bumped on every change, so views can react to "the vault changed" without diffing notes.
    private(set) var version = 0
    var error: String?

    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?

    var trashURL: URL? { root?.appendingPathComponent(".trash") }

    /// Open the folder you picked (usually "Memory Atlas" in iCloud Drive), else a vault kept on the phone.
    func open() async {
        if let url = Vault.savedFolder() { open(at: url, cloud: true) }
        else { open(at: URL.documentsDirectory.appendingPathComponent("Vault")) }
    }

    /// Use a folder picked in the Files sheet as the vault, and remember it across launches.
    func connect(folder url: URL) throws {
        guard url.startAccessingSecurityScopedResource() else { throw VaultError.message("The phone didn't allow access to that folder.") }
        UserDefaults.standard.set(try url.bookmarkData(), forKey: Vault.bookmarkKey)
        open(at: url, cloud: true)
    }

    /// Go back to the vault kept on the phone.
    func disconnect() {
        UserDefaults.standard.removeObject(forKey: Vault.bookmarkKey)
        root?.stopAccessingSecurityScopedResource()
        open(at: URL.documentsDirectory.appendingPathComponent("Vault"))
    }

    nonisolated static let bookmarkKey = "vaultFolderBookmark"

    nonisolated static func savedFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale), url.startAccessingSecurityScopedResource() else { return nil }
        if stale, let fresh = try? url.bookmarkData() { UserDefaults.standard.set(fresh, forKey: bookmarkKey) }
        return url
    }

    /// Open a specific folder and read it right away (also how the tests open a scratch vault).
    func open(at url: URL, cloud: Bool = false) {
        root = url; inCloud = cloud
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        apply(Vault.scan(url))
        watcher = cloud ? FolderWatcher(url) { [weak self] in self?.reload() } : nil
    }

    // MARK: Reading

    func reload() {
        guard let root else { return }
        reloadTask?.cancel()
        reloadTask = Task {
            let scanned = await Task.detached { Vault.scan(root) }.value
            guard !Task.isCancelled else { return }
            apply(scanned)
        }
    }

    private struct Scan: Sendable { var notes: [Note]; var trash: [Note]; var state: [String: [String]] = [:] }

    nonisolated private static func scan(_ root: URL) -> Scan {
        let fm = FileManager.default
        var notes: [Note] = [], trash: [Note] = []
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { return Scan(notes: [], trash: []) }
        for case let url as URL in walker {
            let name = url.lastPathComponent
            // iCloud keeps not-yet-downloaded files as hidden ".name.md.icloud" placeholders; ask for the real file.
            if name.hasPrefix("."), name.hasSuffix(".md.icloud") {
                let real = url.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(7)))
                try? fm.startDownloadingUbiquitousItem(at: real)
                continue
            }
            guard url.pathExtension == "md" else { continue }
            let parts = url.path.replacingOccurrences(of: root.path + "/", with: "").split(separator: "/")
            if parts.contains("Attachments") { continue }
            guard let text = coordinatedRead(url) else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let note = NoteFile.parse(text, url: url, vault: root, modified: modified)
            if parts.first == ".trash" { trash.append(note) } else { notes.append(note) }
        }
        return Scan(notes: notes, trash: trash, state: readState(root))
    }

    private func apply(_ scan: Scan) {
        guard let root else { return }
        pinned = scan.state["pinned"] ?? []; dismissed = Set(scan.state["dismissed"] ?? [])
        notes = scan.notes.sorted { $0.modified > $1.modified }
        trash = scan.trash.sorted { $0.modified > $1.modified }
        // Two files can claim one id (an iCloud conflict copy); keep the newest.
        byID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.modified >= b.modified ? a : b })
        links = Vault.resolveLinks(notes, root: root)
        loaded = true; version += 1
    }

    /// atlas.py `sync_vault`'s link resolution: a path relative to the note, else a unique title (same folder wins a tie).
    nonisolated static func resolveLinks(_ notes: [Note], root: URL) -> [String: Set<String>] {
        var byPath: [String: String] = [:], byTitle: [String: [Note]] = [:]
        for n in notes {
            byPath[n.url.deletingPathExtension().standardizedFileURL.path.lowercased()] = n.id
            byTitle[n.title.lowercased(), default: []].append(n)
        }
        var out: [String: Set<String>] = [:]
        for n in notes {
            let dir = n.url.deletingLastPathComponent()
            var targets = NoteFile.bodyWiki.matches(in: n.body, range: n.body.nsRange).compactMap { n.body.substring($0.range(at: 1)) }
            targets += n.related.map(\.target)
            for raw in targets {
                let target = raw.trimmingCharacters(in: .whitespaces)
                let candidate = target.hasSuffix(".md") ? String(target.dropLast(3)) : target
                var id = byPath[dir.appendingPathComponent(candidate).standardizedFileURL.path.lowercased()]
                if id == nil {
                    let base = (target.split(separator: "/").last.map(String.init) ?? target).replacingOccurrences(of: ".md", with: "")
                    var matches = byTitle[base.lowercased()] ?? []
                    if matches.count > 1 {
                        let same = matches.filter { $0.url.deletingLastPathComponent() == dir }
                        if !same.isEmpty { matches = same }
                    }
                    if matches.count == 1 { id = matches[0].id }
                }
                if let id, id != n.id { out[n.id, default: []].insert(id) }
            }
        }
        return out
    }

    /// Links in both directions — what a reader means by "linked".
    func neighbours(of id: String) -> [Note] {
        var ids = links[id] ?? []
        for (source, targets) in links where targets.contains(id) { ids.insert(source) }
        return ids.compactMap { byID[$0] }.sorted { ($0.kind.rawValue, $0.title) < ($1.kind.rawValue, $1.title) }
    }

    /// Titles in the note's links block, for the editor.
    func connected(_ note: Note) -> [Note] {
        guard let root else { return [] }
        let dir = note.url.deletingLastPathComponent()
        return note.related.compactMap { item in
            let path = dir.appendingPathComponent(item.target).standardizedFileURL.path.lowercased()
            return notes.first { $0.url.deletingPathExtension().standardizedFileURL.path.lowercased() == path }
                ?? notes.first { $0.title.caseInsensitiveCompare(item.alias ?? item.target) == .orderedSame }
        }.filter { $0.url.path.hasPrefix(root.path) }
    }

    /// A `[[wikilink]]` target, as the Mac picks it: same type as the note it's in, then anything but history.
    func note(titled title: String, near kind: Kind? = nil) -> Note? {
        let matches = notes.filter { $0.title.caseInsensitiveCompare(title) == .orderedSame }
        return matches.first { $0.kind == kind } ?? matches.first { $0.kind != .history } ?? matches.first
    }

    // MARK: Due, health, attachments

    struct DueTask: Identifiable {
        enum Group: Int { case overdue, today, week, top }
        let note: Note, line: Int, text: String, due: String?, group: Group
        var id: String { "\(note.id):\(line)" }
        var label: String { ["Overdue", "Today", "This week", "Priority"][group.rawValue] + (due.map { " · \($0.suffix(5))" } ?? "") + " · \(note.title)" }
    }

    /// atlas.py `today_tasks`: open tasks that are overdue, due within a week (`due:2026-10-10`), or start with `!`.
    func due(on day: Date = .now) -> [DueTask] {
        let today = Vault.stamp("yyyy-MM-dd", day), week = Vault.stamp("yyyy-MM-dd", day.addingTimeInterval(7 * 86400))
        let dueTag = /\s*\bdue:(\d{4}-\d{2}-\d{2})\b/
        var out: [DueTask] = []
        for n in notes where n.kind != .history && n.kind != .document {
            for (i, l) in n.body.components(separatedBy: "\n").enumerated() {
                guard let m = l.wholeMatch(of: /\s*[-*+] \[ \](.*)/) else { continue }
                let text = m.1.trimmingCharacters(in: .whitespaces)
                let d = text.firstMatch(of: dueTag).map { String($0.1) }.flatMap { Vault.isDate($0) ? $0 : nil }
                let group: DueTask.Group? = d.flatMap { $0 < today ? .overdue : $0 == today ? .today : $0 <= week ? .week : nil } ?? (text.hasPrefix("!") ? .top : nil)
                guard let group else { continue }
                let shown = text.replacing(dueTag, with: "").drop { $0 == "!" || $0 == " " }.trimmingCharacters(in: .whitespaces)
                out.append(DueTask(note: n, line: i, text: shown, due: d, group: group))
            }
        }
        return out.sorted { ($0.group.rawValue, $0.due ?? "", $0.note.title) < ($1.group.rawValue, $1.due ?? "", $1.note.title) }
    }

    nonisolated static func isDate(_ s: String) -> Bool {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; f.isLenient = false
        return f.date(from: s) != nil
    }

    /// The Health checks the files can answer on their own: notes linked to nothing (not day notes or
    /// attachments, as on the Mac) and same-titled notes of one type. Dismissing lives in the Mac's database.
    var health: (unlinked: [Note], sameTitle: [Note]) {
        var linked = Set(links.keys)
        for targets in links.values { linked.formUnion(targets) }
        let unlinked = notes.filter { !linked.contains($0.id) && $0.attachmentBlock == nil && !Vault.isDate($0.title) && !dismissed.contains("orphan:\($0.id)") }
        let twins = Dictionary(grouping: notes.filter { $0.kind != .history && !dismissed.contains(Vault.twinKey($0.id)) }) { "\($0.kind.rawValue):\($0.title.lowercased())" }.values.filter { $0.count > 1 }
        return (unlinked.sorted { $0.title.lowercased() < $1.title.lowercased() }, twins.flatMap { $0 }.sorted { $0.title.lowercased() < $1.title.lowercased() })
    }

    /// The phone's own same-title check, under its own prefix so it never collides with the Mac's keys.
    nonisolated static func twinKey(_ id: String) -> String { "ios-twin:\(id)" }

    /// The file the Mac linked in a note's attachment block (`Attachments/<id>.pdf` beside the folders).
    func attachment(of note: Note) -> URL? {
        guard let block = note.attachmentBlock, let m = block.firstMatch(of: /\]\(([^)]+)\)/) else { return nil }
        return note.url.deletingLastPathComponent().appendingPathComponent(String(m.1).removingPercentEncoding ?? String(m.1)).standardizedFileURL
    }

    /// A copy of an attachment, or of an HTML document's text, named so Quick Look knows how to show it.
    /// The Mac names some PDFs `.md`, so the type comes from the bytes, not the name.
    func preview(_ note: Note) throws -> URL {
        var data: Data
        if let url = attachment(of: note) {
            guard FileManager.default.fileExists(atPath: url.path) else {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                throw VaultError.message("The attachment is still downloading from iCloud. Try again in a moment.")
            }
            var err: NSError?, read: Data?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &err) { read = try? Data(contentsOf: $0) }
            guard let read else { throw VaultError.message("The attachment couldn't be read.") }
            data = read
        } else {
            data = Data(NoteFile.stripFront(note.body).text.utf8)
        }
        let ext = data.starts(with: Data("%PDF".utf8)) ? "pdf" : "html"
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("\(NoteFile.slug(note.title)).\(ext)")
        try data.write(to: out, options: .atomic)
        return out
    }

    /// Whether a note has something to open outside the app: an attachment, or a document written in HTML.
    func opensAsFile(_ note: Note) -> Bool {
        attachment(of: note) != nil || (note.kind == .document && note.body.range(of: #"(?i)<(!doctype html|html)[\s>]"#, options: .regularExpression) != nil)
    }

    // MARK: Search

    /// Every word must appear; title hits rank first, then how often the words occur.
    func search(_ query: String) -> [Note] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let scored: [(Note, Int)] = notes.compactMap { n in
            let title = n.title.lowercased(), body = n.body.lowercased()
            guard words.allSatisfy({ title.contains($0) || body.contains($0) }) else { return nil }
            let score = words.reduce(0) { $0 + (title.contains($1) ? 100 : 0) + min(body.components(separatedBy: $1).count - 1, 20) }
            return (n, score)
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.modified > $1.0.modified }.prefix(30).map(\.0)
    }

    // MARK: Writing

    /// Create or update a memory. `connect` are titles to list in its links block. `collection`: nil keeps where
    /// the note is (a new personal note sorts itself), "" moves it to Unsorted, anything else moves it there.
    @discardableResult
    func save(id: String?, title: String, kind: Kind, body: String, connect: [String], collection: String? = nil) throws -> Note {
        guard let root else { throw VaultError.noVault }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw VaultError.message("A title is required.") }
        let old = id.flatMap { byID[$0] }
        var note = old ?? Note(id: NoteFile.newID(), title: title, kind: kind, body: "", related: [], attachmentBlock: nil, url: root, modified: .now)
        note.title = title; note.kind = kind; note.body = body
        var group: (name: String, ids: [String])?
        if let collection { let c = collection.trimmingCharacters(in: .whitespaces); note.collection = c.isEmpty ? nil : c }
        else if old == nil, kind == .personal {
            note.collection = Sorter.collection(for: title, among: sorted)
            if note.collection == nil, let g = Sorter.group(title, unsorted: unsorted.map { ($0.id, $0.title) }) { group = g; note.collection = g.name }
        }
        let targets = connect.compactMap { t in notes.first { $0.title.caseInsensitiveCompare(t) == .orderedSame && $0.id != note.id } }
        let saved = try store(note, replacing: old, links: targets)
        // The Unsorted notes it shares words with join the new collection too.
        for id in group?.ids ?? [] { if let other = byID[id] { try move(other, to: group!.name) } }
        return saved
    }

    /// Add notes to a note's links block, keeping its text and the links it has. Picks notes, not titles, so twins can't mix up.
    @discardableResult
    func link(_ note: Note, to others: [Note]) throws -> Note {
        var targets = connected(note)
        for o in others where o.id != note.id && !targets.contains(where: { $0.id == o.id }) { targets.append(o) }
        return try store(note, replacing: note, links: targets)
    }

    /// Notes worth suggesting as links: ones sharing the most words of this note's title, as the phone has no embeddings.
    func suggestions(for note: Note) -> [Note] {
        let skip = Set(neighbours(of: note.id).map(\.id) + [note.id])
        var score: [String: Int] = [:]
        for word in note.title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where word.count > 3 {
            for (rank, n) in search(String(word)).enumerated() where !skip.contains(n.id) { score[n.id, default: 0] += 30 - rank }
        }
        return score.sorted { $0.value > $1.value }.prefix(8).compactMap { byID[$0.key] }
    }

    private func store(_ note: Note, replacing old: Note?, links targets: [Note]) throws -> Note {
        guard let root else { throw VaultError.noVault }
        var note = note
        let url = NoteFile.path(for: note, in: root)
        try write(NoteFile.render(note, links: targets, at: url, vault: root), to: url)
        if let old, old.url != url { try? Vault.coordinatedRemove(old.url) }
        note.url = url; note.modified = .now; note.by = "you"
        note.related = targets.map { (NoteFile.relativePath(from: url.deletingLastPathComponent(), to: NoteFile.path(for: $0, in: root).deletingPathExtension()), $0.title) }
        upsert(note)
        return note
    }

    /// Change only the text, keeping title, type and links.
    @discardableResult
    func update(_ note: Note, body: String) throws -> Note {
        try save(id: note.id, title: note.title, kind: note.kind, body: body, connect: connected(note).map(\.title))
    }

    /// Tick or untick the task on `line` of the note's text.
    func toggleTask(_ note: Note, line: Int) throws -> Note {
        var lines = note.body.components(separatedBy: "\n")
        guard lines.indices.contains(line), let r = lines[line].range(of: #"^\s*[-*+] \[[ xX]\]"#, options: .regularExpression) else {
            throw VaultError.message("That line is no longer a task.")
        }
        let box = lines[line].index(r.upperBound, offsetBy: -2)
        let done = lines[line][box] != " "
        lines[line].replaceSubrange(box...box, with: done ? " " : "x")
        return try update(note, body: lines.joined(separator: "\n"))
    }

    /// atlas.py `capture`: a new personal note. The first line is its title, the rest its text; it sorts itself.
    @discardableResult
    func capture(_ text: String) throws -> Note {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw VaultError.message("Nothing to save.") }
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let rest = lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return try save(id: nil, title: String(lines[0].prefix(180)), kind: .personal, body: rest.isEmpty ? "" : rest + "\n", connect: [])
    }

    /// Put a note in another collection ("" for Unsorted), keeping its text and links.
    @discardableResult
    func move(_ note: Note, to collection: String) throws -> Note {
        try save(id: note.id, title: note.title, kind: note.kind, body: note.body, connect: connected(note).map(\.title), collection: collection)
    }

    /// Personal notes in no collection, oldest first.
    var unsorted: [Note] { notes.filter { $0.kind == .personal && $0.collection == nil }.sorted { $0.modified < $1.modified } }

    /// Sort every Unsorted note by the same rules a new note gets (atlas.py `sort_unsorted`); ones that fit nowhere stay.
    @discardableResult
    func sortUnsorted() throws -> Int {
        var moved = 0
        for n in unsorted where byID[n.id]?.collection == nil {
            if let c = Sorter.collection(for: n.title, among: sorted) { try move(n, to: c); moved += 1; continue }
            guard let g = Sorter.group(n.title, unsorted: unsorted.filter { $0.id != n.id }.map { ($0.id, $0.title) }) else { continue }
            for id in [n.id] + g.ids { if let m = byID[id] { try move(m, to: g.name); moved += 1 } }
        }
        return moved
    }

    /// Personal notes already in a collection: what the sorter learns from.
    var sorted: [(title: String, collection: String)] {
        notes.compactMap { n in n.kind == .personal ? n.collection.map { (n.title, $0) } : nil }
    }

    /// Collections of personal notes, the one touched last first; each one's notes newest first.
    var collections: [(name: String, notes: [Note])] {
        Dictionary(grouping: notes.filter { $0.kind == .personal && $0.collection != nil }) { $0.collection! }
            .map { ($0.key, $0.value) }.sorted { $0.notes[0].modified > $1.notes[0].modified }
    }

    /// Today's daily note, created if missing.
    func daily() throws -> Note {
        let title = Vault.stamp("yyyy-MM-dd")
        if let n = notes.first(where: { $0.title == title && $0.kind == .note }) { return n }
        return try save(id: nil, title: title, kind: .note, body: "# \(title)\n", connect: [])
    }

    /// Local date and time text, like Python's `date.today()` on the Mac.
    nonisolated static func stamp(_ format: String, _ date: Date = .now) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = format
        return f.string(from: date)
    }

    /// Deleting moves the file into the vault's `.trash` folder — Obsidian's trash, and the Mac app's.
    func delete(_ note: Note) throws {
        guard let trashURL else { throw VaultError.noVault }
        try FileManager.default.createDirectory(at: trashURL, withIntermediateDirectories: true)
        var dest = trashURL.appendingPathComponent(note.url.lastPathComponent), n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = trashURL.appendingPathComponent("\(note.url.deletingPathExtension().lastPathComponent) \(n).md"); n += 1
        }
        try Vault.coordinatedMove(note.url, to: dest)
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: dest.path)
        notes.removeAll { $0.id == note.id }; byID[note.id] = nil
        var trashed = note; trashed.url = dest; trashed.modified = .now
        trash.insert(trashed, at: 0)
        if let root { links = Vault.resolveLinks(notes, root: root) }
        version += 1
    }

    /// Put a trashed file back where its type and title say it belongs.
    @discardableResult
    func restore(_ trashed: Note) throws -> Note {
        guard let root else { throw VaultError.noVault }
        let dest = NoteFile.path(for: trashed, in: root)
        guard !FileManager.default.fileExists(atPath: dest.path) else { throw VaultError.message("A memory is already at that place in the vault.") }
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Vault.coordinatedMove(trashed.url, to: dest)
        trash.removeAll { $0.url == trashed.url }
        var note = trashed; note.url = dest
        upsert(note)
        return note
    }

    func trashed(id: String) -> Note? { trash.first { $0.id == id } }

    private func upsert(_ note: Note) {
        notes.removeAll { $0.id == note.id }
        notes.insert(note, at: 0)
        byID[note.id] = note
        if let root { links = Vault.resolveLinks(notes, root: root) }
        version += 1
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Vault.coordinatedWrite(Data(text.utf8), to: url)
    }

    // MARK: Pins and dismissals

    nonisolated static func stateURL(_ root: URL) -> URL { root.appendingPathComponent(".atlas/state.json") }

    nonisolated private static func readState(_ root: URL) -> [String: [String]] {
        guard let text = coordinatedRead(stateURL(root)), let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return [:] }
        return json.compactMapValues { $0 as? [String] }
    }

    var pinnedNotes: [Note] { pinned.compactMap { byID[$0] }.sorted { $0.title.lowercased() < $1.title.lowercased() } }

    func togglePin(_ id: String) throws {
        try changeState { s in
            var p = Set(s["pinned"] as? [String] ?? [])
            if p.remove(id) == nil { p.insert(id) }
            s["pinned"] = p.sorted()
        }
    }

    func dismiss(_ key: String) throws {
        try changeState { s in s["dismissed"] = Array(Set(s["dismissed"] as? [String] ?? []).union([key])).sorted() }
    }

    /// Read, change and write the whole file inside one coordinated write: the Mac does the same and the last writer wins.
    private func changeState(_ change: (inout [String: Any]) -> Void) throws {
        guard let root else { throw VaultError.noVault }
        let url = Vault.stateURL(root)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var err: NSError?, inner: Error?, result: [String: Any] = [:]
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &err) { u in
            var s = (try? Data(contentsOf: u)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            s["pinned"] = s["pinned"] ?? pinned; s["dismissed"] = s["dismissed"] ?? dismissed.sorted()
            change(&s)
            do { try JSONSerialization.data(withJSONObject: s, options: [.sortedKeys, .prettyPrinted]).write(to: u, options: .atomic); result = s } catch { inner = error }
        }
        if let e = err ?? inner { throw e }
        pinned = result["pinned"] as? [String] ?? []; dismissed = Set(result["dismissed"] as? [String] ?? [])
        version += 1
    }

    // MARK: iCloud

    // File coordination keeps iCloud from syncing a half-written file.
    nonisolated static func coordinatedRead(_ url: URL) -> String? {
        var text: String?, err: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &err) { text = try? String(contentsOf: $0, encoding: .utf8) }
        return text
    }

    nonisolated static func coordinatedWrite(_ data: Data, to url: URL) throws {
        var err: NSError?, inner: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &err) { do { try data.write(to: $0, options: .atomic) } catch { inner = error } }
        if let e = err ?? inner { throw e }
    }

    nonisolated static func coordinatedMove(_ from: URL, to: URL) throws {
        var err: NSError?, inner: Error?
        NSFileCoordinator().coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: .forReplacing, error: &err) { a, b in
            do { try FileManager.default.moveItem(at: a, to: b) } catch { inner = error }
        }
        if let e = err ?? inner { throw e }
    }

    nonisolated static func coordinatedRemove(_ url: URL) throws {
        var err: NSError?, inner: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &err) { do { try FileManager.default.removeItem(at: $0) } catch { inner = error } }
        if let e = err ?? inner { throw e }
    }
}

enum VaultError: LocalizedError {
    case noVault
    case message(String)
    var errorDescription: String? {
        switch self {
        case .noVault: "The vault folder isn't available yet."
        case .message(let m): m
        }
    }
}

/// Tells the vault when files in its folder change, e.g. when iCloud brings in an edit from the Mac.
final class FolderWatcher: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue.main
    private let changed: @MainActor () -> Void
    private var pending: DispatchWorkItem?

    init(_ url: URL, changed: @escaping @MainActor () -> Void) {
        presentedItemURL = url
        self.changed = changed
        super.init()
        NSFileCoordinator.addFilePresenter(self)
    }
    deinit { NSFileCoordinator.removeFilePresenter(self) }

    func presentedSubitemDidChange(at url: URL) { soon() }
    func presentedSubitemDidAppear(at url: URL) { soon() }
    func presentedItemDidChange() { soon() }

    /// Changes arrive in bursts; read the folder once they settle.
    private func soon() {
        pending?.cancel()
        let work = DispatchWorkItem { [changed] in MainActor.assumeIsolated { changed() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
}
