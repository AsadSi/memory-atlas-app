import QuickLook
import SwiftUI

/// What the sheet over the sky shows: a memory to read, or the editor.
enum Panel: Identifiable, Equatable {
    case note(String)
    case edit(String?)
    var editing: Bool { if case .edit = self { true } else { false } }
    var id: String {
        switch self {
        case .note(let id): "note:\(id)"
        case .edit(let id): "edit:\(id ?? "new")"
        }
    }
}

/// A memory, read in the sheet: the web app's drawer.
struct NotePanel: View {
    @Environment(Vault.self) private var vault
    let id: String
    var trail: [String]
    var open: (String) -> Void
    var edit: () -> Void
    var showOnMap: () -> Void
    var deleted: (Note) -> Void
    var toast: (String) -> Void
    @State private var armed = false
    @State private var preview: URL?

    var body: some View {
        if let note = vault.byID[id] {
            let c = note.kind.color, parts = NoteFile.stripFront(note.body), links = vault.neighbours(of: id)
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    trailView(note)
                    Spacer(minLength: 8)
                    icon("scope", "Show on map", action: showOnMap)
                    icon("pencil", "Edit memory", action: edit)
                    Button { delete(note) } label: {
                        Group {
                            if armed { Text("DELETE?").font(.display(12, .bold)).tracking(1.6).foregroundStyle(Neon.magenta).shadow(color: Neon.magenta, radius: 6).padding(.horizontal, 6) }
                            else { Image(systemName: "delete.left").font(.system(size: 15)).foregroundStyle(Neon.muted) }
                        }
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel(armed ? "Confirm delete" : "Delete memory")
                }
                .padding(.horizontal, 18).padding(.top, 14)

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            Spark(color: c, size: 11)
                            Text(note.kind.single.uppercased()).font(.mono(11)).tracking(2).foregroundStyle(c)
                            Text("· \(links.count) LINKS").font(.mono(11)).tracking(2).foregroundStyle(Neon.faint)
                        }
                        Text(note.title.uppercased())
                            .font(.display(30, .bold)).foregroundStyle(.white)
                            .shadow(color: c.opacity(0.45), radius: 9)
                            .padding(.top, 10).padding(.bottom, 8)
                            .fixedSize(horizontal: false, vertical: true)
                        if let d = parts.meta["description"] {
                            Text(MarkdownView.inline(d)).font(.read(15)).foregroundStyle(Color(hex: 0xC3D6E2)).lineSpacing(4).padding(.bottom, 10)
                        }
                        Text("Updated \(ago(note.modified))").font(.mono(11)).foregroundStyle(Neon.muted).padding(.bottom, 18)
                        if vault.opensAsFile(note) {
                            NeonButton(title: vault.attachment(of: note) == nil ? "Open HTML document ↗" : "Open attachment ↗", primary: true) {
                                do { preview = try vault.preview(note) } catch { toast(error.localizedDescription) }
                            }
                            .padding(.bottom, 20)
                        }
                        if !links.isEmpty {
                            Eyebrow(text: "Linked")
                            FlowLayout(spacing: 14, lineSpacing: 2) {
                                ForEach(links) { l in
                                    Button { open(l.id) } label: {
                                        HStack(spacing: 7) { Spark(color: l.kind.color, size: 8); Text(l.title).font(.display(14)).foregroundStyle(Color(hex: 0xA9C0CF)).lineLimit(1) }
                                            .frame(height: 30)
                                    }
                                    .buttonStyle(PressStyle())
                                }
                            }
                            .padding(.top, 6).padding(.bottom, 20)
                        }
                        Rectangle().fill(LinearGradient(colors: [c, .clear], startPoint: .leading, endPoint: UnitPoint(x: 0.7, y: 0.5))).frame(height: 1).opacity(0.5).padding(.bottom, 20)
                        MarkdownView(text: parts.text, lineOffset: parts.lineOffset) { line in
                            do { _ = try vault.toggleTask(note, line: line) } catch { toast(error.localizedDescription) }
                        }
                    }
                    .padding(.horizontal, 22).padding(.top, 12).padding(.bottom, 60)
                }
                .environment(\.openURL, OpenURLAction { url in
                    guard url.scheme == "atlas-wiki" else { return .systemAction }
                    let title = url.absoluteString.dropFirst("atlas-wiki:".count).removingPercentEncoding ?? ""
                    if let n = vault.note(titled: title, near: note.kind) { open(n.id) } else { toast("No memory called “\(title)” yet.") }
                    return .handled
                })
            }
            .onChange(of: id) { armed = false }
            .quickLookPreview($preview)
        } else {
            VStack { Spacer(); Text("That memory no longer exists.").font(.mono(12)).foregroundStyle(Neon.muted); Spacer() }
        }
    }

    private func trailView(_ note: Note) -> some View {
        HStack(spacing: 6) {
            ForEach(trail.suffix(2), id: \.self) { tid in
                if let t = vault.byID[tid], tid != id {
                    Button { open(tid) } label: { Text(t.title.uppercased()).lineLimit(1).frame(maxWidth: 90) }.buttonStyle(PressStyle()).foregroundStyle(Neon.muted)
                    Text("›").foregroundStyle(Neon.faint)
                }
            }
            Text(note.title.uppercased()).lineLimit(1).foregroundStyle(note.kind.color)
        }
        .font(.mono(10)).tracking(0.6)
    }

    private func icon(_ name: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 15)).foregroundStyle(Neon.muted).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .buttonStyle(PressStyle()).accessibilityLabel(label)
    }

    /// Two taps, no dialog: the first arms the button, the second deletes. Undo stays one tap away in the toast.
    private func delete(_ note: Note) {
        guard armed else {
            armed = true
            Task { try? await Task.sleep(for: .seconds(3)); armed = false }
            return
        }
        armed = false
        do { try vault.delete(note); deleted(note) } catch { toast(error.localizedDescription) }
    }
}

