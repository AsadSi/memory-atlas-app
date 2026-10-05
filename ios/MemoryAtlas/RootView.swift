import SwiftUI
import UniformTypeIdentifiers

enum Tab: Int, CaseIterable {
    case notes, atlas, library, trash
    var title: String { ["Notes", "Atlas", "Library", "Trash"][rawValue] }
}

struct Toast: Equatable {
    var message: String
    var action: String?
    var id = UUID()
    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

struct RootView: View {
    @Environment(Vault.self) private var vault
    @State private var sky = Sky()
    @State private var tab = Tab.notes
    @State private var panel: Panel?
    @State private var detent = PresentationDetent.fraction(0.55)
    @State private var trail: [String] = []
    @State private var searching = false
    @State private var query = ""
    @State private var results: [Note] = []
    @State private var kept: String?
    @State private var capturing = false
    @State private var captureText = ""
    @State private var toast: Toast?
    @State private var toastRun: (() -> Void)?
    /// Types switched off in the filter row; the sky and the Library both honour it.
    @State private var hidden: Set<Kind> = []
    @FocusState private var searchFocus: Bool
    @FocusState private var captureFocus: Bool
    @Environment(\.scenePhase) private var phase

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                SkyView(sky: sky) { hit in tapSky(hit) }
                    .ignoresSafeArea()
                    .opacity(tab == .atlas ? 1 : 0)
                if tab == .notes { NotesView(open: openNote, write: startNote, toast: { show($0) }).padding(.top, 64).transition(.opacity) }
                if tab == .library { LibraryView(hidden: hidden, open: openNote, today: openToday, toast: { show($0) }).padding(.top, 64).transition(.opacity) }
                if tab == .trash { TrashView(toast: show).padding(.top, 64).transition(.opacity) }
                VStack(spacing: 0) { topBar; if let kept, !searching, tab == .atlas { keptChip(kept) } }
                // Pages scroll under the tab bar, so fade them out before it.
                if tab != .atlas {
                    VStack { Spacer(); LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.3)], startPoint: .top, endPoint: .bottom).frame(height: 300) }
                        .ignoresSafeArea().allowsHitTesting(false)
                }
                // Tapping anywhere outside an open search or capture closes it.
                if searching || capturing {
                    Color.black.opacity(searching ? 0.25 : 0.4).ignoresSafeArea()
                        .onTapGesture { searching ? closeSearch(keep: false, clear: false) : endCapture(clear: false) }
                        .transition(.opacity)
                }
                // Only search and capture ride up on the keyboard; typing in the Library filter leaves the bar where it is.
                VStack { Spacer(); bottom(geo) }
                    .ignoresSafeArea(.keyboard, edges: searching || capturing ? [] : .bottom)
            }
            .onAppear { sky.size = geo.size; updateInsets(geo) }
            .onChange(of: panel) { updateInsets(geo) }
            .onChange(of: detent) { updateInsets(geo) }
            .onChange(of: searching) { updateInsets(geo) }
        }
        .background(.black)
        .animation(Neon.easeOut, value: tab)
        .animation(Neon.easeOut, value: searching)
        .animation(Neon.easeOut, value: capturing)
        .onChange(of: vault.version) { syncSky() }
        .onChange(of: phase) { if phase == .active { vault.reload() } }
        .sheet(item: $panel) { p in
            Group {
                switch p {
                case .note(let id):
                    NotePanel(id: id, trail: trail, open: openNote, edit: { edit(id) }, showOnMap: { showOnMap(id) }, deleted: deleted, toast: { show($0) })
                case .edit(let id):
                    EditorPanel(id: id, done: { saved in
                        detent = .fraction(0.55)
                        if let saved { panel = .note(saved.id); haptic(.success); show("Saved to your shared memory.") }
                        else { panel = id.map { .note($0) } }
                    }, toast: { show($0) })
                }
            }
            .presentationDetents([.fraction(0.55), .large], selection: $detent)
            .presentationBackground(Color(red: 3 / 255, green: 3 / 255, blue: 7 / 255).opacity(0.96))
            .presentationBackgroundInteraction(p.editing ? .disabled : .enabled(upThrough: .fraction(0.55)))
            .presentationCornerRadius(14)
            .presentationDragIndicator(.visible)
            .overlay(alignment: .bottom) { toastView }
        }
        .onChange(of: panel) { old, new in
            if case .note(let id) = new { select(id) }
            if new == nil { sky.selected = nil; sky.wake() }
        }
        .keyboardDone()
        .preferredColorScheme(.dark)
    }

    // MARK: Bars

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                ZStack {
                    Circle().stroke(Neon.cyan.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [2, 2])).frame(width: 24, height: 24)
                    Spark(color: Neon.cyan, size: 16)
                }
                VStack(alignment: .leading, spacing: 3) {
                    (Text("MEMORY") + Text("//").foregroundColor(Neon.magenta) + Text("ATLAS")).font(.display(14, .bold)).tracking(2)
                    Text(vault.inCloud ? "ICLOUD VAULT" : "ON THIS PHONE").font(.mono(7)).tracking(1.6).foregroundStyle(Neon.muted)
                }
            }
            Spacer()
            if tab == .atlas {
                Button { sky.fit(); haptic(.light) } label: {
                    Image(systemName: "scope").font(.system(size: 17)).foregroundStyle(Neon.muted).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).accessibilityLabel("Fit everything")
            }
        }
        .foregroundStyle(Neon.text)
        .padding(.horizontal, 18).frame(height: 56)
        .background(LinearGradient(colors: [.black.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .top))
    }

    private func bottom(_ geo: GeometryProxy) -> some View {
        VStack(spacing: 8) {
            if searching { searchResults(geo).transition(.opacity.combined(with: .offset(y: 10))) }
            if panel == nil { toastView }
            if capturing { captureBar }
            else if searching { searchField }
            else {
                if tab == .atlas || tab == .library, kinds.count > 1 { kindsRow }
                thumbBar; tabs
            }
        }
        .padding(.bottom, 2)
    }

    /// Search and capture sit where a thumb rests, not up by the notch.
    private var thumbBar: some View {
        HStack(spacing: 10) {
            Button(action: openSearch) {
                HStack(spacing: 10) {
                    Text(">").font(.mono(16)).foregroundStyle(Neon.cyan)
                    Text(query.isEmpty ? "search or jump to" : query).font(.mono(14)).foregroundStyle(query.isEmpty ? Neon.muted : Neon.text).lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 14).frame(height: 48)
                .background(Neon.plate, in: Chamfer(cut: 10))
                .overlay(Chamfer(cut: 10).stroke(Neon.hairStrong, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle()).accessibilityLabel("Search")
            Button(action: startNote) {
                Image(systemName: "plus").font(.system(size: 19, weight: .bold)).foregroundStyle(Color(hex: 0x0A0A00))
                    .frame(width: 54, height: 48).background(Neon.yellow, in: Chamfer(cut: 10)).shadow(color: Neon.yellow.opacity(0.35), radius: 10)
                    .overlay(alignment: .topTrailing) { if !captureText.isEmpty { Circle().fill(Neon.magenta).frame(width: 8, height: 8).padding(5) } }
            }
            .buttonStyle(PressStyle()).accessibilityLabel(captureText.isEmpty ? "New note" : "New note, draft kept")
            .contextMenu {
                Button("New note", systemImage: "square.and.pencil") { startNote() }
                Button("New memory, any type", systemImage: "doc.badge.plus") { edit(nil) }
                Button("Today's note", systemImage: "calendar") { openToday() }
            }
        }
        .padding(.horizontal, 14)
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button { if tab != t { tab = t; haptic(.selection) } } label: {
                    HStack(spacing: 5) {
                        Text(String(format: "%02d", t.rawValue + 1)).font(.mono(9)).foregroundStyle(Neon.faint)
                        Text(t.title.uppercased()).font(.display(14, .bold)).tracking(2)
                            .foregroundStyle(tab == t ? Neon.text : Neon.muted)
                        if t == .trash, !vault.trash.isEmpty { Text("\(vault.trash.count)").font(.mono(9)).foregroundStyle(Neon.yellow).baselineOffset(6) }
                    }
                    .frame(maxWidth: .infinity).frame(height: 52)
                    // The whole tab is the target, not just its letters.
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
            }
        }
        .overlay(alignment: .bottomLeading) {
            GeometryReader { g in
                let w = g.size.width / CGFloat(Tab.allCases.count)
                Rectangle().fill(Neon.magenta).frame(width: w, height: 2).shadow(color: Neon.magenta, radius: 6)
                    .offset(x: w * CGFloat(tab.rawValue), y: g.size.height - 2)
                    .animation(Neon.easeInOut, value: tab)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Neon.hair).frame(height: 1) }
        .padding(.horizontal, 12)
    }

    /// Types present in the vault, biggest first (the Mac's constellation order).
    private var kinds: [(kind: Kind, count: Int)] {
        Dictionary(grouping: vault.notes, by: \.kind).map { ($0, $1.count) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.kind.rawValue < $1.kind.rawValue }
    }

    /// The Mac's Relations filter, where the thumb is: tap a type to see only it (again to see all), hold to hide or add one.
    private var kindsRow: some View {
        let all = kinds, shown = all.filter { !hidden.contains($0.kind) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                kindChip("Everything", count: hidden.isEmpty ? "\(vault.notes.count)" : "\(shown.reduce(0) { $0 + $1.count })/\(vault.notes.count)",
                         color: Neon.text, on: hidden.isEmpty) { filter([]) }
                ForEach(all, id: \.kind) { item in
                    let k = item.kind, n = item.count
                    let solo = shown.count == 1 && shown[0].kind == k, off = hidden.contains(k)
                    kindChip(k.plural, count: "\(n)", color: k.color, on: solo, off: off) { filter(solo ? [] : Set(all.map(\.kind)).subtracting([k])) }
                        .contextMenu {
                            Button("Show only \(k.plural)", systemImage: "scope") { filter(Set(all.map(\.kind)).subtracting([k])) }
                            Button(off ? "Show \(k.plural) too" : "Hide \(k.plural)", systemImage: off ? "eye" : "eye.slash") {
                                let next = hidden.symmetricDifference([k])
                                filter(next.count == all.count ? [] : next)
                            }
                        }
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private func kindChip(_ name: String, count: String, color: Color, on: Bool, off: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Spark(color: off ? Neon.faint : color, size: 8)
                Text(name.uppercased()).font(.display(13, .bold)).tracking(1.2).foregroundStyle(off ? Neon.faint : on ? Neon.text : Neon.muted)
                Text(count).font(.mono(10)).foregroundStyle(off ? Neon.faint : color.opacity(0.85))
            }
            .padding(.horizontal, 12).frame(height: 34)
            .background(on ? color.opacity(0.12) : Neon.plate, in: Chamfer(cut: 7))
            .overlay(Chamfer(cut: 7).stroke(on ? color.opacity(0.7) : Neon.hair, lineWidth: 1))
            .frame(height: 44).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(name), \(count)\(off ? ", hidden" : "")")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint(name == "Everything" ? "Shows every type" : "Shows only this type. Touch and hold to hide it or add it back.")
    }

    private func filter(_ next: Set<Kind>) {
        guard next != hidden else { return }
        haptic(.selection)
        withAnimation(Neon.easeOut) { hidden = next }
        if case .note(let id) = panel, let k = vault.byID[id]?.kind, next.contains(k) { panel = nil }
        sky.hidden = next
        if tab == .atlas { sky.fit() } else { sky.wake() }
    }

    /// Opening or finding something of a hidden type brings that type back, as on the Mac.
    private func reveal(_ kinds: some Sequence<Kind>) {
        let next = hidden.subtracting(kinds)
        if next != hidden { hidden = next; sky.hidden = next; sky.wake() }
    }

    /// A new note: the first line is its title, the lines under it its text. It sorts itself into a collection.
    private var captureBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Eyebrow(text: "New note // first line is the title")
                Spacer()
                Button("ANY TYPE ›") { capturing = false; captureFocus = false; edit(nil) }.font(.mono(10)).foregroundStyle(Neon.cyan)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("", text: $captureText, prompt: Text("watch Frieren").foregroundStyle(Neon.faint), axis: .vertical)
                    .font(.read(16)).foregroundStyle(Neon.text).focused($captureFocus).lineLimit(1...6)
                    .padding(.vertical, 11)
                Button { endCapture() } label: { Image(systemName: "xmark").foregroundStyle(Neon.muted).frame(width: 40, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("Discard note")
                Button(action: capture) {
                    Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)).foregroundStyle(Color(hex: 0x0A0A00))
                        .frame(width: 44, height: 44).background(Neon.yellow, in: Chamfer(cut: 8))
                }
                .buttonStyle(PressStyle()).accessibilityLabel("Save note")
                .disabled(captureText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14).background(Neon.plate, in: Chamfer(cut: 12))
        .overlay(Chamfer(cut: 12).stroke(Neon.hairStrong, lineWidth: 1))
        .padding(.horizontal, 12)
    }

    /// Closing by tapping away keeps the draft for next time; only the × throws it away.
    private func endCapture(clear: Bool = true) { captureFocus = false; if clear { captureText = "" }; capturing = false }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 10) {
            Text(">").font(.mono(18)).foregroundStyle(Neon.cyan).shadow(color: Neon.cyan, radius: 4)
            TextField("", text: $query, prompt: Text("search your memory").foregroundStyle(Neon.faint))
                .font(.mono(16)).foregroundStyle(Neon.text).focused($searchFocus).autocorrectionDisabled().textInputAutocapitalization(.never)
                .submitLabel(.search).onSubmit { if !results.isEmpty { closeSearch(keep: true) } }
            Button { closeSearch(keep: false) } label: { Image(systemName: "xmark").foregroundStyle(Neon.muted).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Close search")
        }
        .padding(.leading, 16).frame(height: 54)
        .background(Neon.plate, in: Chamfer(cut: 12))
        .overlay(Chamfer(cut: 12).stroke(Neon.hairStrong, lineWidth: 1))
        .padding(.horizontal, 12)
        .onChange(of: query) { runSearch() }
    }

    private func searchResults(_ geo: GeometryProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !results.isEmpty {
                    Button { closeSearch(keep: true) } label: {
                        HStack { Image(systemName: "scope"); Text("SHOW \(results.count) ON MAP"); Spacer() }
                            .font(.mono(11)).tracking(1).foregroundStyle(Neon.cyan).padding(.horizontal, 16).frame(height: 44).contentShape(Rectangle())
                    }
                }
                ForEach(query.isEmpty ? Array(vault.notes.prefix(8)) : results) { n in
                    Button { closeSearch(keep: false); openNote(n.id) } label: { resultRow(n) }.buttonStyle(PressStyle())
                }
                if !query.isEmpty, results.isEmpty { Text("No memory matches that.").font(.mono(12)).foregroundStyle(Neon.muted).padding(30).frame(maxWidth: .infinity) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxHeight: geo.size.height * 0.38)
        .fixedSize(horizontal: false, vertical: true)
        .background(Neon.plate, in: Chamfer(cut: 14))
        .overlay(Chamfer(cut: 14).stroke(Neon.hairStrong, lineWidth: 1))
        .padding(.horizontal, 12)
    }

    private func resultRow(_ n: Note) -> some View {
        HStack(spacing: 12) {
            Spark(color: n.kind.color, size: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(highlight(n.title)).font(.display(16, .bold)).foregroundStyle(Neon.text).lineLimit(1)
                Text(n.excerpt).font(.read(12.5)).foregroundStyle(Neon.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(n.kind.single.uppercased()).font(.mono(9)).tracking(1.2).foregroundStyle(n.kind.color.opacity(0.8))
        }
        .padding(.horizontal, 16).padding(.vertical, 11).contentShape(Rectangle())
    }

    private func highlight(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        for word in query.lowercased().split(separator: " ") {
            if let r = a.range(of: word, options: .caseInsensitive) { a[r].foregroundColor = Neon.yellow }
        }
        return a
    }

    private func keptChip(_ q: String) -> some View {
        HStack(spacing: 10) {
            Text("\(sky.match?.count ?? 0) STARS · “\(q)”").font(.mono(11)).foregroundStyle(Neon.cyan)
            Button { kept = nil; sky.match = nil; sky.wake() } label: { Image(systemName: "xmark").font(.system(size: 11)).foregroundStyle(Neon.muted).frame(width: 26, height: 26) }
        }
        .padding(.leading, 12).background(Neon.plate)
        .overlay(alignment: .leading) { Rectangle().fill(Neon.cyan).frame(width: 2) }
    }

    /// The stars behind the results light up while you type, and the camera moves to them.
    private func runSearch() {
        results = vault.search(query)
        let ids = Set(results.compactMap { sky.index[$0.id] })
        sky.match = ids.isEmpty ? nil : ids
        if !ids.isEmpty, tab == .atlas { sky.fit(ids) }
        sky.wake()
    }

    private func closeSearch(keep: Bool, clear: Bool = true) {
        searchFocus = false
        withAnimation(Neon.easeOut) { searching = false }
        if keep, !results.isEmpty { reveal(results.map(\.kind)); kept = query; tab = .atlas; if let m = sky.match { sky.fit(m) } }
        else { sky.match = nil; kept = nil }
        if clear { query = "" }
        results = []
        sky.wake()
    }

    private func openSearch() {
        withAnimation(Neon.easeOut) { searching = true }
        searchFocus = true; haptic(.light)
        if !query.isEmpty { runSearch() }
    }

    // MARK: Actions

    private func tapSky(_ hit: Int?) {
        if case .edit = panel { dismissKeyboard(); return }
        if let hit {
            haptic(.light)
            openNote(sky.stars[hit].id)
        } else if panel != nil {
            panel = nil
        } else if kept != nil {
            kept = nil; sky.match = nil; sky.wake()
        }
    }

    /// Writing needs room above the keyboard, so the editor always opens full height.
    private func edit(_ id: String?) { detent = .large; panel = .edit(id) }

    private func openNote(_ id: String) {
        if let k = vault.byID[id]?.kind { reveal([k]) }
        trail = Array(([id] + trail.filter { $0 != id }).prefix(6))
        panel = .note(id)
        select(id)
    }

    private func select(_ id: String) {
        guard let i = sky.index[id] else { return }
        sky.selected = i; sky.ripple(i)
        if tab == .atlas { sky.focus(i) }
    }

    private func showOnMap(_ id: String) {
        tab = .atlas; detent = .fraction(0.55)
        if let i = sky.index[id] { sky.focus(i) }
    }

    private func deleted(_ note: Note) {
        panel = nil; haptic(.warning)
        show("Deleted “\(note.title)”.", action: "Undo") {
            guard let t = vault.trashed(id: note.id) else { return }
            do { let n = try vault.restore(t); openNote(n.id) } catch { show(error.localizedDescription) }
        }
    }

    /// The Mac's "Daily ›": today's note, made if it isn't there yet.
    private func openToday() {
        do { openNote(try vault.daily().id) } catch { show(error.localizedDescription) }
    }

    private func startNote() { capturing = true; captureFocus = true; haptic(.light) }

    private func capture() {
        do {
            let n = try vault.capture(captureText)
            captureText = ""; capturing = false; captureFocus = false
            haptic(.success)
            show(n.collection.map { "Saved to \($0)." } ?? "Saved. It is in Unsorted for now.", action: "Open") { openNote(n.id) }
        } catch { show(error.localizedDescription) }
    }

    private func syncSky() {
        sky.setGraph(vault.notes, links: vault.links)
        if case .note(let id) = panel { sky.selected = sky.index[id] }
    }

    /// Keep fitting and focusing inside the part of the sky that is not covered.
    private func updateInsets(_ geo: GeometryProxy) {
        let h = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
        let covered = searching ? h * 0.72 : panel != nil ? h * (detent == .large ? 0.9 : 0.55) + 10 : geo.safeAreaInsets.bottom + 176
        sky.insets = EdgeInsets(top: geo.safeAreaInsets.top + 70, leading: 16, bottom: covered, trailing: 16)
    }

    // MARK: Toast

    private func show(_ message: String, action: String? = nil, run: (() -> Void)? = nil) {
        let t = Toast(message: message, action: action)
        withAnimation(Neon.easeOut) { toast = t }
        toastRun = run
        Task {
            try? await Task.sleep(for: .seconds(action == nil ? 2.6 : 6))
            if toast == t { withAnimation(Neon.easeOut) { toast = nil } }
        }
    }

    @ViewBuilder private var toastView: some View {
        if let t = toast {
            HStack(spacing: 14) {
                (Text("> ").foregroundColor(Neon.yellow) + Text(t.message)).font(.mono(12)).foregroundStyle(Neon.text).lineLimit(2)
                if let a = t.action {
                    Button(a.uppercased()) { let run = toastRun; withAnimation { toast = nil }; run?() }
                        .font(.display(12, .bold)).tracking(1.8).foregroundStyle(Neon.yellow)
                }
            }
            .padding(.vertical, 9).padding(.horizontal, 14)
            .background(Neon.plate)
            .overlay(alignment: .leading) { Rectangle().fill(Neon.yellow).frame(width: 2) }
            .transition(.opacity.combined(with: .offset(y: 10)))
            .padding(.bottom, 8)
        }
    }
}

// MARK: Notes

/// Your own notes, sorted into collections: what you read. The rest of the vault is for the AIs.
struct NotesView: View {
    @Environment(Vault.self) private var vault
    var open: (String) -> Void
    var write: () -> Void
    var toast: (String) -> Void = { _ in }
    @State private var filter = ""
    @State private var collection: String?

    var body: some View {
        let mine = vault.notes.filter { $0.kind == .personal }, collections = vault.collections
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Eyebrow(text: "Your notes").padding(.top, -12)
                Text("NOTES").font(.display(30, .bold)).tracking(1).foregroundStyle(Neon.text).padding(.top, 2)
                HStack(spacing: 8) {
                    Text(">").font(.mono(14)).foregroundStyle(Neon.cyan)
                    TextField("", text: $filter, prompt: Text("search notes or a collection…").foregroundStyle(Neon.faint)).font(.mono(14)).foregroundStyle(Neon.text)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
                }
                .padding(.vertical, 10).overlay(alignment: .bottom) { Rectangle().fill(Neon.hairStrong).frame(height: 1) }
                .padding(.top, 12)
                if !vault.loaded {
                    ProgressView().tint(Neon.cyan).frame(maxWidth: .infinity).padding(40)
                } else if !filter.isEmpty {
                    // A collection's name finds the whole collection: "watch list" lists everything in Watch list.
                    let named = collections.filter { $0.name.localizedCaseInsensitiveContains(filter) }
                    let shown = Set(named.flatMap { $0.notes.map(\.id) })
                    ForEach(named, id: \.name) { group($0.name, Kind.personal.color, $0.notes) }
                    group(named.isEmpty ? "Best matches" : "Other matches", Neon.cyan, vault.search(filter).filter { $0.kind == .personal && !shown.contains($0.id) })
                    if named.isEmpty, !vault.search(filter).contains(where: { $0.kind == .personal }) {
                        Text("No note or collection matches that.").font(.mono(12)).foregroundStyle(Neon.muted).padding(40).frame(maxWidth: .infinity)
                    }
                } else if let collection {
                    Button { self.collection = nil } label: {
                        Text("‹ ALL NOTES").font(.display(13, .bold)).tracking(1.6).foregroundStyle(Neon.cyan).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle()).padding(.top, 8)
                    group(collection, Kind.personal.color, collections.first { $0.name == collection }?.notes ?? [])
                } else {
                    Button(action: write) {
                        HStack(spacing: 12) {
                            Text("+").font(.mono(22)).foregroundStyle(Neon.yellow).shadow(color: Neon.yellow.opacity(0.5), radius: 6)
                            Text("Write a note").font(.display(18)).foregroundStyle(Neon.muted)
                            Spacer()
                        }
                        .padding(.vertical, 14).padding(.horizontal, 4).contentShape(Rectangle())
                        .overlay(alignment: .bottom) { Rectangle().fill(Neon.hairStrong).frame(height: 1) }
                    }
                    .buttonStyle(PressStyle()).padding(.top, 14)
                    group("Today", Neon.yellow, mine.filter { Calendar.current.isDateInToday($0.modified) })
                    if !collections.isEmpty {
                        Section {
                            ForEach(collections, id: \.name) { c in
                                Button { collection = c.name; haptic(.selection) } label: { CollectionCard(name: c.name, notes: c.notes) }
                                    .buttonStyle(PressStyle()).padding(.bottom, 2)
                            }
                        } header: { header("Collections", Kind.personal.color, collections.count) }
                    }
                    group("Unsorted", Neon.muted, mine.filter { $0.collection == nil }, action: ("SORT ›", sortUnsorted))
                    if mine.isEmpty {
                        Text("Nothing here yet. Write a note and it finds its own collection.").font(.mono(12)).foregroundStyle(Neon.muted)
                            .multilineTextAlignment(.center).padding(40).frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 200)
        }
        .scrollDismissesKeyboard(.immediately)
        .refreshable { vault.reload() }
        .accessibilityIdentifier("notes")
    }

    private func header(_ title: String, _ c: Color, _ count: Int, action: (label: String, run: () -> Void)? = nil) -> some View {
        HStack(spacing: 10) {
            Spark(color: c, size: 9)
            Text(title.uppercased()).font(.mono(11)).tracking(2).foregroundStyle(c)
            Text("\(count)").font(.mono(11)).foregroundStyle(Neon.faint)
            Rectangle().fill(LinearGradient(colors: [c.opacity(0.4), .clear], startPoint: .leading, endPoint: .trailing)).frame(height: 1)
            if let action {
                Button(action.label, action: action.run).font(.mono(11)).tracking(1.2).foregroundStyle(Neon.cyan)
                    .frame(minHeight: 44).contentShape(Rectangle()).buttonStyle(PressStyle())
            }
        }
        .padding(.top, 26).padding(.bottom, 8)
    }

    /// Try the rules again on everything in Unsorted, as atlas.py `sort_unsorted` does on the Mac.
    private func sortUnsorted() {
        do { let n = try vault.sortUnsorted(); haptic(n > 0 ? .success : .light); toast(n > 0 ? "Sorted \(n) note\(n == 1 ? "" : "s")." : "Nothing else fits a collection yet.") }
        catch { toast(error.localizedDescription) }
    }

    @ViewBuilder private func group(_ title: String, _ c: Color, _ notes: [Note], action: (label: String, run: () -> Void)? = nil) -> some View {
        if !notes.isEmpty {
            Section {
                ForEach(notes.map { (key: title + $0.id, note: $0) }, id: \.key) { row in
                    Button { open(row.note.id) } label: {
                        NoteCard(note: row.note, meta: "\((row.note.collection ?? "Unsorted").uppercased()) · \(ago(row.note.modified))")
                    }
                    .buttonStyle(PressStyle()).padding(.bottom, 2)
                }
            } header: { header(title, c, notes.count, action: action) }
        }
    }
}

struct CollectionCard: View {
    var name: String
    var notes: [Note]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.display(20, .bold)).foregroundStyle(Neon.text).multilineTextAlignment(.leading)
            Text(notes.prefix(4).map(\.title).joined(separator: " · ")).font(.read(13)).foregroundStyle(Neon.muted).lineLimit(2).multilineTextAlignment(.leading)
            Text("\(notes.count) NOTE\(notes.count == 1 ? "" : "S") · \(ago(notes[0].modified))").font(.mono(10)).tracking(0.6).foregroundStyle(Neon.faint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 11).padding(.leading, 16).padding(.trailing, 8)
        .overlay(alignment: .topLeading) { Rectangle().fill(Kind.personal.color).frame(width: 2, height: 26).shadow(color: Kind.personal.color, radius: 4).padding(.top, 13) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: Library + Trash

struct LibraryView: View {
    @Environment(Vault.self) private var vault
    var hidden: Set<Kind> = []
    var open: (String) -> Void
    var today: () -> Void = {}
    var toast: (String) -> Void = { _ in }
    @State private var filter = ""
    @State private var picking = false
    @State private var pickError: String?
    @State private var allDue = false

    var body: some View {
        ScrollView {
            // Lazy, with each group's cards as direct children, so a vault of hundreds only builds what's on screen.
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    Eyebrow(text: "Library")
                    Spacer()
                    Button(action: today) {
                        Text("TODAY ›").font(.display(13, .bold)).tracking(1.6).foregroundStyle(Neon.cyan).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle()).accessibilityLabel("Today's note")
                }
                .padding(.top, -12)
                Text("EVERYTHING YOU KNOW").font(.display(30, .bold)).tracking(1).foregroundStyle(Neon.text).padding(.top, -10)
                vaultRow
                HStack(spacing: 8) {
                    Text(">").font(.mono(14)).foregroundStyle(Neon.cyan)
                    TextField("", text: $filter, prompt: Text("filter…").foregroundStyle(Neon.faint)).font(.mono(14)).foregroundStyle(Neon.text)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                .padding(.vertical, 10).overlay(alignment: .bottom) { Rectangle().fill(Neon.hairStrong).frame(height: 1) }
                .padding(.top, 12)
                .submitLabel(.search)
                if !vault.loaded {
                    ProgressView().tint(Neon.cyan).frame(maxWidth: .infinity).padding(40)
                } else if !filter.isEmpty {
                    group("Best matches", Neon.cyan, vault.search(filter).filter { !hidden.contains($0.kind) })
                } else if vault.notes.isEmpty {
                    Text("No memories yet. Tap + to begin.").font(.mono(12)).foregroundStyle(Neon.muted).padding(40).frame(maxWidth: .infinity)
                } else {
                    let notes = vault.notes.filter { !hidden.contains($0.kind) }
                    group("Pinned", Neon.cyan, vault.pinnedNotes.filter { !hidden.contains($0.kind) })
                    dueGroup(vault.due().filter { !hidden.contains($0.note.kind) })
                    group("Recently touched", Neon.yellow, Array(notes.prefix(4)))
                    let byKind = Dictionary(grouping: notes, by: \.kind)
                    ForEach(byKind.keys.sorted { byKind[$0]!.count > byKind[$1]!.count }) { k in
                        group(k.plural, k.color, byKind[k]!.sorted { $0.title.lowercased() < $1.title.lowercased() })
                    }
                    let health = vault.health
                    // Leave-alone keys go in the vault's shared state file, so the Mac stops listing them too.
                    group("Not linked to anything", Neon.magenta, health.unlinked.filter { !hidden.contains($0.kind) }, leave: ("Leave alone", { "orphan:\($0.id)" }))
                    group("Same title, same type", Neon.magenta, health.sameTitle.filter { !hidden.contains($0.kind) }, leave: ("Not the same", { Vault.twinKey($0.id) }))
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 200)
        }
        .scrollDismissesKeyboard(.immediately)
        .refreshable { vault.reload() }
        .accessibilityIdentifier("library")
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            do { try vault.connect(folder: result.get()); pickError = nil } catch { pickError = error.localizedDescription }
        }
    }

    /// Where the memories live. Picking the "Memory Atlas" folder in iCloud Drive shares them with the Mac.
    private var vaultRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Spark(color: vault.inCloud ? Neon.cyan : Neon.yellow, size: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow(text: "Vault")
                    Text(vault.inCloud ? "iCloud Drive / \(vault.root?.lastPathComponent ?? "")" : "On this phone only")
                        .font(.display(15, .bold)).foregroundStyle(Neon.text)
                }
                Spacer()
                Button(vault.inCloud ? "CHANGE" : "CONNECT") { picking = true }
                    .font(.display(12, .bold)).tracking(1.6).foregroundStyle(vault.inCloud ? Neon.muted : Color(hex: 0x0A0A00))
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(vault.inCloud ? Color.clear : Neon.yellow, in: Chamfer(cut: 6))
                    .buttonStyle(PressStyle())
            }
            if !vault.inCloud {
                Text("Pick the Memory Atlas folder in iCloud Drive to share memories with your Mac, Claude and Codex.")
                    .font(.read(13)).foregroundStyle(Neon.muted)
            }
            if let pickError { Text(pickError).font(.mono(11)).foregroundStyle(Neon.magenta) }
        }
        .padding(12).background(Neon.cyan.opacity(0.04))
        .overlay(alignment: .leading) { Rectangle().fill(vault.inCloud ? Neon.cyan : Neon.yellow).frame(width: 2) }
        .padding(.top, 14)
    }

    private func header(_ title: String, _ c: Color, _ count: Int) -> some View {
        HStack(spacing: 10) {
            Spark(color: c, size: 9)
            Text(title.uppercased()).font(.mono(11)).tracking(2).foregroundStyle(c)
            Text("\(count)").font(.mono(11)).foregroundStyle(Neon.faint)
            Rectangle().fill(LinearGradient(colors: [c.opacity(0.4), .clear], startPoint: .leading, endPoint: .trailing)).frame(height: 1)
        }
        .padding(.top, 26).padding(.bottom, 8)
    }

    @ViewBuilder private func group(_ title: String, _ c: Color, _ notes: [Note], leave: (label: String, key: (Note) -> String)? = nil) -> some View {
        if !notes.isEmpty {
            Section {
                // A note can sit in two groups (recent and its type), so each row is keyed by group too.
                ForEach(notes.map { (key: title + $0.id, note: $0) }, id: \.key) { row in
                    Button { open(row.note.id) } label: { NoteCard(note: row.note) }.buttonStyle(PressStyle()).padding(.bottom, 2)
                        .contextMenu {
                            if let leave {
                                Button(leave.label, systemImage: "checkmark") {
                                    do { try vault.dismiss(leave.key(row.note)) } catch { toast(error.localizedDescription) }
                                }
                            }
                        }
                }
            } header: { header(title, c, notes.count) }
        }
    }

    /// The Mac's Due list: tick a task here and its line in the note flips.
    @ViewBuilder private func dueGroup(_ tasks: [Vault.DueTask]) -> some View {
        if !tasks.isEmpty {
            Section {
                // The first 8, as on the Mac, so a long list doesn't bury the Library.
                ForEach(allDue ? tasks : Array(tasks.prefix(8))) { t in
                    HStack(alignment: .top, spacing: 4) {
                        Button {
                            do { _ = try vault.toggleTask(t.note, line: t.line); haptic(.success) } catch { toast(error.localizedDescription) }
                        } label: {
                            Rectangle().stroke(t.group == .overdue ? Neon.magenta : Neon.hairStrong, lineWidth: 1).frame(width: 14, height: 14)
                                .frame(width: 40, height: 40).contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle()).accessibilityLabel("Done: \(t.text)")
                        Button { open(t.note.id) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(MarkdownView.inline(t.text)).font(.read(14.5)).foregroundStyle(Neon.prose).multilineTextAlignment(.leading)
                                Text(t.label.uppercased()).font(.mono(10)).tracking(0.6).foregroundStyle(t.group == .overdue ? Neon.magenta : Neon.faint).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9).contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                if tasks.count > 8 {
                    Button { allDue.toggle() } label: {
                        Text(allDue ? "SHOW FEWER" : "SHOW ALL \(tasks.count)").font(.mono(11)).tracking(1).foregroundStyle(Neon.cyan)
                            .frame(minHeight: 44).padding(.leading, 44).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
            } header: { header("Due", Neon.magenta, tasks.count) }
        }
    }
}

struct NoteCard: View {
    var note: Note
    var meta: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(note.title).font(.display(17, .bold)).foregroundStyle(Neon.text).multilineTextAlignment(.leading)
            if !note.excerpt.isEmpty { Text(note.excerpt).font(.read(13)).foregroundStyle(Neon.muted).lineLimit(2).multilineTextAlignment(.leading) }
            Text(meta ?? "\(note.kind.single.uppercased()) · \(ago(note.modified))").font(.mono(10)).tracking(0.6).foregroundStyle(Neon.faint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 11).padding(.leading, 16).padding(.trailing, 8)
        .overlay(alignment: .topLeading) { Rectangle().fill(note.kind.color).frame(width: 2, height: 18).shadow(color: note.kind.color, radius: 4).padding(.top, 13) }
        .contentShape(Rectangle())
    }
}

struct TrashView: View {
    @Environment(Vault.self) private var vault
    var toast: (String, String?, (() -> Void)?) -> Void

    init(toast: @escaping (String, String?, (() -> Void)?) -> Void) { self.toast = toast }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Eyebrow(text: "Vault trash")
                Text("DELETED").font(.display(30, .bold)).tracking(1).foregroundStyle(Neon.text).padding(.top, 2)
                Text("Deleted memories wait here as files. Put one back and it returns with its links.")
                    .font(.read(13)).foregroundStyle(Neon.muted).padding(.top, 6).padding(.bottom, 14)
                if vault.trash.isEmpty {
                    Text("The trash is empty.").font(.mono(12)).foregroundStyle(Neon.muted).padding(40).frame(maxWidth: .infinity)
                }
                ForEach(vault.trash, id: \.url) { n in
                    VStack(alignment: .leading, spacing: 6) {
                        NoteCard(note: n, meta: "\(n.kind.single.uppercased()) · deleted \(ago(n.modified))")
                        NeonButton(title: "↶ Put back") {
                            do { let r = try vault.restore(n); toast("Put back “\(r.title)”.", nil, nil) }
                            catch { toast(error.localizedDescription, nil, nil) }
                        }
                        .padding(.leading, 16)
                    }
                    .padding(.bottom, 10)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 90)
        }
    }
}

enum Haptic { case light, selection, success, warning }

/// Drop the keyboard from whichever field has it.
func dismissKeyboard() { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }

extension View {
    /// A Done key above the keyboard, so no field can trap you. Once per screen: each sheet gets its own.
    func keyboardDone() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done", action: dismissKeyboard).font(.display(16, .bold)).tint(Neon.cyan).accessibilityLabel("Hide keyboard")
            }
        }
    }
}

func haptic(_ kind: Haptic) {
    switch kind {
    case .light: UIImpactFeedbackGenerator(style: .light).impactOccurred()
    case .selection: UISelectionFeedbackGenerator().selectionChanged()
    case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
    case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}
