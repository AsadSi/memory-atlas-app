import SwiftUI

/// Enough Markdown for the vault, styled like the web app's `.prose`. A port of `markdown()` in static/app.js.
struct MarkdownView: View {
    let text: String
    /// Line number of `text`'s first line in the note body, so ticking a task edits the right line.
    var lineOffset = 0
    var onTask: ((Int) -> Void)?

    enum Block {
        case heading(Int, String), paragraph(String), code(String), quote(String), rule
        case list([Item]), table([String], [[String]])
    }
    struct Item { var depth: Int; var text: String; var done: Bool?; var line: Int; var ordered: Bool; var number: Int }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(MarkdownView.blocks(text).enumerated()), id: \.offset) { _, block in view(block) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(_ b: Block) -> some View {
        switch b {
        case .heading(let level, let s):
            HStack(spacing: 0) {
                if level == 2 { Text("// ").foregroundStyle(Neon.faint) }
                Text(MarkdownView.inline(s))
            }
            .font(.display(level == 1 ? 20 : level == 2 ? 17 : 15, .bold)).textCase(.uppercase).tracking(0.6)
            .foregroundStyle(level == 2 ? Neon.cyan : Neon.text)
            .padding(.top, 10)
        case .paragraph(let s):
            Text(MarkdownView.inline(s)).font(.read(14.5)).foregroundStyle(Neon.prose).lineSpacing(5)
        case .code(let s):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(s).font(.mono(12.5)).foregroundStyle(Color(hex: 0xBFEFFF)).padding(12)
            }
            .background(Neon.cyan.opacity(0.04))
            .overlay(alignment: .leading) { Rectangle().fill(Neon.cyan).frame(width: 2) }
        case .quote(let s):
            Text(MarkdownView.inline(s)).font(.read(14.5)).foregroundStyle(Color(hex: 0xE3D5DD))
                .padding(.vertical, 4).padding(.leading, 14).frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [Neon.magenta.opacity(0.07), .clear], startPoint: .leading, endPoint: .trailing))
                .overlay(alignment: .leading) { Rectangle().fill(Neon.magenta).frame(width: 2) }
        case .rule:
            Rectangle().fill(LinearGradient(colors: [Neon.hairStrong, .clear], startPoint: .leading, endPoint: .trailing)).frame(height: 1).padding(.vertical, 10)
        case .list(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in listRow(item) }
            }
        case .table(let head, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                    GridRow { ForEach(Array(head.enumerated()), id: \.offset) { Text($1.uppercased()).font(.mono(11)).tracking(0.8).foregroundStyle(Neon.cyan) } }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        Divider().overlay(Neon.hair)
                        GridRow { ForEach(Array(row.enumerated()), id: \.offset) { Text(MarkdownView.inline($1)).font(.read(13.5)).foregroundStyle(Neon.prose) } }
                    }
                }
            }
        }
    }

    @ViewBuilder private func listRow(_ item: Item) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let done = item.done {
                Button { onTask?(lineOffset + item.line) } label: {
                    ZStack {
                        Rectangle().stroke(done ? Neon.cyan : Neon.hairStrong, lineWidth: 1).frame(width: 14, height: 14)
                        if done { Sparkle().fill(Neon.cyan).frame(width: 8, height: 8).shadow(color: Neon.cyan, radius: 3) }
                    }
                    .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).disabled(onTask == nil)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                Text(MarkdownView.inline(item.text)).font(.read(14.5))
                    .foregroundStyle(done ? Neon.muted : Neon.prose).strikethrough(done, color: Neon.faint)
            } else {
                Text(item.ordered ? "\(item.number)." : "▸").font(.mono(item.ordered ? 12 : 11)).foregroundStyle(Neon.cyan)
                Text(MarkdownView.inline(item.text)).font(.read(14.5)).foregroundStyle(Neon.prose).lineSpacing(4)
            }
        }
        .padding(.leading, CGFloat(item.depth) * 16)
    }

    // MARK: Parsing

    static func blocks(_ src: String) -> [Block] {
        let lines = src.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        var out: [Block] = [], i = 0
        let listRe = #"^\s*([-*+]|\d+[.)])\s+"#
        func matches(_ s: String, _ re: String) -> Bool { s.range(of: re, options: .regularExpression) != nil }
        func cells(_ l: String) -> [String] {
            l.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        while i < lines.count {
            let l = lines[i]
            if l.hasPrefix("```") {
                var buf: [String] = []; i += 1
                while i < lines.count, !lines[i].hasPrefix("```") { buf.append(lines[i]); i += 1 }
                i += 1; out.append(.code(buf.joined(separator: "\n"))); continue
            }
            if let r = l.range(of: #"^#{1,4}\s+"#, options: .regularExpression) {
                out.append(.heading(l[r].filter { $0 == "#" }.count, String(l[r.upperBound...]))); i += 1; continue
            }
            if matches(l, #"^\s*([-*_])\s*\1\s*\1[\s\1]*$"#) { out.append(.rule); i += 1; continue }
            if matches(l, #"^\s*\|"#), i + 1 < lines.count, matches(lines[i + 1], #"^\s*\|?[\s:|-]+\|?\s*$"#), lines[i + 1].contains("-") {
                let head = cells(l); i += 2; var rows: [[String]] = []
                while i < lines.count, matches(lines[i], #"^\s*\|"#) { rows.append(cells(lines[i])); i += 1 }
                out.append(.table(head, rows)); continue
            }
            if matches(l, #"^>\s?"#) {
                var buf: [String] = []
                while i < lines.count, matches(lines[i], #"^>\s?"#) { buf.append(lines[i].replacingOccurrences(of: #"^>\s?"#, with: "", options: .regularExpression)); i += 1 }
                out.append(.quote(buf.joined(separator: "\n"))); continue
            }
            if matches(l, listRe) {
                var items: [Item] = [], n = 0
                while i < lines.count, matches(lines[i], listRe) || (matches(lines[i], #"^\s{2,}\S"#) && !items.isEmpty) {
                    let x = lines[i]
                    if let r = x.range(of: listRe, options: .regularExpression) {
                        let indent = x.prefix { $0 == " " }.count
                        var text = String(x[r.upperBound...]), done: Bool?
                        if let t = text.range(of: #"^\[( |x|X)\]\s*"#, options: .regularExpression) {
                            done = text[t].contains { $0 == "x" || $0 == "X" }
                            text = String(text[t.upperBound...])
                        }
                        let ordered = x.range(of: #"^\s*\d"#, options: .regularExpression) != nil
                        n += 1
                        items.append(Item(depth: indent / 2, text: text, done: done, line: i, ordered: ordered, number: n))
                    } else {
                        items[items.count - 1].text += " " + x.trimmingCharacters(in: .whitespaces)
                    }
                    i += 1
                }
                out.append(.list(items)); continue
            }
            if l.trimmingCharacters(in: .whitespaces).isEmpty { i += 1; continue }
            var buf: [String] = []
            while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty, !matches(lines[i], #"^(#{1,4}\s|```|>|\s*([-*+]|\d+[.)])\s|\s*\|)"#) {
                buf.append(lines[i]); i += 1
            }
            if buf.isEmpty { buf.append(lines[i]); i += 1 }
            out.append(.paragraph(buf.joined(separator: "\n")))
        }
        return out
    }

    /// Inline Markdown plus `[[wikilinks]]`, which become `atlas-wiki:` links the app opens itself.
    static func inline(_ s: String) -> AttributedString {
        let wiki = try! NSRegularExpression(pattern: #"\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\|([^\]]+))?\]\]"#)
        // Bare URLs become links, as on the Mac; ones already inside Markdown link syntax are left alone.
        var text = NSRegularExpression.bareURL.stringByReplacingMatches(in: s, range: s.nsRange, withTemplate: "[$0]($0)")
        let src = text
        for m in wiki.matches(in: src, range: src.nsRange).reversed() {
            let target = src.substring(m.range(at: 1))?.trimmingCharacters(in: .whitespaces) ?? ""
            let alias = src.substring(m.range(at: 2)) ?? target
            let encoded = target.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            text = (text as NSString).replacingCharacters(in: m.range, with: "[\(alias)](atlas-wiki:\(encoded))")
        }
        var out = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        for run in out.runs {
            if let url = run.link {
                out[run.range].foregroundColor = url.scheme == "atlas-wiki" ? Neon.magenta : Neon.cyan
                out[run.range].underlineStyle = url.scheme == "atlas-wiki" ? .init(pattern: .dash) : .single
            }
            if run.inlinePresentationIntent?.contains(.code) == true {
                out[run.range].font = .mono(13)
                out[run.range].foregroundColor = Neon.yellow
                out[run.range].backgroundColor = Neon.yellow.opacity(0.06)
            }
            if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
                out[run.range].foregroundColor = .white
            }
        }
        return out
    }
}

extension NSRegularExpression {
    static let bareURL = try! NSRegularExpression(pattern: #"(?<![(\[<"])\bhttps?://[^\s<>()\]]+"#)
}

/// Wraps children onto new lines, for link chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x = 0.0, y = 0.0, line = 0.0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + lineSpacing; line = 0 }
            x += size.width + spacing; line = max(line, size.height)
        }
        return CGSize(width: width, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line = 0.0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += line + lineSpacing; line = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
            x += size.width + spacing; line = max(line, size.height)
        }
    }
}