/// Writing a memory, in the same sheet.
struct EditorPanel: View {
    @Environment(Vault.self) private var vault
    let id: String?
    var done: (Note?) -> Void
    var toast: (String) -> Void
    @State private var title = ""
    @State private var kind = Kind.memory
    @State private var bodyText = ""
    @State private var connect = ""
    @State private var original = ""
    @State private var armed = false
    @FocusState private var focus: Field?
    enum Field { case title, body, connect }

    private var dirty: Bool { snapshot != original }
    private var snapshot: String { [title, kind.rawValue, bodyText, connect].joined(separator: "\u{1F}") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Save and Cancel stay put while the fields scroll, so they are never under the keyboard.
            HStack {
                Text((id == nil ? "New memory" : "Edit memory").uppercased()).font(.display(24, .bold)).tracking(1)
                Spacer()
                Button(action: cancel) {
                    Text(armed ? "DISCARD?" : "CANCEL").font(.display(13, .bold)).tracking(1.6).foregroundStyle(armed ? Neon.magenta : Neon.muted)
                        .padding(.horizontal, 8).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                NeonButton(title: "Save", primary: true, action: save)
            }
            .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        field("Title") {
                            TextField("", text: $title, prompt: Text("A clear name for this memory").foregroundStyle(Neon.faint))
                                .focused($focus, equals: .title).submitLabel(.next).onSubmit { focus = .body }
                                .onChange(of: title) { if title.count > 180 { title = String(title.prefix(180)) } }
                        }
                        field("Type") {
                            Picker("Type", selection: $kind) { ForEach(Kind.writable) { Text($0.single).tag($0) } }
                                .pickerStyle(.menu).tint(Neon.text).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Eyebrow(text: "What should be remembered?")
                            // A fixed height that fits above the keyboard on the smallest phone: the text scrolls inside, the form around it.
                            TextEditor(text: $bodyText)
                                .font(.mono(13.5)).scrollContentBackground(.hidden).focused($focus, equals: .body)
                                .padding(8).background(Neon.cyan.opacity(0.03))
                                .overlay(Rectangle().stroke(focus == .body ? Neon.cyan : Neon.hair, lineWidth: 1))
                                .frame(height: 280)
                        }
                        .id(Field.body)
                        field("Connect to") {
                            TextField("", text: $connect, prompt: Text("Memory titles, separated by commas").foregroundStyle(Neon.faint))
                                .focused($focus, equals: .connect).submitLabel(.done).autocorrectionDisabled()
                        }
                        .id(Field.connect)
                    }
                    .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 40)
                    // Tapping between the fields puts the keyboard away.
                    .contentShape(Rectangle()).onTapGesture { focus = nil }
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: focus) { if let f = focus, f != .title { withAnimation(Neon.easeOut) { proxy.scrollTo(f, anchor: .top) } } }
            }
        }
        .keyboardDone()
        .foregroundStyle(Neon.text)
        .interactiveDismissDisabled(dirty)
        .onAppear(perform: load)
    }

    private func field<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow(text: label)
            content().font(.read(15)).padding(.vertical, 8).padding(.horizontal, 4)
                .background(Neon.cyan.opacity(0.03))
                .overlay(alignment: .bottom) { Rectangle().fill(Neon.hairStrong).frame(height: 1) }
        }
    }

    private func load() {
        if let id, let n = vault.byID[id] {
            title = n.title; kind = n.kind; bodyText = n.body
            connect = vault.connected(n).map(\.title).joined(separator: ", ")
        }
        original = snapshot
        focus = id == nil ? .title : nil
    }

    /// As on the Mac and like delete: with unsaved text the first Cancel only warns, a second within 3 s discards.
    private func cancel() {
        guard dirty, !armed else { return done(nil) }
        armed = true; haptic(.warning)
        toast("Unsaved changes. Cancel again to discard.")
        Task { try? await Task.sleep(for: .seconds(3)); armed = false }
    }

    private func save() {
        let titles = connect.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        do { done(try vault.save(id: id, title: title, kind: kind, body: bodyText, connect: titles)) }
        catch { toast(error.localizedDescription) }
    }
}
