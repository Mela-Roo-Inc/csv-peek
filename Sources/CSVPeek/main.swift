import AppKit
import UniformTypeIdentifiers

@MainActor
final class Application: NSObject, NSApplicationDelegate {
    private var windows = [Viewer]()
    private var cascade = NSPoint.zero
    private static let allowed = ["csv", "tsv", "txt", "psv", "tab"]

    func applicationWillFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        func section(_ title: String) -> NSMenu {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            item.submenu = submenu
            return submenu
        }
        let app = section("CSV Peek")
        app.addItem(withTitle: "About CSV Peek", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide CSV Peek", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h").keyEquivalentModifierMask = [.command,.option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit CSV Peek", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = section("File")
        file.addItem(withTitle: "Open…", action: #selector(openPanel), keyEquivalent: "o").target = self
        file.addItem(withTitle: "Save", action: #selector(Viewer.saveDocument), keyEquivalent: "s")
        file.addItem(withTitle: "Save As…", action: #selector(Viewer.saveAs), keyEquivalent: "S")
        file.addItem(withTitle: "Export Current View…", action: #selector(Viewer.exportView), keyEquivalent: "")
        file.addItem(withTitle: "Reload", action: #selector(Viewer.reloadFile), keyEquivalent: "r")
        file.addItem(.separator())
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = section("Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Edit Cell…", action: #selector(Viewer.editCell), keyEquivalent: "e")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Copy Row", action: #selector(Viewer.copyRow), keyEquivalent: "C")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Filter Rows…", action: #selector(Viewer.focusFilter), keyEquivalent: "f")
        edit.addItem(withTitle: "Go to Row…", action: #selector(Viewer.goToRow), keyEquivalent: "l")
        let view = section("View")
        view.addItem(withTitle: "Sort, Filter or Group Column…", action: #selector(Viewer.columnActions), keyEquivalent: "k")
        view.addItem(withTitle: "Reset View", action: #selector(Viewer.resetView), keyEquivalent: "R")
        view.addItem(withTitle: "Column Formatting…", action: #selector(Viewer.showFormatting), keyEquivalent: "i")
        view.addItem(withTitle: "Switch Between Smart and Original", action: #selector(Viewer.toggleOriginal), keyEquivalent: "T")
        view.addItem(.separator())
        view.addItem(withTitle: "Inspect Cell", action: #selector(Viewer.inspectCell), keyEquivalent: "")
        view.addItem(withTitle: "Fit Columns", action: #selector(Viewer.fitColumns), keyEquivalent: "")
        view.addItem(.separator())
        for (name, key, tag) in [("Zoom In","=",1), ("Zoom Out","-",-1), ("Actual Size","0",0)] {
            view.addItem(withTitle: name, action: #selector(Viewer.zoomText(_:)), keyEquivalent: key).tag = tag
        }
        let window = section("Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window
        NSApp.mainMenu = menu
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if windows.isEmpty { show(nil) }
        NSApp.activate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag && windows.isEmpty { show(nil) }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        openFiles(urls)
    }

    @objc func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.allowed.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK { openFiles(panel.urls) }
    }

    func openFiles(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            guard Self.allowed.contains(url.pathExtension.lowercased()) else {
                let alert = NSAlert()
                alert.messageText = "Choose a delimited text file"
                alert.informativeText = "CSV Peek opens CSV, TSV, TAB, PSV and TXT files."
                alert.runModal()
                return
            }
            show(url.standardizedFileURL.resolvingSymlinksInPath())
        }
    }

    private func show(_ url: URL?) {
        if let current = windows.first(where: { $0.url == url }) {
            current.showWindow(nil)
            current.window?.makeKeyAndOrderFront(nil)
            return
        }
        if let blank = windows.first(where: { $0.url == nil }), let url {
            blank.open(url)
            blank.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = Viewer(appDelegate: self)
        windows.append(controller)
        if let window = controller.window {
            if cascade == .zero { window.center(); cascade = NSPoint(x: window.frame.minX, y: window.frame.maxY) }
            cascade = window.cascadeTopLeft(from: cascade)
            if let url { controller.open(url) }
            window.makeKeyAndOrderFront(nil)
        }
    }
    func alreadyOpen(_ url: URL, except viewer: Viewer) -> Bool {
        windows.contains { $0 !== viewer && $0.url == url }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !windows.contains(where: { $0.saving || $0.window?.attachedSheet != nil }) else {
            NSSound.beep()
            return .terminateCancel
        }
        let dirty = windows.filter(\.dirty)
        guard !dirty.isEmpty else { return .terminateNow }
        func confirm(_ number: Int) {
            if number == dirty.count { sender.reply(toApplicationShouldTerminate: true); return }
            dirty[number].resolveEdits { allowed in
                if allowed { confirm(number + 1) }
                else { sender.reply(toApplicationShouldTerminate: false) }
            }
        }
        confirm(0)
        return .terminateLater
    }
    func closed(_ viewer: Viewer) { windows.removeAll { $0 === viewer } }
}

let app = NSApplication.shared
let delegate = Application()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
