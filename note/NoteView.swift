import SwiftUI
import UniformTypeIdentifiers
import WebKit

enum Edit { case line(Format.Line), wrap(String), check, table, link }

@MainActor
final class NotesModel: ObservableObject {
    @Published private(set) var notes: [NoteFile] = []
    @Published private(set) var trash: [NoteFile] = []
    @Published private(set) var folders: [String] = []
    @Published private(set) var pins: Set<String> = []
    @Published var error: String?
    @Published var preview = false
    /// Where the caret is, so the Format menu knows what to change. Not published: the editor reports it on every move.
    var cursor: NSRange?
    @Published var order = Notes.Order(rawValue: UserDefaults.standard.string(forKey: "order") ?? "") ?? .edited {
        didSet { UserDefaults.standard.set(order.rawValue, forKey: "order") }
    }
    @Published var selection: URL? {
        didSet {
            guard oldValue != selection else { return }
            cursor = nil
            if let old = oldValue { dropIfBlank(old) }
        }
    }

    init() {
        Notes.migrate()
        Notes.purge()
        reload()
        selection = sorted(notes).first?.url
        if notes.isEmpty { newNote() }
    }

    var tags: [String] { Set(notes.flatMap(\.tags)).sorted() }

    var canEdit: Bool { !preview && selection.map { !isDeleted($0) } == true }

    func sorted(_ list: [NoteFile], search: String = "") -> [NoteFile] {
        Notes.sorted(list, pins: [], search: search, order: order)
    }

    var pinned: [NoteFile] { sorted(notes.filter { isPinned($0.url) }) }

    /// A folder's notes. Pinned ones sit in Pinned instead, so each note is in the sidebar once.
    func notes(in folder: String) -> [NoteFile] { sorted(notes.filter { $0.folder == folder && !isPinned($0.url) }) }

    func note(_ url: URL) -> NoteFile? { notes.first { $0.url == url } ?? trash.first { $0.url == url } }
    func text(_ url: URL) -> String { note(url)?.text ?? "" }
    func isPinned(_ url: URL) -> Bool { pins.contains(url.lastPathComponent) }
    func isDeleted(_ url: URL) -> Bool { trash.contains { $0.url == url } }

    /// Goes in the given folder, or next to the open note.
    func newNote(in folder: String? = nil) {
        let folder = folder ?? notes.first { $0.url == selection }?.folder ?? ""
        preview = false
        // One blank note at a time is enough.
        if let blank = notes.first(where: { $0.folder == folder && $0.text.allSatisfy(\.isWhitespace) }) { selection = blank.url; return }
        run {
            let note = try Notes.create(in: folder)
            notes.append(note)
            selection = note.url
        }
    }

    func update(_ url: URL, _ text: String) {
        guard let i = notes.firstIndex(where: { $0.url == url }), notes[i].text != text else { return }
        notes[i].text = text
        notes[i].modified = .now
        run { try Notes.save(url, text) }
    }

    func apply(_ edit: Edit) {
        guard canEdit, let url = selection else { return }
        let text = text(url), sel = range(in: text)
        let (new, r): (String, NSRange) = switch edit {
        case .line(let style): Format.line(text, sel, style)
        case .wrap(let mark): Format.wrap(text, sel, mark)
        case .check: (Format.check(text, sel), sel)
        case .table: Format.insert(text, sel, Format.table, block: true, cursor: 2)
        case .link: Format.link(text, sel)
        }
        cursor = r
        update(url, new)
    }

    func toggleBox(_ url: URL, _ n: Int) { update(url, Format.toggle(text(url), box: n)) }

    func attach() {
        guard canEdit, let url = selection else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        run {
            let links = try panel.urls.map { file in
                try Notes.attach(file, image: UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true)
            }
            let text = text(url)
            let (new, r) = Format.insert(text, range(in: text), links.joined(separator: "\n"))
            cursor = r
            update(url, new)
        }
    }

    func togglePin(_ url: URL) {
        var next = pins
        if next.remove(url.lastPathComponent) == nil { next.insert(url.lastPathComponent) }
        run {
            try Notes.savePins(next)
            pins = next
        }
    }

    /// From a folder it goes to Recently Deleted. From Recently Deleted it goes to the Finder Trash.
    func delete(_ url: URL) {
        guard let note = note(url) else { return }
        run {
            if isDeleted(url) { try Notes.erase(url) } else { try Notes.delete(note) }
            if isPinned(url) { togglePin(url) }
            reload()
        }
    }

