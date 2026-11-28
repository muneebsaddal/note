import AppKit
import Carbon.HIToolbox
import SwiftUI

@main
struct NoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    // Settings is only here so SwiftUI supplies the main menu (copy, paste, undo, Format).
    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {}
                CommandGroup(replacing: .printItem) {
                    Button("Print…") { delegate.printNote() }.keyboardShortcut("p")
                }
                CommandMenu("Format") { FormatMenu(model: delegate.model, shortcuts: true) }
            }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) var shared: AppDelegate!

    let model = NotesModel()
    private let printer = Printer()
    private var window: NSWindow!
    private var statusItem: NSStatusItem!
    private var hotKey: EventHotKeyRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        // Always true black, whatever the system appearance.
        NSApp.appearance = NSAppearance(named: .darkAqua)

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        let host = NSHostingController(rootView: NoteView(model: model))
        host.sceneBridgingOptions = [.toolbars] // lets the view's toolbar buttons reach this window
        window.contentViewController = host
        window.setContentSize(NSSize(width: 960, height: 560))
        window.center()
        window.setFrameAutosaveName("Notes")

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggle)
        statusItem.button?.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "note")

        registerHotKey()
        show()
    }

    func applicationDidBecomeActive(_ notification: Notification) { show() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    func printNote() {
        guard let url = model.selection else { return }
        printer.print(model.text(url), in: window)
    }

    @objc func toggle() {
        if NSApp.isActive && window.isKeyWindow { NSApp.hide(nil) } else { show() }
    }

    private func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Control-Option-N from anywhere. Carbon is the one system hotkey API that needs no permissions.
    private func registerHotKey() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { AppDelegate.shared.toggle() }
            return noErr
        }, 1, &type, nil, nil)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey),
            EventHotKeyID(signature: OSType(0x4D4E4E54), id: 1),
            GetApplicationEventTarget(), 0, &hotKey)
    }
}
