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

    private struct Scan: Sendable { var notes: [Note]; var trash: [Note] }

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
        return Scan(notes: notes, trash: trash)
    }

    private func apply(_ scan: Scan) {
        guard let root else { return }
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

    func note(titled title: String) -> Note? {
        let matches = notes.filter { $0.title.caseInsensitiveCompare(title) == .orderedSame }
        return matches.first { $0.kind != .history } ?? matches.first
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

    /// Create or update a memory. `connect` are titles to list in its links block.
    @discardableResult
    func save(id: String?, title: String, kind: Kind, body: String, connect: [String]) throws -> Note {
        guard let root else { throw VaultError.noVault }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw VaultError.message("A title is required.") }
        let old = id.flatMap { byID[$0] }
        var note = old ?? Note(id: NoteFile.newID(), title: title, kind: kind, body: "", related: [], attachmentBlock: nil, url: root, modified: .now)
        note.title = title; note.kind = kind; note.body = body
        let targets = connect.compactMap { t in notes.first { $0.title.caseInsensitiveCompare(t) == .orderedSame && $0.id != note.id } }
        let url = NoteFile.path(for: note, in: root)
        try write(NoteFile.render(note, links: targets, at: url, vault: root), to: url)
        if let old, old.url != url { try? Vault.coordinatedRemove(old.url) }
        note.url = url; note.modified = .now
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

    /// atlas.py `capture`: "<memory title>: item" adds a task to that memory, anything else goes on today's note.
    @discardableResult
    func capture(_ text: String) throws -> Note {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw VaultError.message("Nothing to capture.") }
        var target: Note?, line = ""
        if let colon = text.firstIndex(of: ":") {
            let head = text[..<colon].trimmingCharacters(in: .whitespaces), item = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !item.isEmpty {
                target = notes.filter { $0.title.caseInsensitiveCompare(head) == .orderedSame && $0.kind != .history && $0.kind != .document }.max { $0.modified < $1.modified }
                line = "- [ ] \(item)"
            }
        }
        if target == nil {
            target = try daily()
            line = "- \(Vault.stamp("HH:mm")) \(text)"
        }
        guard let note = target else { throw VaultError.noVault }
        var lines = note.body.trimmingCharacters(in: CharacterSet(charactersIn: "\n")).components(separatedBy: "\n")
        let last = lines.lastIndex { $0.range(of: #"^\s*[-*+] "#, options: .regularExpression) != nil }
        lines.insert(line, at: last.map { $0 + 1 } ?? lines.count)
        if last == nil, lines.count >= 2, !lines[lines.count - 2].trimmingCharacters(in: .whitespaces).isEmpty { lines.insert("", at: lines.count - 1) }
        return try update(note, body: lines.joined(separator: "\n") + "\n")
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