    func recover(_ url: URL) {
        guard let note = note(url) else { return }
        run {
            let dest = try Notes.recover(note)
            reload()
            selection = dest
        }
    }

    func move(_ url: URL, to folder: String) {
        run {
            let dest = try Notes.move(url, to: folder)
            reload()
            if selection == url { selection = dest }
        }
    }

    func duplicate(_ url: URL) {
        guard let note = note(url) else { return }
        run {
            let copy = try Notes.create(in: note.folder)
            try Notes.save(copy.url, note.text)
            reload()
            selection = copy.url
        }
    }

    func createFolder(_ name: String) {
        run {
            _ = try Notes.createFolder(name)
            reload()
        }
    }

    func renameFolder(_ old: String, to name: String) {
        run {
            _ = try Notes.renameFolder(old, to: name)
            reload()
        }
    }

    func deleteFolder(_ name: String) {
        run {
            try Notes.deleteFolder(name)
            reload()
        }
    }

    /// Reads everything from disk again. A selected note that moved stays selected.
    private func reload() {
        let keep = selection?.lastPathComponent
        notes = Notes.all()
        trash = Notes.deleted()
        folders = Notes.folders()
        pins = Notes.pins()
        guard let keep, selection.flatMap(note) == nil else { return }
        selection = (notes + trash).first { $0.url.lastPathComponent == keep }?.url ?? sorted(notes).first?.url
    }

    /// The caret, kept inside the text in case it's stale.
    private func range(in text: String) -> NSRange {
        let n = text.utf16.count
        guard let r = cursor else { return NSRange(location: n, length: 0) }
        let a = min(r.location, n)
        return NSRange(location: a, length: min(r.length, n - a))
    }

    /// Leaving a note you never typed in removes it, so the list doesn't fill with blanks.
    private func dropIfBlank(_ url: URL) {
        guard let note = notes.first(where: { $0.url == url }), note.text.allSatisfy(\.isWhitespace) else { return }
        try? FileManager.default.removeItem(at: url)
        notes.removeAll { $0.url == url }
    }

    private func run(_ change: () throws -> Void) {
        do {
            try change()
            error = nil
        } catch let e as NoteError {
            error = e.errorDescription
        } catch {
            self.error = "Not saved: \(error.localizedDescription)"
        }
    }
}

/// Shared by the menu bar Format menu and the Aa button.
struct FormatMenu: View {
    @ObservedObject var model: NotesModel
    var shortcuts = false

    var body: some View {
        Group {
            item("Title", .line(.title), "t", [.command, .shift])
            item("Heading", .line(.heading), "h", [.command, .shift])
            item("Subheading", .line(.subheading), "j", [.command, .shift])
            item("Body", .line(.body), "b", [.command, .shift])
            Divider()
            item("Bold", .wrap("**"), "b")
            item("Italic", .wrap("_"), "i")
            item("Strikethrough", .wrap("~~"))
            item("Monostyled", .wrap("`"))
            Divider()
            item("Bulleted List", .line(.bullet))
            item("Numbered List", .line(.numbered))
            item("Checklist", .line(.checklist), "l", [.command, .shift])
            item("Mark as Checked", .check, "u", [.command, .shift])
            item("Block Quote", .line(.quote), "'")
            Divider()
            item("Table", .table, "t", [.command, .option])
            item("Link", .link, "k")
        }
        .disabled(!model.canEdit)
    }

    private func item(_ title: String, _ edit: Edit, _ key: KeyEquivalent? = nil, _ mods: EventModifiers = .command) -> some View {
        Button(title) { model.apply(edit) }
            .keyboardShortcut(shortcuts ? key.map { KeyboardShortcut($0, modifiers: mods) } : nil)
    }
}

