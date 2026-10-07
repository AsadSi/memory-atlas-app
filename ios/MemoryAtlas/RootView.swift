import SwiftUI
import UniformTypeIdentifiers

enum Tab: Int, CaseIterable {
    case atlas, library, trash
    var title: String { ["Atlas", "Library", "Trash"][rawValue] }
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
    @State private var tab = Tab.atlas
    @State private var panel: Panel?
    @State private var detent = PresentationDetent.fraction(0.55)
    @State private var trail: [String] = []
    /// The notes opened before this one in the same sheet, so a swipe right goes back through them.
    @State private var back: [String] = []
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
    /// The collection open in the Library, lifted here so a swipe right leaves it before it leaves the tab.
    @State private var collection: String?
    @FocusState private var searchFocus: Bool
    @FocusState private var captureFocus: Bool
    @Environment(\.scenePhase) private var phase

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                SkyView(sky: sky) { hit in tapSky(hit) }
                    .ignoresSafeArea()
                    .opacity(tab == .atlas ? 1 : 0)
                // A drag on the sky pans it, so on the map only a swipe from the screen's edge changes tabs.
                if tab == .atlas {
                    HStack {
                        Color.clear.frame(width: 22).contentShape(Rectangle()).swipe(right: { step(-1) })
                        Spacer()
                        Color.clear.frame(width: 22).contentShape(Rectangle()).swipe(left: { step(1) })
                    }
                    .ignoresSafeArea()
                }
                if tab == .library { LibraryView(hidden: hidden, collection: $collection, open: openNote, today: openToday, toast: { show($0) }).swipe(left: { step(1) }, right: { if collection != nil { collection = nil } else { step(-1) } }, follow: 0.35).padding(.top, 8).transition(.opacity) }
                if tab == .trash { TrashView(toast: show).swipe(right: { step(-1) }, follow: 0.35).padding(.top, 8).transition(.opacity) }
                if tab == .atlas { VStack(spacing: 0) { topBar; if let kept, !searching { keptChip(kept) } } }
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
        .animation(Ink.easeOut, value: tab)
        .animation(Ink.easeOut, value: searching)
        .animation(Ink.easeOut, value: capturing)
        .onChange(of: vault.version) { syncSky() }
        .onChange(of: phase) { if phase == .active { vault.reload() } }
        .sheet(item: $panel) { p in
            Group {
                switch p {
                case .note(let id):
                    NotePanel(id: id, trail: trail, open: openNote, back: goBack, edit: { edit(id) }, showOnMap: { showOnMap(id) }, deleted: deleted, toast: { show($0) })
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
            if new == nil { back = []; sky.selected = nil; sky.wake() }
        }
        .keyboardDone()
        .preferredColorScheme(.dark)
    }

    // MARK: Bars

    private var topBar: some View {
        HStack(spacing: 12) {
            Spacer()
            if tab == .atlas {
                Button { sky.fit(); haptic(.light) } label: {
                    Image(systemName: "scope").font(.system(size: 17)).foregroundStyle(Ink.muted).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).accessibilityLabel("Fit everything")
            }
        }
        .foregroundStyle(Ink.text)
        .padding(.horizontal, 18).frame(height: 56)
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
                    Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(Ink.muted)
                    Text(query.isEmpty ? "Search or jump to" : query).font(.read(15)).foregroundStyle(query.isEmpty ? Ink.muted : Ink.text).lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 14).frame(height: 48)
                .background(Ink.plate, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle()).accessibilityLabel("Search")
            Button(action: startNote) {
                Image(systemName: "square.and.pencil").font(.system(size: 22, weight: .regular)).foregroundStyle(Ink.text)
                    .frame(width: 48, height: 48).contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) { if !captureText.isEmpty { Circle().fill(Ink.accent).frame(width: 6, height: 6).padding(8) } }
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
                        Text(t.title).font(.read(15, tab == t ? .semibold : .regular))
                            .foregroundStyle(tab == t ? Ink.text : Ink.faint)
                        if t == .trash, !vault.trash.isEmpty { Text("\(vault.trash.count)").font(.read(11)).foregroundStyle(Ink.muted).baselineOffset(6) }
                    }
                    .frame(maxWidth: .infinity).frame(height: 52)
                    // The whole tab is the target, not just its letters.
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
            }
        }
        .padding(.horizontal, 12)
    }

    /// Types present in the vault, personal notes first, then biggest first (as the Mac lists them).
    private var kinds: [(kind: Kind, count: Int)] {
        // Your own notes come first, then the rest by size.
        Dictionary(grouping: vault.notes, by: \.kind).map { ($0, $1.count) }
            .sorted { ($0.kind == .personal) != ($1.kind == .personal) ? $0.kind == .personal : $0.count != $1.count ? $0.count > $1.count : $0.kind.rawValue < $1.kind.rawValue }
    }

    /// The Mac's Relations filter, where the thumb is: tap a type to see only it (again to see all), hold to hide or add one.
    private var kindsRow: some View {
        let all = kinds, shown = all.filter { !hidden.contains($0.kind) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                kindChip("Everything", count: hidden.isEmpty ? "\(vault.notes.count)" : "\(shown.reduce(0) { $0 + $1.count })/\(vault.notes.count)",
                         color: Ink.text, on: hidden.isEmpty) { filter([]) }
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
                Spark(color: off ? Ink.faint : color, size: 8)
                Text(name).font(.display(13, .bold)).foregroundStyle(off ? Ink.faint : on ? Ink.text : Ink.muted)
                Text(count).font(.read(12)).foregroundStyle(Ink.faint)
            }
            .padding(.horizontal, 12).frame(height: 34)
            .background(on ? Ink.raised : Ink.plate, in: Capsule())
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
        withAnimation(Ink.easeOut) { hidden = next }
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
                Eyebrow(text: "New note · first line is the title")
                Spacer()
                Button("Any type") { capturing = false; captureFocus = false; edit(nil) }.font(.read(13)).foregroundStyle(Ink.accent)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("", text: $captureText, prompt: Text("watch Frieren").foregroundStyle(Ink.faint), axis: .vertical)
                    .font(.read(16)).foregroundStyle(Ink.text).focused($captureFocus).lineLimit(1...6)
                    .padding(.vertical, 11)
                Button { endCapture() } label: { Image(systemName: "xmark").foregroundStyle(Ink.muted).frame(width: 40, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("Discard note")
                Button(action: capture) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30)).foregroundStyle(Ink.text)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(PressStyle()).accessibilityLabel("Save note")
                .disabled(captureText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14).background(Ink.plate, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        
        .padding(.horizontal, 12)
    }

    /// Closing by tapping away keeps the draft for next time; only the × throws it away.
    private func endCapture(clear: Bool = true) { captureFocus = false; if clear { captureText = "" }; capturing = false }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(Ink.muted)
            TextField("", text: $query, prompt: Text("Search your memory").foregroundStyle(Ink.faint))
                .font(.read(16)).foregroundStyle(Ink.text).focused($searchFocus).autocorrectionDisabled().textInputAutocapitalization(.never)
                .submitLabel(.search).onSubmit { if !results.isEmpty { closeSearch(keep: true) } }
            Button { closeSearch(keep: false) } label: { Image(systemName: "xmark").foregroundStyle(Ink.muted).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Close search")
        }
        .padding(.leading, 16).frame(height: 54)
        .background(Ink.plate, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 12)
        .onChange(of: query) { runSearch() }
    }

    private func searchResults(_ geo: GeometryProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !results.isEmpty {
                    Button { closeSearch(keep: true) } label: {
                        HStack { Image(systemName: "scope"); Text("Show \(results.count) on map"); Spacer() }
                            .font(.read(13)).foregroundStyle(Ink.accent).padding(.horizontal, 16).frame(height: 44).contentShape(Rectangle())
                    }
                }
                ForEach(query.isEmpty ? Array(vault.notes.prefix(8)) : results) { n in
                    Button { closeSearch(keep: false); openNote(n.id) } label: { resultRow(n) }.buttonStyle(PressStyle())
                }
                if !query.isEmpty, results.isEmpty { Text("No memory matches that.").font(.read(14)).foregroundStyle(Ink.muted).padding(30).frame(maxWidth: .infinity) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxHeight: geo.size.height * 0.38)
        .fixedSize(horizontal: false, vertical: true)
        .background(Ink.plate, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        
        .padding(.horizontal, 12)
    }

    private func resultRow(_ n: Note) -> some View {
        HStack(spacing: 12) {
            Spark(color: n.kind.color, size: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(highlight(n.title)).font(.display(16, .bold)).foregroundStyle(Ink.text).lineLimit(1)
                Text(n.excerpt).font(.read(12.5)).foregroundStyle(Ink.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(n.kind.single).font(.read(13)).foregroundStyle(n.kind.color.opacity(0.8))
        }
        .padding(.horizontal, 16).padding(.vertical, 11).contentShape(Rectangle())
    }

    private func highlight(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        for word in query.lowercased().split(separator: " ") {
            if let r = a.range(of: word, options: .caseInsensitive) { a[r].foregroundColor = Ink.accent }
        }
        return a
    }

    private func keptChip(_ q: String) -> some View {
        HStack(spacing: 10) {
            Text("\(sky.match?.count ?? 0) stars · “\(q)”").font(.read(13)).foregroundStyle(Ink.text)
            Button { kept = nil; sky.match = nil; sky.wake() } label: { Image(systemName: "xmark").font(.system(size: 11)).foregroundStyle(Ink.muted).frame(width: 26, height: 26) }
        }
        .padding(.leading, 14).padding(.trailing, 4).background(Ink.plate, in: Capsule())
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
        withAnimation(Ink.easeOut) { searching = false }
        if keep, !results.isEmpty { reveal(results.map(\.kind)); kept = query; tab = .atlas; if let m = sky.match { sky.fit(m) } }
        else { sky.match = nil; kept = nil }
        if clear { query = "" }
        results = []
        sky.wake()
    }

    private func openSearch() {
        withAnimation(Ink.easeOut) { searching = true }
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
        if case .note(let current) = panel, current != id { back.append(current) }
        present(id)
    }

    private func present(_ id: String) {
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

    /// Swipe right on a note: the one before it, or out to where it was opened from.
    private func goBack() {
        if let previous = back.popLast() { present(previous) } else { panel = nil }
    }

    /// A swipe moves one tab along; there is no tab past either end.
    private func step(_ by: Int) {
        if let t = Tab(rawValue: tab.rawValue + by) { tab = t }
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
        withAnimation(Ink.easeOut) { toast = t }
        toastRun = run
        Task {
            try? await Task.sleep(for: .seconds(action == nil ? 2.6 : 6))
            if toast == t { withAnimation(Ink.easeOut) { toast = nil } }
        }
    }

    @ViewBuilder private var toastView: some View {
        if let t = toast {
            HStack(spacing: 14) {
                Text(t.message).font(.read(14)).foregroundStyle(Ink.text).lineLimit(2)
                if let a = t.action {
                    Button(a) { let run = toastRun; withAnimation { toast = nil }; run?() }
                        .font(.read(14, .semibold)).foregroundStyle(Ink.accent)
                }
            }
            .padding(.vertical, 11).padding(.horizontal, 16)
            .background(Ink.raised, in: Capsule())
            .transition(.opacity.combined(with: .offset(y: 10)))
            .padding(.bottom, 8)
        }
    }
}

struct CollectionCard: View {
    @Environment(Vault.self) private var vault
    var name: String
    var notes: [Note]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // The dot is the colour its constellation has on the map.
            HStack(spacing: 8) {
                Spark(color: collectionColor(name, in: vault.collections.map(\.name).sorted()), size: 10)
                Text(name).font(.display(20, .bold)).foregroundStyle(Ink.text).multilineTextAlignment(.leading)
            }
            Text(notes.prefix(4).map(\.title).joined(separator: " · ")).font(.read(13)).foregroundStyle(Ink.muted).lineLimit(2).multilineTextAlignment(.leading)
            Text("\(notes.count) note\(notes.count == 1 ? "" : "s") · \(ago(notes[0].modified))").font(.read(13)).foregroundStyle(Ink.faint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: Library + Trash

struct LibraryView: View {
    @Environment(Vault.self) private var vault
    var hidden: Set<Kind> = []
    @Binding var collection: String?
    var open: (String) -> Void
    var today: () -> Void = {}
    var toast: (String) -> Void = { _ in }
    @State private var filter = ""
    @State private var picking = false
    @State private var pickError: String?
    @State private var allDue = false
    /// Library sorts by type, or your own notes by collection; the choice stays.
    @AppStorage("library.byCollection") private var byCollection = false
    @State private var allToday = false
    @State private var moving: Note?
    @State private var newName = ""

    var body: some View {
        ScrollView {
            // Lazy, with each group's cards as direct children, so a vault of hundreds only builds what's on screen.
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Library").font(.read(28, .semibold)).foregroundStyle(Ink.text)
                    Spacer()
                    Button(action: today) {
                        Text("Today").font(.read(15)).foregroundStyle(Ink.accent).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle()).accessibilityLabel("Today's note")
                }
                .padding(.top, 8)
                vaultRow
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease").font(.system(size: 14)).foregroundStyle(Ink.muted)
                    TextField("", text: $filter, prompt: Text("Filter").foregroundStyle(Ink.faint)).font(.read(15)).foregroundStyle(Ink.text)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                .padding(.vertical, 10).padding(.horizontal, 12)
                .background(Ink.plate, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.top, 12)
                .submitLabel(.search)
                grouping
                if !vault.loaded {
                    ProgressView().tint(Ink.accent).frame(maxWidth: .infinity).padding(40)
                } else if byCollection {
                    collections
                } else if !filter.isEmpty {
                    group("Best matches", vault.search(filter).filter { !hidden.contains($0.kind) })
                } else if vault.notes.isEmpty {
                    Text("No memories yet. Tap + to begin.").font(.read(14)).foregroundStyle(Ink.muted).padding(40).frame(maxWidth: .infinity)
                } else {
                    let notes = vault.notes.filter { !hidden.contains($0.kind) }
                    group("Pinned", vault.pinnedNotes.filter { !hidden.contains($0.kind) })
                    dueGroup(vault.due().filter { !hidden.contains($0.note.kind) })
                    group("Recently touched", Array(notes.prefix(4)))
                    let byKind = Dictionary(grouping: notes, by: \.kind)
                    ForEach(byKind.keys.sorted { byKind[$0]!.count > byKind[$1]!.count }) { k in
                        group(k.plural, byKind[k]!.sorted { $0.title.lowercased() < $1.title.lowercased() })
                    }
                    let health = vault.health
                    // Leave-alone keys go in the vault's shared state file, so the Mac stops listing them too.
                    group("Not linked to anything", health.unlinked.filter { !hidden.contains($0.kind) }, leave: ("Leave alone", { "orphan:\($0.id)" }))
                    group("Same title, same type", health.sameTitle.filter { !hidden.contains($0.kind) }, leave: ("Not the same", { Vault.twinKey($0.id) }))
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 200)
        }
        .scrollDismissesKeyboard(.immediately)
        .refreshable { vault.reload() }
        .accessibilityIdentifier("library")
        .alert("New collection", isPresented: Binding(get: { moving != nil }, set: { if !$0 { moving = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Move") { if let n = moving { move(n, to: newName) } }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            do { try vault.connect(folder: result.get()); pickError = nil } catch { pickError = error.localizedDescription }
        }
    }

    /// Where the memories live. Picking the "Memory Atlas" folder in iCloud Drive shares them with the Mac.
    private var vaultRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow(text: "Vault")
                    Text(vault.inCloud ? "iCloud Drive / \(vault.root?.lastPathComponent ?? "")" : "On this phone only")
                        .font(.display(15, .bold)).foregroundStyle(Ink.text)
                }
                Spacer()
                Button(vault.inCloud ? "Change" : "Connect") { picking = true }
                    .font(.read(15, .semibold)).foregroundStyle(Ink.accent).frame(minHeight: 44)
                    .buttonStyle(PressStyle())
            }
            if !vault.inCloud {
                Text("Pick the Memory Atlas folder in iCloud Drive to share memories with your Mac, Claude and Codex.")
                    .font(.read(13)).foregroundStyle(Ink.muted)
            }
            if let pickError { Text(pickError).font(.read(13)).foregroundStyle(Ink.hot) }
        }
        .padding(.horizontal, 14).padding(.vertical, 8).background(Ink.plate, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.top, 14)
    }

    private var grouping: some View {
        HStack(spacing: 6) {
            ForEach([false, true], id: \.self) { on in
                Button { if byCollection != on { withAnimation(Ink.easeOut) { byCollection = on; collection = nil }; haptic(.selection) } } label: {
                    Text(on ? "Collections" : "Types").font(.read(14, byCollection == on ? .semibold : .regular))
                        .foregroundStyle(byCollection == on ? Ink.text : Ink.muted)
                        .padding(.horizontal, 14).frame(height: 34)
                        .background(byCollection == on ? Ink.raised : Ink.plate, in: Capsule())
                        .frame(height: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).accessibilityAddTraits(byCollection == on ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.top, 8)
    }

    /// Your own notes by collection: Today, each collection, and what is still Unsorted.
    @ViewBuilder private var collections: some View {
        let mine = vault.notes.filter { $0.kind == .personal }, all = vault.collections
        if !filter.isEmpty {
            // A collection's name finds the whole collection: "watch list" lists everything in Watch list.
            let named = all.filter { $0.name.localizedCaseInsensitiveContains(filter) }
            let shown = Set(named.flatMap { $0.notes.map(\.id) }), rest = vault.search(filter).filter { $0.kind == .personal && !shown.contains($0.id) }
            ForEach(named, id: \.name) { group($0.name, $0.notes, inside: true) }
            group(named.isEmpty ? "Best matches" : "Other matches", rest)
            if named.isEmpty, rest.isEmpty {
                Text("No note or collection matches that.").font(.read(14)).foregroundStyle(Ink.muted).padding(40).frame(maxWidth: .infinity)
            }
        } else if let collection {
            Button { self.collection = nil } label: {
                Text("‹ All collections").font(.read(15)).foregroundStyle(Ink.accent).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle()).padding(.top, 12)
            group(collection, all.first { $0.name == collection }?.notes ?? [], inside: true)
        } else {
            // Today shows its newest few, so a busy day never pushes the collections down.
            let today = mine.filter { Calendar.current.isDateInToday($0.modified) }
            group("Today", allToday ? today : Array(today.prefix(3)), total: today.count,
                  action: today.count > 3 ? (allToday ? "Show fewer" : "Show all \(today.count)", { withAnimation(Ink.easeOut) { allToday.toggle() } }) : nil)
            if !all.isEmpty {
                Section {
                    ForEach(all, id: \.name) { c in
                        Button { collection = c.name; haptic(.selection) } label: { CollectionCard(name: c.name, notes: c.notes) }
                            .buttonStyle(PressStyle()).padding(.bottom, 2)
                    }
                } header: { header("Collections", all.count) }
            }
            group("Unsorted", mine.filter { $0.collection == nil }, action: ("Sort", sortUnsorted))
            if mine.isEmpty {
                Text("No notes yet. Tap the pencil to write one; it finds its own collection.").font(.read(14)).foregroundStyle(Ink.muted)
                    .multilineTextAlignment(.center).padding(40).frame(maxWidth: .infinity)
            }
        }
    }

    private func header(_ title: String, _ count: Int, action: (label: String, run: () -> Void)? = nil) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.read(15, .semibold)).foregroundStyle(Ink.muted)
            Text("\(count)").font(.read(15)).foregroundStyle(Ink.faint)
            Spacer()
            if let action {
                Button(action.label, action: action.run).font(.read(15)).foregroundStyle(Ink.accent)
                    .frame(minHeight: 44).contentShape(Rectangle()).buttonStyle(PressStyle())
            }
        }
        .padding(.top, 32).padding(.bottom, 4)
    }

    /// `inside`: the notes of one collection, so their cards don't repeat its name. Touch and hold a note of your own
    /// to file it in another collection.
    @ViewBuilder private func group(_ title: String, _ notes: [Note], inside: Bool = false, total: Int? = nil,
                                    action: (label: String, run: () -> Void)? = nil, leave: (label: String, key: (Note) -> String)? = nil) -> some View {
        if !notes.isEmpty {
            Section {
                // A note can sit in two groups (recent and its type), so each row is keyed by group too.
                ForEach(notes.map { (key: title + $0.id, note: $0) }, id: \.key) { row in
                    let n = row.note
                    Button { open(n.id) } label: {
                        NoteCard(note: n, meta: byCollection && !inside ? "\(n.collection ?? "Unsorted") · \(ago(n.modified))" : inside ? ago(n.modified) : nil)
                    }
                    .buttonStyle(PressStyle()).padding(.bottom, 2)
                    .contextMenu {
                        if n.kind == .personal {
                            Menu("Move to collection", systemImage: "folder") {
                                ForEach(vault.collections.map(\.name).sorted(), id: \.self) { name in
                                    Button { move(n, to: name) } label: { if name == n.collection { Label(name, systemImage: "checkmark") } else { Text(name) } }
                                }
                                Button("Unsorted") { move(n, to: "") }
                                Button("New collection…", systemImage: "plus") { newName = ""; moving = n }
                            }
                        }
                        if let leave {
                            Button(leave.label, systemImage: "checkmark") {
                                do { try vault.dismiss(leave.key(n)) } catch { toast(error.localizedDescription) }
                            }
                        }
                    }
                }
            } header: { header(title, total ?? notes.count, action: action) }
        }
    }

    private func move(_ note: Note, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard name != (note.collection ?? "") else { return }
        do { try vault.move(note, to: name); haptic(.success); toast(name.isEmpty ? "Moved to Unsorted." : "Moved to \(name).") }
        catch { toast(error.localizedDescription) }
    }

    /// Try the rules again on everything in Unsorted, as atlas.py `sort_unsorted` does on the Mac.
    private func sortUnsorted() {
        do { let n = try vault.sortUnsorted(); haptic(n > 0 ? .success : .light); toast(n > 0 ? "Sorted \(n) note\(n == 1 ? "" : "s")." : "Nothing else fits a collection yet.") }
        catch { toast(error.localizedDescription) }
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
                            Image(systemName: "circle").font(.system(size: 17)).foregroundStyle(t.group == .overdue ? Ink.hot : Ink.faint)
                                .frame(width: 40, height: 40).contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle()).accessibilityLabel("Done: \(t.text)")
                        Button { open(t.note.id) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(MarkdownView.inline(t.text)).font(.read(14.5)).foregroundStyle(Ink.prose).multilineTextAlignment(.leading)
                                Text(t.label).font(.read(13)).foregroundStyle(t.group == .overdue ? Ink.hot : Ink.faint).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9).contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                if tasks.count > 8 {
                    Button { allDue.toggle() } label: {
                        Text(allDue ? "Show fewer" : "Show all \(tasks.count)").font(.read(13)).foregroundStyle(Ink.accent)
                            .frame(minHeight: 44).padding(.leading, 44).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
            } header: { header("Due", tasks.count) }
        }
    }
}

struct NoteCard: View {
    var note: Note
    var meta: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(note.title).font(.display(17, .bold)).foregroundStyle(Ink.text).multilineTextAlignment(.leading)
            if !note.excerpt.isEmpty { Text(note.excerpt).font(.read(13)).foregroundStyle(Ink.muted).lineLimit(2).multilineTextAlignment(.leading) }
            Text(meta ?? "\(note.kind.single) · \(ago(note.modified))").font(.read(13)).foregroundStyle(Ink.faint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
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
                Text("Trash").font(.read(28, .semibold)).foregroundStyle(Ink.text).padding(.top, 8)
                Text("Deleted memories wait here as files. Put one back and it returns with its links.")
                    .font(.read(13)).foregroundStyle(Ink.muted).padding(.top, 6).padding(.bottom, 14)
                if vault.trash.isEmpty {
                    Text("The trash is empty.").font(.read(14)).foregroundStyle(Ink.muted).padding(40).frame(maxWidth: .infinity)
                }
                ForEach(vault.trash, id: \.url) { n in
                    VStack(alignment: .leading, spacing: 6) {
                        NoteCard(note: n, meta: "\(n.kind.single) · deleted \(ago(n.modified))")
                        TextButton(title: "↶ Put back") {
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
                Button("Done", action: dismissKeyboard).font(.display(16, .bold)).tint(Ink.accent).accessibilityLabel("Hide keyboard")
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
