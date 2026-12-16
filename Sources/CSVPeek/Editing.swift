import AppKit
import PeekCore
import UniformTypeIdentifiers

extension Viewer {
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { saving ? nil : editHistory }

    @objc func editCell() {
        guard let window, let index, let selected, grid.focusColumn > 0 else { return }
        guard canWrite else { inspectCell(); return }
        let c = grid.focusColumn - 1
        let raw = selected.fields.indices.contains(c) ? selected.fields[c] : ""
        let sheet = NSAlert()
        sheet.messageText = "Edit \(String(Self.preview(index.heading(at: c)).prefix(60)))"
        sheet.informativeText = "Row \((selected.row + 1).formatted())   ·   Original text"
        let scroller = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 118))
        scroller.borderType = .bezelBorder
        scroller.hasVerticalScroller = true
        let text = NSTextView(frame: scroller.bounds)
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 6,height: 8)
        text.textContainer?.widthTracksTextView = true
        text.isRichText = false
        text.isHorizontallyResizable = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.font = .systemFont(ofSize: 14)
        text.string = raw
        text.setAccessibilityLabel("Cell text")
        scroller.documentView = text
        sheet.accessoryView = scroller
        sheet.addButton(withTitle: "Apply Edit")
        sheet.addButton(withTitle: "Cancel")
        sheet.window.initialFirstResponder = text
        text.selectAll(nil)
        sheet.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn, text.string.utf8.elementsEqual(raw.utf8) == false, self.canWrite else { return }
            let original = self.originalFields(selected.row)
            let before = original.indices.contains(c) ? original[c] : ""
            var edits = self.changes[selected.row] ?? [:]
            edits[c] = before.utf8.elementsEqual(text.string.utf8) ? nil : text.string
            self.replaceEdits(row: selected.row, edits: edits.isEmpty ? nil : edits)
            window.makeFirstResponder(self.grid)
        }
    }
    private func replaceEdits(row: Int, edits: [Int:String]?) {
        guard !saving else { return }
        let previous = changes[row]
        editHistory.registerUndo(withTarget: self) { target in target.replaceEdits(row: row, edits: previous) }
        editHistory.setActionName("Edit Cell")
        changes[row] = edits
        window?.isDocumentEdited = dirty
        details.isEnabled = !dirty
        details.toolTip = dirty ? "Save or undo edits before changing how the file is read." : "Change first row, separator or text encoding"
        grid.reloadData()
        if needsQuery { updateFilter() } else { status() }
    }
    func clearChanges() {
        changes.removeAll()
        editHistory.removeAllActions()
        window?.isDocumentEdited = false
        details.isEnabled = true
        details.toolTip = "Change first row, separator or text encoding"
    }

    @objc func saveDocument() { save(to: url) }
    @objc func saveAs() { chooseDestination(export: false) }
    @objc func exportView() { chooseDestination(export: true) }
    private func chooseDestination(export: Bool) {
        guard let url, let window, canWrite else { return }
        let panel = NSSavePanel()
        panel.directoryURL = url.deletingLastPathComponent()
        panel.title = export ? "Export Current View" : "Save As"
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + (export ? " View." : " Copy.") + url.pathExtension
        panel.message = export ? "Export all matching rows in view order, including collapsed groups. Group titles and display formatting are omitted." : "Save all rows and edits in original order, then open that copy."
        if let type = UTType(filenameExtension: url.pathExtension) { panel.allowedContentTypes = [type] }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let target = panel.url else { return }
            let destination = target.standardizedFileURL.resolvingSymlinksInPath()
            if export && destination == url { self.showError(SaveProblem.exportOriginal); return }
            if self.appDelegate?.alreadyOpen(destination, except: self) == true {
                self.showError(CocoaError(.fileWriteFileExists)); return
            }
            self.save(to: destination, export: export)
        }
    }
    func showError(_ error: any Error) {
        let alert = NSAlert(error: error)
        alert.runModal()
    }
    func save(to destination: URL?, export: Bool = false, completion: (@MainActor (Bool) -> Void)? = nil) {
        guard canWrite, let destination, let source, let index, !export || filterTask == nil else {
            NSSound.beep(); completion?(false); return
        }
        let snapshot = changes
        let order = export ? result?.order : nil
        saving = true
        details.isEnabled = false
        progress.isHidden = false
        progress.isIndeterminate = true
        progress.startAnimation(nil)
        summary.stringValue = export ? "Exporting view…" : "Saving all rows…"
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try source.save(index, changes: snapshot, to: destination, order: order)
                }.value
                finishSaving()
                if !export {
                    clearChanges()
                    // Preserve the row identities even if an edit changes the sample.
                    options.header = index.format.header
                    options.delimiter = index.format.delimiter
                    options.encoding = index.format.encoding
                    open(destination)
                }
                completion?(true)
            } catch {
                finishSaving()
                showError(error)
                completion?(false)
            }
        }
    }
    private func finishSaving() {
        saving = false
        progress.stopAnimation(nil)
        progress.isIndeterminate = false
        progress.isHidden = true
        details.isEnabled = !dirty
        status()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if saving { NSSound.beep(); return false }
        guard dirty else { return true }
        resolveEdits { [weak self] allowed in
            if allowed { self?.window?.close() }
        }
        return false
    }
    func resolveEdits(_ completion: @escaping @MainActor (Bool) -> Void) {
        guard let window, dirty else { completion(true); return }
        guard !saving, window.attachedSheet == nil else { completion(false); return }
        window.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(window.title)”?"
        alert.informativeText = "Save keeps every row in the original order, including rows hidden by filters."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { completion(false); return }
            switch response {
            case .alertFirstButtonReturn: self.save(to: self.url, completion: completion)
            case .alertThirdButtonReturn: completion(true)
            default: completion(false)
            }
        }
    }
}