struct NoteView: View {
    @ObservedObject var model: NotesModel
    @State private var search = ""
    @State private var naming: String?? // nil: closed. .some(nil): new folder. .some(name): rename.
    @State private var name = ""
    @State private var closed: Set<String> = ["deleted"]

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .searchable(text: $search, placement: .sidebar)
        .toolbar { toolbar }
        .alert(naming??.isEmpty == false ? "Rename Folder" : "New Folder", isPresented: Binding(
            get: { naming != nil }, set: { if !$0 { naming = nil } })
        ) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("OK") {
                if let old = naming ?? nil { model.renameFolder(old, to: name) } else { model.createFolder(name) }
            }
        }
        .frame(minWidth: 620, minHeight: 360)
        .onExitCommand { NSApp.hide(nil) }
    }

    /// One tree like Notion: pinned notes, folders that open to show their notes, loose notes, then tags and Recently Deleted.
    private var sidebar: some View {
        List(selection: $model.selection) {
            if !search.isEmpty {
                ForEach(model.sorted(model.notes, search: search)) { noteRow($0) }
            } else {
                if !model.pinned.isEmpty {
                    Section("Pinned") { ForEach(model.pinned) { noteRow($0) } }
                }
                Section {
                    ForEach(model.folders, id: \.self) { f in
                        DisclosureGroup(isExpanded: open("f:" + f)) {
                            ForEach(model.notes(in: f)) { noteRow($0) }
                        } label: {
                            Label(f, systemImage: "folder").contextMenu {
                                Button("New Note") { model.newNote(in: f) }
                                Button("Rename") { name = f; naming = .some(f) }
                                Button("Delete Folder", role: .destructive) { model.deleteFolder(f) }
                            }
                        }
                    }
                    ForEach(model.notes(in: "")) { noteRow($0) }
                }
                let tags = model.tags
                if !tags.isEmpty {
                    DisclosureGroup(isExpanded: open("tags")) {
                        ForEach(tags, id: \.self) { t in
                            Button("#" + t) { search = "#" + t }.buttonStyle(.plain)
                        }
                    } label: { Label("Tags", systemImage: "number") }
                }
                if !model.trash.isEmpty {
                    DisclosureGroup(isExpanded: open("deleted")) {
                        ForEach(model.sorted(model.trash)) { noteRow($0) }
                    } label: { Label("Recently Deleted", systemImage: "trash") }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(.black)
        .onDeleteCommand { if let url = model.selection { model.delete(url) } }
        .safeAreaInset(edge: .bottom) {
            Button("New Folder", systemImage: "plus.circle") { name = ""; naming = .some(nil) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 250)
    }

    private func open(_ key: String) -> Binding<Bool> {
        Binding(get: { !closed.contains(key) }, set: { if $0 { closed.remove(key) } else { closed.insert(key) } })
    }

    private func noteRow(_ note: NoteFile) -> some View {
        Label(note.title, systemImage: "doc.text")
            .lineLimit(1)
            .contextMenu {
                if model.isDeleted(note.url) {
                    Button("Recover") { model.recover(note.url) }
                    Button("Delete Now", role: .destructive) { model.delete(note.url) }
                } else {
                    Button(model.isPinned(note.url) ? "Unpin Note" : "Pin Note") { model.togglePin(note.url) }
                    Menu("Move to") {
                        ForEach([""] + model.folders, id: \.self) { f in
                            Button(f.isEmpty ? "Notes" : f) { model.move(note.url, to: f) }.disabled(f == note.folder)
                        }
                    }
                    Button("Duplicate") { model.duplicate(note.url) }
                    Divider()
                    Button("Delete", role: .destructive) { model.delete(note.url) }
                }
            }
    }

    private var detail: some View {
        ZStack(alignment: .bottomTrailing) {
            if let url = model.selection, model.note(url) != nil {
                if model.preview || model.isDeleted(url) {
                    NotePreview(url: url, text: model.text(url), onBox: model.isDeleted(url) ? nil : { model.toggleBox(url, $0) })
                } else {
                    NoteEditor(id: url,
                               text: Binding(get: { model.text(url) }, set: { model.update(url, $0) }),
                               selection: Binding(get: { model.cursor }, set: { model.cursor = $0 }))
                }
            }
            if let error = model.error {
                Text(error)
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
                    .padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .tint(.white)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("Delete", systemImage: "trash") { if let url = model.selection { model.delete(url) } }
                .disabled(model.selection == nil)
            Menu("Sort", systemImage: "arrow.up.arrow.down") {
                Picker("Sort By", selection: $model.order) {
                    ForEach(Notes.Order.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.inline)
            }
        }
        ToolbarItemGroup {
            Button("New Note", systemImage: "square.and.pencil") {
                search = ""
                model.newNote()
            }
            .keyboardShortcut("n")
            .help("New Note (⌘N)")

            Menu("Format", systemImage: "textformat") { FormatMenu(model: model) }
                .disabled(!model.canEdit)
            Button("Checklist", systemImage: "checklist") { model.apply(.line(.checklist)) }
                .disabled(!model.canEdit)
            Button("Table", systemImage: "tablecells") { model.apply(.table) }
                .disabled(!model.canEdit)
            Button("Attach", systemImage: "paperclip") { model.attach() }
                .disabled(!model.canEdit)

            Button(model.preview ? "Edit" : "Preview", systemImage: model.preview ? "pencil" : "eye") { model.preview.toggle() }
                .keyboardShortcut("e")
                .help(model.preview ? "Edit (⌘E)" : "Preview (⌘E)")

            ShareLink(item: model.selection.map(model.text) ?? "")
                .disabled(model.selection == nil)
        }
    }
}

/// Markdown preview, rendered the same way as the md app. Checkboxes tick when clicked.
struct NotePreview: NSViewRepresentable {
    let url: URL
    let text: String
    var onBox: ((Int) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Notes can hold raw HTML. It should never get to run scripts.
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        c.onBox = onBox
        guard text != c.shown || url != c.url else { return }
        let sameNote = url == c.url
        c.shown = text
        c.url = url
        c.show(c.renderer.page(markdown: text, base: Notes.root, clickable: onBox != nil), in: view, keepScroll: sameNote)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let renderer = Renderer(marked: try! String(
            contentsOf: Bundle.main.url(forResource: "marked.umd", withExtension: "js")!, encoding: .utf8))
        let page = FileManager.default.temporaryDirectory.appendingPathComponent("note-preview-\(UUID().uuidString).html")
        var shown: String?
        var url: URL?
        var onBox: ((Int) -> Void)?
        private var scroll: Double = 0

        deinit { try? FileManager.default.removeItem(at: page) }

        /// Loaded from a file so attached images can show. Ticking a box keeps the scroll position.
        func show(_ html: String, in view: WKWebView, keepScroll: Bool) {
            // The app's own script world still runs with page scripts off.
            view.evaluateJavaScript("scrollY", in: nil, in: .defaultClient) { [self] result in
                scroll = keepScroll ? ((try? result.get()) as? Double ?? 0) : 0
                do {
                    try html.write(to: page, atomically: true, encoding: .utf8)
                    view.loadFileURL(page, allowingReadAccessTo: URL(fileURLWithPath: "/"))
                } catch {
                    view.loadHTMLString(html, baseURL: nil)
                }
            }
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            if scroll > 0 { view.evaluateJavaScript("scrollTo(0, \(scroll))", in: nil, in: .defaultClient) }
        }

        // Web and mail links open in the browser. Attachments show in Finder, so a note can't launch anything.
        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard action.navigationType == .linkActivated, let url = action.request.url else { return decisionHandler(.allow) }
            if url.scheme == "box", let n = Int(url.absoluteString.dropFirst(4)) {
                onBox?(n)
            } else if ["http", "https", "mailto"].contains(url.scheme ?? "") {
                NSWorkspace.shared.open(url)
            } else if url.isFileURL, url.standardizedFileURL.path.hasPrefix(Notes.attachments.standardizedFileURL.path) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            decisionHandler(.cancel)
        }
    }
}

/// Prints the selected note as rendered markdown. The print dialog also saves as PDF.
@MainActor
final class Printer: NSObject, WKNavigationDelegate {
    private var view: WKWebView?
    private var page: URL?

    func print(_ text: String, in window: NSWindow) {
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 900))
        let renderer = Renderer(marked: (try? String(
            contentsOf: Bundle.main.url(forResource: "marked.umd", withExtension: "js")!, encoding: .utf8)) ?? "")
        let page = FileManager.default.temporaryDirectory.appendingPathComponent("note-print.html")
        // Paper is white, so print dark ink on it.
        let html = renderer.page(markdown: text, base: Notes.root)
            .replacingOccurrences(of: "color-scheme: dark; --ink: #fff; --paper: #000; --line: #333; --soft: #161616;",
                                  with: "color-scheme: light; --ink: #000; --paper: #fff; --line: #d0d0d0; --soft: #f2f2f2;")
        guard (try? html.write(to: page, atomically: true, encoding: .utf8)) != nil else { return }
        view.navigationDelegate = self
        view.loadFileURL(page, allowingReadAccessTo: URL(fileURLWithPath: "/"))
        self.view = view
        self.page = page
        self.window = window
    }

    private weak var window: NSWindow?

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard let window else { return }
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        let op = view.printOperation(with: info)
        op.view?.frame = view.bounds
        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
}
