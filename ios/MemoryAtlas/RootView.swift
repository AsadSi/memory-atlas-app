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
    @State private var searching = false
    @State private var query = ""
    @State private var results: [Note] = []
    @State private var kept: String?
    @State private var capturing = false
    @State private var captureText = ""
    @State private var toast: Toast?
    @State private var toastRun: (() -> Void)?
    @FocusState private var searchFocus: Bool
    @FocusState private var captureFocus: Bool
    @Environment(\.scenePhase) private var phase

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                SkyView(sky: sky) { hit in tapSky(hit) }
                    .ignoresSafeArea()
                    .opacity(tab == .atlas ? 1 : 0)
                if tab == .library { LibraryView(open: openNote).padding(.top, 64).transition(.opacity) }
                if tab == .trash { TrashView(toast: show).padding(.top, 64).transition(.opacity) }
                VStack(spacing: 0) { topBar; if let kept, !searching, tab == .atlas { keptChip(kept) } }
                // Pages scroll under the tab bar, so fade them out before it.
                if tab != .atlas {
                    VStack { Spacer(); LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.5)], startPoint: .top, endPoint: .bottom).frame(height: 150) }
                        .ignoresSafeArea().allowsHitTesting(false)
                }
                // Tapping anywhere outside an open search or capture closes it.
                if searching || capturing {
                    Color.black.opacity(searching ? 0.25 : 0.4).ignoresSafeArea()
                        .onTapGesture { searching ? closeSearch(keep: false) : endCapture() }
                        .transition(.opacity)
                }
                VStack { Spacer(); bottom(geo) }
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
                    NotePanel(id: id, trail: trail, open: openNote, edit: { panel = .edit(id) }, showOnMap: { showOnMap(id) }, deleted: deleted, toast: { show($0) })
                case .edit(let id):
                    EditorPanel(id: id, done: { saved in
                        if let saved { panel = .note(saved.id); haptic(.success); show("Saved to your shared memory.") }
                        else { panel = id.map { .note($0) } }
                    }, toast: { show($0) })
                }
            }
            .presentationDetents([.fraction(0.55), .large], selection: $detent)
            .presentationBackground(Color(red: 3 / 255, green: 3 / 255, blue: 7 / 255).opacity(0.96))
            .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.55)))
            .presentationCornerRadius(14)
            .presentationDragIndicator(.visible)
            .overlay(alignment: .bottom) { toastView }
        }
        .onChange(of: panel) { old, new in
            if case .note(let id) = new { select(id) }
            if new == nil { sky.selected = nil; sky.wake() }
        }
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
            else { thumbBar; tabs }
        }
        .padding(.bottom, 2)
    }

    /// Search and capture sit where a thumb rests, not up by the notch.
    private var thumbBar: some View {
        HStack(spacing: 10) {
            Button { withAnimation(Neon.easeOut) { searching = true }; searchFocus = true; haptic(.light) } label: {
                HStack(spacing: 10) {
                    Text(">").font(.mono(16)).foregroundStyle(Neon.cyan)
                    Text("search or jump to").font(.mono(14)).foregroundStyle(Neon.muted)
                    Spacer()
                }
                .padding(.horizontal, 14).frame(height: 48)
                .background(Neon.plate, in: Chamfer(cut: 10))
                .overlay(Chamfer(cut: 10).stroke(Neon.hairStrong, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle()).accessibilityLabel("Search")
            Button { capturing = true; captureFocus = true; haptic(.light) } label: {
                Image(systemName: "plus").font(.system(size: 19, weight: .bold)).foregroundStyle(Color(hex: 0x0A0A00))
                    .frame(width: 54, height: 48).background(Neon.yellow, in: Chamfer(cut: 10)).shadow(color: Neon.yellow.opacity(0.35), radius: 10)
            }
            .buttonStyle(PressStyle()).accessibilityLabel("Capture")
            .contextMenu {
                Button("Quick capture", systemImage: "bolt") { capturing = true; captureFocus = true }
                Button("New full memory", systemImage: "square.and.pencil") { panel = .edit(nil) }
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

    private var captureBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Eyebrow(text: "Capture // one line")
                Spacer()
                Button("FULL MEMORY ›") { capturing = false; captureFocus = false; panel = .edit(nil) }.font(.mono(10)).foregroundStyle(Neon.cyan)
            }
            HStack(spacing: 10) {
                Text("+").font(.mono(18)).foregroundStyle(Neon.cyan).shadow(color: Neon.cyan, radius: 4)
                TextField("", text: $captureText, prompt: Text("watchlist: Frieren · or anything for today").foregroundStyle(Neon.faint))
                    .font(.mono(15)).foregroundStyle(Neon.text).focused($captureFocus).submitLabel(.done)
                    .onSubmit(capture)
                Button { endCapture() } label: { Image(systemName: "xmark").foregroundStyle(Neon.muted).frame(width: 44, height: 44).contentShape(Rectangle()) }
            }
        }
        .padding(14).background(Neon.plate, in: Chamfer(cut: 12))
        .overlay(Chamfer(cut: 12).stroke(Neon.hairStrong, lineWidth: 1))
        .padding(.horizontal, 12)
    }

    private func endCapture() { captureFocus = false; captureText = ""; capturing = false }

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

    private func closeSearch(keep: Bool) {
        searchFocus = false
        withAnimation(Neon.easeOut) { searching = false }
        if keep, !results.isEmpty { kept = query; tab = .atlas; if let m = sky.match { sky.fit(m) } }
        else { sky.match = nil; kept = nil }
        query = ""; results = []
        sky.wake()
    }

    // MARK: Actions

    private func tapSky(_ hit: Int?) {
        if let hit {
            haptic(.light)
            openNote(sky.stars[hit].id)
        } else if panel != nil {
            panel = nil
        } else if kept != nil {
            kept = nil; sky.match = nil; sky.wake()
        }
    }

    private func openNote(_ id: String) {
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

    private func capture() {
        do {
            let n = try vault.capture(captureText)
            captureText = ""; capturing = false; captureFocus = false
            haptic(.success)
            show("Added to \(n.title).")
        } catch { show(error.localizedDescription) }
    }

    private func syncSky() {
        sky.setGraph(vault.notes, links: vault.links)
        if case .note(let id) = panel { sky.selected = sky.index[id] }
    }

    /// Keep fitting and focusing inside the part of the sky that is not covered.
    private func updateInsets(_ geo: GeometryProxy) {
        let h = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
        let covered = searching ? h * 0.72 : panel != nil ? h * (detent == .large ? 0.9 : 0.55) + 10 : geo.safeAreaInsets.bottom + 130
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

// MARK: Library + Trash

struct LibraryView: View {
    @Environment(Vault.self) private var vault
    var open: (String) -> Void
    @State private var filter = ""
    @State private var picking = false
    @State private var pickError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Eyebrow(text: "Library")
                Text("EVERYTHING YOU KNOW").font(.display(30, .bold)).tracking(1).foregroundStyle(Neon.text).padding(.top, 2)
                vaultRow
                HStack(spacing: 8) {
                    Text(">").font(.mono(14)).foregroundStyle(Neon.cyan)
                    TextField("", text: $filter, prompt: Text("filter…").foregroundStyle(Neon.faint)).font(.mono(14)).foregroundStyle(Neon.text)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                .padding(.vertical, 10).overlay(alignment: .bottom) { Rectangle().fill(Neon.hairStrong).frame(height: 1) }
                .padding(.top, 12)
                if !vault.loaded {
                    ProgressView().tint(Neon.cyan).frame(maxWidth: .infinity).padding(40)
                } else if !filter.isEmpty {
                    group("Best matches", Neon.cyan, vault.search(filter))
                } else if vault.notes.isEmpty {
                    Text("No memories yet. Tap + to begin.").font(.mono(12)).foregroundStyle(Neon.muted).padding(40).frame(maxWidth: .infinity)
                } else {
                    group("Recently touched", Neon.yellow, Array(vault.notes.prefix(4)))
                    let byKind = Dictionary(grouping: vault.notes, by: \.kind)
                    ForEach(byKind.keys.sorted { byKind[$0]!.count > byKind[$1]!.count }) { k in
                        group(k.plural, k.color, byKind[k]!.sorted { $0.title.lowercased() < $1.title.lowercased() })
                    }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 90)
        }
        .refreshable { vault.reload() }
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

    private func group(_ title: String, _ c: Color, _ notes: [Note]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Spark(color: c, size: 9)
                Text(title.uppercased()).font(.mono(11)).tracking(2).foregroundStyle(c)
                Text("\(notes.count)").font(.mono(11)).foregroundStyle(Neon.faint)
                Rectangle().fill(LinearGradient(colors: [c.opacity(0.4), .clear], startPoint: .leading, endPoint: .trailing)).frame(height: 1)
            }
            .padding(.top, 26).padding(.bottom, 8)
            ForEach(notes) { n in Button { open(n.id) } label: { NoteCard(note: n) }.buttonStyle(PressStyle()) }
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

func haptic(_ kind: Haptic) {
    switch kind {
    case .light: UIImpactFeedbackGenerator(style: .light).impactOccurred()
    case .selection: UISelectionFeedbackGenerator().selectionChanged()
    case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
    case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}
