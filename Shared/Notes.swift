import Foundation

struct NoteFile: Identifiable, Equatable {
    let url: URL
    var text: String
    var modified: Date
    var created: Date
    /// "" is the default Notes folder.
    var folder: String
    var id: URL { url }

    /// The first line is the title, like Apple Notes.
    var title: String {
        let t = lines.first ?? ""
        return t.isEmpty ? "New note" : t
    }

    var tags: Set<String> { Notes.tags(text) }

    private var lines: [String] {
        text.split(whereSeparator: \.isNewline).lazy
            .map {
                $0.replacingOccurrences(of: Notes.markers, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"\*\*|~~|`"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
            .prefix(1).map { $0 }
    }
}

struct NoteError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Every note is a .md file. Folders are subfolders of notes/. Deleted notes wait in deleted/ for 30 days.
enum Notes {
    enum Order: String, CaseIterable { case edited = "Date Edited", created = "Date Created", title = "Title" }

    // shortcut: uses a sandbox exception because locally signed builds cannot write to an app group; move to an app group if this ever gets a developer identity.
    // getpwuid because the sandbox reports the app's container as home.
    static var root = URL(fileURLWithPath: String(cString: getpwuid(getuid()).pointee.pw_dir))
        .appendingPathComponent("Library/Application Support/note", isDirectory: true)
    static var dir: URL { root.appendingPathComponent("notes", isDirectory: true) }
    static var trashDir: URL { root.appendingPathComponent("deleted", isDirectory: true) }
    static var attachments: URL { root.appendingPathComponent("attachments", isDirectory: true) }
    static var pinsURL: URL { root.appendingPathComponent("pinned.txt") }

    /// Heading, quote, list and checkbox marks at the start of a line.
    static let markers = #"^[\s>#*+\-]*(\d+[.)]\s+)?(\[[ xX]\]\s*)?"#
    private static let tagPattern = try! NSRegularExpression(pattern: #"(?<!\S)#(\p{L}[\p{L}\p{N}_\-]*)"#)
    private static let fm = FileManager.default

    static func folders() -> [String] {
        subfolders(dir).map(\.lastPathComponent).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func all() -> [NoteFile] { load(dir) }
    static func deleted() -> [NoteFile] { load(trashDir) }

    static func create(in folder: String = "") throws -> NoteFile {
        let url = folderURL(folder).appendingPathComponent(UUID().uuidString + ".md")
        try save(url, "")
        return NoteFile(url: url, text: "", modified: .now, created: .now, folder: folder)
    }

    static func save(_ url: URL, _ text: String) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // An atomic write makes a new file, so carry the created date over. Not resourceValues: URLs cache those.
        let created = (try? fm.attributesOfItem(atPath: url.path))?[.creationDate]
        try text.write(to: url, atomically: true, encoding: .utf8)
        if let created { try? fm.setAttributes([.creationDate: created], ofItemAtPath: url.path) }
    }

    /// Moves a note to a folder, under notes/ or deleted/. Returns where it ended up.
    @discardableResult
    static func move(_ url: URL, to folder: String, in base: URL? = nil) throws -> URL {
        let target = folderURL(folder, in: base ?? dir)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let dest = target.appendingPathComponent(url.lastPathComponent)
        try fm.moveItem(at: url, to: dest)
        return dest
    }

    static func delete(_ note: NoteFile) throws { try move(note.url, to: note.folder, in: trashDir) }
    static func recover(_ note: NoteFile) throws -> URL { try move(note.url, to: note.folder) }

    /// "Delete now" still goes to the Finder Trash, so a wrong click can be undone there.
    static func erase(_ url: URL) throws { try fm.trashItem(at: url, resultingItemURL: nil) }

    /// Apple Notes keeps deleted notes for 30 days.
    static func purge(now: Date = .now) {
        for note in deleted() {
            let added = (try? note.url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
            if (added ?? note.modified) < now.addingTimeInterval(-30 * 86400) { try? erase(note.url) }
        }
    }

    static func createFolder(_ name: String) throws -> String {
        let n = try checkName(name, taken: folders())
        try fm.createDirectory(at: folderURL(n), withIntermediateDirectories: true)
        return n
    }

    static func renameFolder(_ old: String, to name: String) throws -> String {
        let n = try checkName(name, taken: folders().filter { $0 != old })
        try fm.moveItem(at: folderURL(old), to: folderURL(n))
        try? fm.moveItem(at: folderURL(old, in: trashDir), to: folderURL(n, in: trashDir))
        return n
    }

    /// Its notes go to Recently Deleted. Anything else in the folder goes to the Finder Trash.
    static func deleteFolder(_ name: String) throws {
        for note in read(folderURL(name), folder: name) { try delete(note) }
        try erase(folderURL(name))
    }

    static func checkName(_ name: String, taken: [String]) throws -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !n.hasPrefix("."), !n.contains("/"), !n.contains(":") else { throw NoteError("That folder name can't be used.") }
        guard !taken.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) else { throw NoteError("A folder named \(n) already exists.") }
        return n
    }

    static func pins() -> Set<String> {
        Set(((try? String(contentsOf: pinsURL, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))
    }

    static func savePins(_ pins: Set<String>) throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try pins.sorted().joined(separator: "\n").write(to: pinsURL, atomically: true, encoding: .utf8)
    }

    /// Copies a file into attachments/ and returns the markdown that shows it.
    static func attach(_ file: URL, image: Bool) throws -> String {
        try fm.createDirectory(at: attachments, withIntermediateDirectories: true)
        let name = UUID().uuidString + (file.pathExtension.isEmpty ? "" : "." + file.pathExtension)
        try fm.copyItem(at: file, to: attachments.appendingPathComponent(name))
        let label = file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "]", with: "")
        return "\(image ? "!" : "")[\(label)](attachments/\(name))"
    }

    /// The old app kept one note in note.txt. Turn it into the first note, once.
    static func migrate() {
        let old = root.appendingPathComponent("note.txt")
        guard let text = try? String(contentsOf: old, encoding: .utf8) else { return }
        do {
            if !text.isEmpty { try save(dir.appendingPathComponent(UUID().uuidString + ".md"), text) }
            try fm.removeItem(at: old)
        } catch {}
    }

    static func tags(_ text: String) -> Set<String> {
        let ns = text as NSString
        return Set(tagPattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 1)).lowercased() })
    }

    /// Pinned first, then by the chosen order.
    static func sorted(_ notes: [NoteFile], pins: Set<String>, search: String = "", order: Order = .edited) -> [NoteFile] {
        notes
            .filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) }
            .sorted {
                let a = pins.contains($0.url.lastPathComponent), b = pins.contains($1.url.lastPathComponent)
                if a != b { return a }
                switch order {
                case .edited: return $0.modified > $1.modified
                case .created: return $0.created > $1.created
                case .title: return $0.title.localizedStandardCompare($1.title) == .orderedAscending
                }
            }
    }

    static func folderURL(_ folder: String, in base: URL? = nil) -> URL {
        folder.isEmpty ? base ?? dir : (base ?? dir).appendingPathComponent(folder, isDirectory: true)
    }

    /// Notes at the top of base and one folder down.
    private static func load(_ base: URL) -> [NoteFile] {
        read(base, folder: "") + subfolders(base).flatMap { read($0, folder: $0.lastPathComponent) }
    }

    private static func subfolders(_ base: URL) -> [URL] {
        ((try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    private static func read(_ folderURL: URL, folder: String) -> [NoteFile] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .creationDateKey]
        let files = (try? fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        return files.filter { $0.pathExtension == "md" }.compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let v = try? url.resourceValues(forKeys: Set(keys))
            return NoteFile(url: url, text: text, modified: v?.contentModificationDate ?? .distantPast,
                            created: v?.creationDate ?? .distantPast, folder: folder)
        }
    }
}
