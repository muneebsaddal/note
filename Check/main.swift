// Run with ./check.sh
import Foundation

Notes.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

assert(Notes.all().isEmpty, "no folder reads as no notes")

// The old single note becomes the first note.
try FileManager.default.createDirectory(at: Notes.root, withIntermediateDirectories: true)
try "# Groceries\nmilk".write(to: Notes.root.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
Notes.migrate()
assert(Notes.all().map(\.text) == ["# Groceries\nmilk"], "old note moved over")
assert(Notes.all()[0].title == "Groceries", "title drops the markdown #")
Notes.migrate()
assert(Notes.all().count == 1, "migrates once")

var b = try Notes.create()
assert(b.title == "New note", "blank note has a placeholder title")
b.text = "\n  \n- [ ] **second**\n#todo and #Work, not # heading or a#b"
try Notes.save(b.url, b.text)
assert(b.title == "second", "title skips blank lines and marks")
assert(b.tags == ["todo", "work"], "tags")

// Created date survives saves.
let born = Date(timeIntervalSince1970: 1_000_000)
try FileManager.default.setAttributes([.creationDate: born], ofItemAtPath: b.url.path)
try Notes.save(b.url, "edited")
assert(Notes.all().first { $0.url.lastPathComponent == b.url.lastPathComponent }?.created == born, "created date kept")

// Folders, moving, Recently Deleted.
let work = try Notes.createFolder(" Work ")
assert(work == "Work" && Notes.folders() == ["Work"], "folder made and trimmed")
assert((try? Notes.createFolder("work")) == nil, "no duplicate folders")
assert((try? Notes.createFolder("a/b")) == nil, "no slashes")
let moved = try Notes.move(b.url, to: "Work")
assert(Notes.all().first { $0.url.lastPathComponent == moved.lastPathComponent }?.folder == "Work", "moved into folder")
let renamed = try Notes.renameFolder("Work", to: "Jobs")
assert(renamed == "Jobs" && Notes.all().contains { $0.folder == "Jobs" }, "folder renamed with its notes")
try Notes.deleteFolder("Jobs")
assert(Notes.folders().isEmpty && Notes.deleted().map(\.folder) == ["Jobs"], "folder's notes go to Recently Deleted")
let back = try Notes.recover(Notes.deleted()[0])
assert(Notes.all().contains { $0.url.lastPathComponent == back.lastPathComponent && $0.folder == "Jobs" }, "recover recreates the folder")
Notes.purge()
assert(Notes.deleted().isEmpty, "purge leaves an empty trash alone")

// Pinned first, then by order.
let old = NoteFile(url: URL(fileURLWithPath: "/a.md"), text: "b old", modified: .distantPast, created: .now, folder: "")
let new = NoteFile(url: URL(fileURLWithPath: "/b.md"), text: "a new", modified: .now, created: .distantPast, folder: "")
assert(Notes.sorted([old, new], pins: []).map(\.text) == ["a new", "b old"], "newest first")
assert(Notes.sorted([old, new], pins: [], order: .created).map(\.text) == ["b old", "a new"], "by created")
assert(Notes.sorted([old, new], pins: [], order: .title).map(\.text) == ["a new", "b old"], "by title")
assert(Notes.sorted([old, new], pins: ["a.md"]).map(\.text) == ["b old", "a new"], "pins on top")
assert(Notes.sorted([old, new], pins: [], search: "OL").map(\.text) == ["b old"], "search ignores case")

try Notes.savePins(["a.md", "b.md"])
assert(Notes.pins() == ["a.md", "b.md"], "pins survive a save")

// Format menu.
func r(_ a: Int, _ n: Int = 0) -> NSRange { NSRange(location: a, length: n) }
assert(Format.line("milk", r(2), .checklist) == ("- [ ] milk", r(8)), "checklist keeps cursor on the word")
assert(Format.line("- [ ] milk", r(8), .checklist) == ("milk", r(2)), "same style turns off")
assert(Format.line("# a\nb", r(0, 5), .numbered) == ("1. a\n2. b", r(0, 9)), "numbers each line")
assert(Format.line("- a", r(3), .title) == ("# a", r(3)), "style replaces another")
assert(Format.line("", r(0), .bullet) == ("- ", r(2)), "empty note")
assert(Format.line("a\n", r(2), .quote) == ("a\n> ", r(4)), "empty last line")
assert(Format.wrap("a b", r(2, 1), "**") == ("a **b**", r(4, 1)), "bold")
assert(Format.wrap("a **b**", r(4, 1), "**") == ("a b", r(2, 1)), "unbold")
assert(Format.wrap("a **b**", r(2, 5), "**") == ("a b", r(2, 1)), "unbold with marks selected")
assert(Format.wrap("", r(0), "_") == ("__", r(1)), "italic at cursor")
assert(Format.link("see", r(0, 3)) == ("[see](https://)", r(6, 8)), "link selects the address")
assert(Format.insert("a", r(1), Format.table, block: true, cursor: 2).0 == "a\n" + Format.table, "table on its own line")
assert(Format.check("- [ ] a\n- [x] b", r(0, 15)) == "- [x] a\n- [x] b", "tick all")
assert(Format.check("- [x] a", r(0)) == "- [ ] a", "untick")
let tasks = "- [ ] a\n```\n- [ ] code\n```\n> 1. [x] b\n- [ ]\n"
assert(Format.boxes(tasks).count == 2, "skips code and empty boxes")
assert(Format.toggle(tasks, box: 1).contains("1. [ ] b") && Format.toggle(tasks, box: 9) == tasks, "toggle nth")

// Live editor.
let doc = "# Plan\n- a\n- [x] b\n  2. c\n> q\n---\n```\n# not\n```\n| a |\n## h\nplain"
assert(Markdown.lines(doc).map(\.block) == [.title, .bullet, .todo(true), .numbered(2), .quote, .rule, .fence, .code, .fence, .table, .heading(2), .body], "blocks")
assert(Markdown.lines("- a\nb").first?.block == .bullet, "a list first line is not a title")
let l = Markdown.lines("  - [ ] x")[0]
assert(l.indent == 2 && l.marker == r(2, 6) && l.content == r(8, 1), "marker and content")
let sp = Markdown.spans("**b** _i_ ~~s~~ `c` [l](u) a_b_c 2*3*4", in: r(0, 38))
assert(sp.map(\.kind) == [.code, .bold, .strike, .italic, .link], "inline marks, not inside words")
assert(sp[1].marks == [r(0, 2), r(3, 2)], "bold marks")
assert(Format.newline("- a", r(3))! == ("- a\n- ", r(6)), "next bullet")
assert(Format.newline("- [x] a", r(7))! == ("- [x] a\n- [ ] ", r(14)), "next to-do is unticked")
assert(Format.newline("  9) a", r(6))! == ("  9) a\n  10) ", r(13)), "next number")
assert(Format.newline("x\n- ", r(4))! == ("x\n", r(2)), "empty item ends the list")
assert(Format.newline("plain", r(5)) == nil && Format.newline("- a", r(1)) == nil, "plain Enter elsewhere")
assert(Format.backspace("x\n- [ ] a", r(8))! == ("x\na", r(2)), "backspace drops the mark")
assert(Format.backspace("- a", r(3)) == nil, "backspace in text is normal")
assert(Format.indent("- a", r(3), out: false)! == ("    - a", r(7)), "tab nests")
assert(Format.indent("    - a", r(7), out: true)! == ("- a", r(3)), "shift-tab unnests")
assert(Format.indent("- a", r(3), out: true) == nil && Format.indent("a", r(1), out: false) == nil, "tab elsewhere is normal")
assert(Format.shortcut("x\n []", r(5))! == ("x\n - [ ] ", r(9)), "[] makes a to-do")
assert(Format.shortcut("a[]", r(3)) == nil, "only at line start")
assert(Format.diff("hello", "help!") == (r(3, 2), "p!"), "diff")
assert(Format.diff("aa", "aaa") == (r(2, 0), "a"), "diff insert")
assert(Format.diff("😀", "😃").with == "😃", "diff keeps emoji whole")
print("ok")
