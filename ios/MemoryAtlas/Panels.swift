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
    @State private var linking = false
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        if let note = vault.byID[id] {
            let c = note.kind.color, parts = NoteFile.stripFront(note.body), links = vault.neighbours(of: id)
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    trailView(note)
                    Spacer(minLength: 8)
                    let pinned = vault.pinned.contains(id)
                    icon(pinned ? "star.fill" : "star", pinned ? "Unpin" : "Pin") {
                        do { try vault.togglePin(id); haptic(.light); toast(pinned ? "Unpinned." : "Pinned.") } catch { toast(error.localizedDescription) }
                    }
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
                            if note.kind == .personal { Spacer(minLength: 4); collectionMenu(note) }
                        }
                        Text(note.title.uppercased())
                            .font(.display(30, .bold)).foregroundStyle(.white)
                            .shadow(color: c.opacity(0.45), radius: 9)
                            .padding(.top, 10).padding(.bottom, 8)
                            .fixedSize(horizontal: false, vertical: true)
                        if let d = parts.meta["description"] {
                            Text(MarkdownView.inline(d)).font(.read(15)).foregroundStyle(Color(hex: 0xC3D6E2)).lineSpacing(4).padding(.bottom, 10)
                        }
                        Text("Updated \(ago(note.modified))" + (note.by.map { " by \($0 == "you" ? "you" : $0.capitalized)" } ?? "")).font(.mono(11)).foregroundStyle(Neon.muted).padding(.bottom, 18)
                        if vault.opensAsFile(note) {
                            NeonButton(title: vault.attachment(of: note) == nil ? "Open HTML document ↗" : "Open attachment ↗", primary: true) {
                                do { preview = try vault.preview(note) } catch { toast(error.localizedDescription) }
                            }
                            .padding(.bottom, 20)
                        }
                        HStack {
                            Eyebrow(text: links.isEmpty ? "Not linked to anything" : "Linked", color: links.isEmpty ? Neon.magenta : Neon.muted)
                            Spacer()
                            Button { linking = true } label: {
                                Text("+ LINK TO…").font(.display(12, .bold)).tracking(1.4).foregroundStyle(Neon.cyan).frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(PressStyle())
                        }
                        if !links.isEmpty {
                            FlowLayout(spacing: 14, lineSpacing: 2) {
                                ForEach(links) { l in
                                    Button { open(l.id) } label: {
                                        HStack(spacing: 7) { Spark(color: l.kind.color, size: 8); Text(l.title).font(.display(14)).foregroundStyle(Color(hex: 0xA9C0CF)).lineLimit(1) }
                                            .frame(height: 30)
                                    }
                                    .buttonStyle(PressStyle())
                                }
                            }
                            .padding(.bottom, 20)
                        } else {
                            Spacer().frame(height: 12)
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
            .alert("New collection", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Move") { move(note, to: newName) }
            }
            .quickLookPreview($preview)
            .sheet(isPresented: $linking) {
                LinkPicker(note: note, toast: toast)
                    .presentationDetents([.large])
                    .presentationBackground(Color(red: 3 / 255, green: 3 / 255, blue: 7 / 255))
            }
        } else {
            VStack { Spacer(); Text("That memory no longer exists.").font(.mono(12)).foregroundStyle(Neon.muted); Spacer() }
        }
    }

    /// Where the note is sorted; pick another collection or name a new one, and it moves.
    private func collectionMenu(_ note: Note) -> some View {
        Menu {
            ForEach(vault.collections.map(\.name).sorted(), id: \.self) { name in
                Button { move(note, to: name) } label: { if name == note.collection { Label(name, systemImage: "checkmark") } else { Text(name) } }
            }
            Button("Unsorted") { move(note, to: "") }
            Button("New collection…", systemImage: "plus") { newName = ""; naming = true }
        } label: {
            HStack(spacing: 4) {
                Text("IN \((note.collection ?? "Unsorted").uppercased())").lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.mono(11)).tracking(1.2).foregroundStyle(Kind.personal.color).frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Collection: \(note.collection ?? "Unsorted")")
    }

    private func move(_ note: Note, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard name != (note.collection ?? "") else { return }
        do { try vault.move(note, to: name); haptic(.success); toast(name.isEmpty ? "Moved to Unsorted." : "Moved to \(name).") }
        catch { toast(error.localizedDescription) }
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
    @State private var collection = ""
    @State private var original = ""
    @State private var armed = false
    @FocusState private var focus: Field?
    enum Field { case title, body, connect }

    private var dirty: Bool { snapshot != original }
    private var snapshot: String { [title, kind.rawValue, bodyText, connect, collection].joined(separator: "\u{1F}") }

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
            .contentShape(Rectangle()).onTapGesture { focus = nil }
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
                        if kind == .personal {
                            field("Collection") {
                                TextField("", text: $collection, prompt: Text("Empty sorts it for you").foregroundStyle(Neon.faint))
                                    .autocorrectionDisabled().submitLabel(.next).onSubmit { focus = .body }
                            }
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
                    .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 160)
                    // Tapping between the fields puts the keyboard away.
                    .contentShape(Rectangle()).onTapGesture { focus = nil }
                }
                .scrollDismissesKeyboard(.interactively)
                // Scroll once the keyboard has risen, or the field ends up under it on a small phone.
                .onChange(of: focus) {
                    guard let f = focus, f != .title else { return }
                    Task { try? await Task.sleep(for: .milliseconds(350)); withAnimation(Neon.easeOut) { proxy.scrollTo(f, anchor: f == .connect ? .center : .top) } }
                }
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
            title = n.title; kind = n.kind; bodyText = n.body; collection = n.collection ?? ""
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
        // A new note with the collection left empty sorts itself; on an edit, empty means Unsorted.
        let c: String? = kind == .personal && (id != nil || !collection.isEmpty) ? collection : nil
        do { done(try vault.save(id: id, title: title, kind: kind, body: bodyText, connect: titles, collection: c)) }
        catch { toast(error.localizedDescription) }
    }
}

