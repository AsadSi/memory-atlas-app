import CryptoKit
import Foundation

/// One memory: a Markdown file in the vault. The Mac app (atlas.py) and this app read and write the same files,
/// so every rule here mirrors `parse_vault_note` / `render_vault_note` there.
struct Note: Identifiable, Hashable {
    var id: String
    var title: String
    var kind: Kind
    /// The text a person reads and edits: front matter included, the id marker and the links block removed.
    var body: String
    /// `[[target|alias]]` entries from the links block — what the editor's "Connect to" lists.
    var related: [(target: String, alias: String?)]
    /// The Mac's attachment block, kept verbatim so editing on the phone never drops a PDF link.
    var attachmentBlock: String?
    var url: URL
    var modified: Date
    /// Who last wrote the file, from the id marker: "claude", "codex" or "you". Older files don't say.
    var by: String? = nil
    /// The group a personal note is sorted into, like "Watch list". nil: Unsorted.
    var collection: String? = nil

    static func == (a: Note, b: Note) -> Bool { a.id == b.id && a.modified == b.modified && a.body == b.body && a.title == b.title && a.collection == b.collection }
    func hash(into h: inout Hasher) { h.combine(id) }

    var excerpt: String { NoteFile.excerpt(body) }
}

enum NoteFile {
    static let marker = try! NSRegularExpression(pattern: #"(?m)^<!-- memory-atlas:([A-Za-z0-9_=-]+) -->\n?"#)
    static let attachment = try! NSRegularExpression(pattern: #"\n?<!-- memory-atlas-attachment:start -->[\s\S]*?<!-- memory-atlas-attachment:end -->"#)
    static let linksBlock = try! NSRegularExpression(pattern: #"\n?<!-- memory-atlas-links:start -->\n([\s\S]*?)<!-- memory-atlas-links:end -->\s*$"#)
    static let wiki = try! NSRegularExpression(pattern: #"\[\[([^\]|]+)(?:\|([^\]]+))?\]\]"#)
    static let bodyWiki = try! NSRegularExpression(pattern: #"\[\[([^\]|#]+)(?:\|[^\]]*)?\]\]"#)
    static let front = try! NSRegularExpression(pattern: #"\A---\s*\n[\s\S]*?\n---\s*\n?"#)

    static func parse(_ raw: String, url: URL, vault: URL, modified: Date) -> Note {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var meta: [String: String] = [:]
        if let m = marker.firstMatch(in: text, range: text.nsRange), let token = text.substring(m.range(at: 1)) {
            var b64 = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
            if let data = Data(base64Encoded: b64), let json = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
                meta = json
                text = (text as NSString).replacingCharacters(in: m.range, with: "")
            }
        }
        var attachmentBlock: String?
        if let m = attachment.firstMatch(in: text, range: text.nsRange) {
            attachmentBlock = text.substring(m.range)?.trimmingCharacters(in: .newlines)
            text = (text as NSString).replacingCharacters(in: m.range, with: "")
        }
        var related: [(String, String?)] = []
        if let m = linksBlock.firstMatch(in: text, range: text.nsRange), let inner = text.substring(m.range(at: 1)) {
            related = wiki.matches(in: inner, range: inner.nsRange).map { (inner.substring($0.range(at: 1)) ?? "", inner.substring($0.range(at: 2))) }
            text = String((text as NSString).substring(to: m.range.location)).trimmingTrailingWhitespace()
        }
        let folder = url.deletingLastPathComponent().lastPathComponent
        let kind = meta["kind"].flatMap(Kind.init(rawValue:)) ?? Kind.from(folder: folder)
        let stem = url.deletingPathExtension().lastPathComponent
        let title = meta["title"] ?? stem.replacingOccurrences(of: #"-[0-9a-f]{6}$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces).capitalized
        // A file without a marker gets an id from its place in the vault; saving it writes the marker.
        let relative = url.path.replacingOccurrences(of: vault.path + "/", with: "")
        let id = meta["id"] ?? "n-" + sha1(relative).prefix(14)
        return Note(id: id, title: title, kind: kind, body: text, related: related, attachmentBlock: attachmentBlock, url: url, modified: modified, by: meta["by"], collection: meta["collection"].flatMap { $0.isEmpty ? nil : $0 })
    }

    /// The file text for a note. `links` are the notes it connects to; they are written as paths relative to `url`.
    static func render(_ note: Note, links: [Note], at url: URL, vault: URL) -> String {
        var meta = ["id": note.id, "title": note.title, "kind": note.kind.rawValue, "by": "you"]
        if let c = note.collection { meta["collection"] = c }
        let json = try! JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys])
        let encoded = json.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let metaLine = "<!-- memory-atlas:\(encoded) -->"
        var body = note.body
        if let m = front.firstMatch(in: body, range: body.nsRange) {
            let ns = body as NSString
            body = ns.substring(to: m.range.upperBound) + metaLine + "\n" + ns.substring(from: m.range.upperBound)
        } else {
            body = metaLine + "\n" + body
        }
        var block = "\n\n<!-- memory-atlas-links:start -->\n"
        for link in links.sorted(by: { $0.title < $1.title }) {
            let target = path(for: link, in: vault).deletingPathExtension()
            block += "- [[\(relativePath(from: url.deletingLastPathComponent(), to: target))|\(link.title)]]\n"
        }
        block += "<!-- memory-atlas-links:end -->"
        let attachment = note.attachmentBlock.map { "\n\n" + $0 } ?? ""
        return body.trimmingTrailingWhitespace() + attachment + block + "\n"
    }

    /// `<Vault>/<Folder>/<slug>-<last 6 of id>.md`, as `vault_note_path` names it.
    static func path(for note: Note, in vault: URL) -> URL {
        vault.appendingPathComponent(note.kind.folder).appendingPathComponent("\(slug(note.title))-\(note.id.suffix(6)).md")
    }

    static func slug(_ s: String) -> String {
        let base = s.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return base.isEmpty ? "memory" : String(base.prefix(72))
    }

    static func newID() -> String {
        "n-" + sha1(UUID().uuidString + Date().timeIntervalSince1970.description).prefix(14)
    }

    /// atlas.py `excerpt`: the front matter's description if it has one, else the text, flattened.
    static func excerpt(_ body: String) -> String {
        var text = body
        if let m = front.firstMatch(in: body, range: body.nsRange) {
            let head = (body as NSString).substring(with: m.range)
            if let d = head.range(of: #"(?m)^description:\s*["']?(.+?)["']?\s*$"#, options: .regularExpression) {
                text = String(head[d]).replacingOccurrences(of: #"^description:\s*["']?"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"["']?\s*$"#, with: "", options: .regularExpression)
            } else {
                text = (body as NSString).substring(from: m.range.upperBound)
            }
        }
        text = text.replacingOccurrences(of: "[#*`>|]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return String(text.prefix(220))
    }

    /// Split front matter from the readable text. `lineOffset` is how many lines the front matter took.
    static func stripFront(_ body: String) -> (meta: [String: String], text: String, lineOffset: Int) {
        guard let m = try? NSRegularExpression(pattern: #"^---\s*\n([\s\S]*?)\n---\s*\n?"#).firstMatch(in: body, range: body.nsRange),
              let inner = body.substring(m.range(at: 1)) else { return ([:], body, 0) }
        var meta: [String: String] = [:]
        for line in inner.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, !line.hasPrefix(" ") {
                meta[String(parts[0]).trimmingCharacters(in: .whitespaces)] = String(parts[1]).trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
        }
        let rest = (body as NSString).substring(from: m.range.upperBound)
        let offset = body.components(separatedBy: "\n").count - rest.components(separatedBy: "\n").count
        return (meta, rest, offset)
    }

    static func relativePath(from dir: URL, to target: URL) -> String {
        let a = dir.standardizedFileURL.pathComponents, b = target.standardizedFileURL.pathComponents
        var i = 0
        while i < min(a.count, b.count), a[i] == b[i] { i += 1 }
        return (Array(repeating: "..", count: a.count - i) + b[i...]).joined(separator: "/")
    }

    static func sha1(_ s: String) -> String {
        Insecure.SHA1.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension String {
    var nsRange: NSRange { NSRange(location: 0, length: (self as NSString).length) }
    func substring(_ r: NSRange) -> String? { r.location == NSNotFound ? nil : (self as NSString).substring(with: r) }
    func trimmingTrailingWhitespace() -> String {
        var s = self
        while let last = s.last, last.isWhitespace { s.removeLast() }
        return s
    }
}