/// Link one note to several at once: suggestions by shared title words, or search; tick as many as fit.
struct LinkPicker: View {
    @Environment(Vault.self) private var vault
    @Environment(\.dismiss) private var dismiss
    let note: Note
    var toast: (String) -> Void
    @State private var query = ""
    @State private var picked: [Note] = []

    var body: some View {
        let shown = query.isEmpty ? vault.suggestions(for: note) : vault.search(query).filter { $0.id != note.id }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow(text: "Link to")
                    Text(note.title.uppercased()).font(.display(20, .bold)).foregroundStyle(Neon.text).lineLimit(1)
                }
                Spacer()
                Button("CLOSE") { dismiss() }.font(.display(13, .bold)).tracking(1.6).foregroundStyle(Neon.muted).frame(minHeight: 44).buttonStyle(PressStyle())
                NeonButton(title: picked.isEmpty ? "Link" : "Link \(picked.count)", primary: true, action: save).disabled(picked.isEmpty).opacity(picked.isEmpty ? 0.4 : 1)
            }
            .padding(.horizontal, 20).padding(.top, 18)
            HStack(spacing: 8) {
                Text(">").font(.mono(15)).foregroundStyle(Neon.cyan)
                TextField("", text: $query, prompt: Text("search for more").foregroundStyle(Neon.faint))
                    .font(.mono(15)).foregroundStyle(Neon.text).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
            }
            .padding(.vertical, 10).overlay(alignment: .bottom) { Rectangle().fill(Neon.hairStrong).frame(height: 1) }
            .padding(.horizontal, 20).padding(.top, 10)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Eyebrow(text: query.isEmpty ? "Suggested · shares words with the title" : "Matches").padding(.top, 16).padding(.bottom, 6)
                    if shown.isEmpty { Text(query.isEmpty ? "No suggestions. Search for a memory to link." : "No memory matches that.").font(.mono(12)).foregroundStyle(Neon.muted).padding(.vertical, 24) }
                    ForEach(shown) { n in
                        let on = picked.contains { $0.id == n.id }
                        Button { if on { picked.removeAll { $0.id == n.id } } else { picked.append(n) }; haptic(.selection) } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Rectangle().stroke(on ? Neon.cyan : Neon.hairStrong, lineWidth: 1).frame(width: 16, height: 16)
                                    if on { Sparkle().fill(Neon.cyan).frame(width: 9, height: 9) }
                                }
                                NoteCard(note: n)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .keyboardDone()
    }

    private func save() {
        do { try vault.link(note, to: picked); haptic(.success); toast("Linked to \(picked.count) \(picked.count == 1 ? "memory" : "memories")."); dismiss() }
        catch { toast(error.localizedDescription) }
    }
}
