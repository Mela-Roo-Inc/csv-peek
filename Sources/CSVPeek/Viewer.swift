import AppKit
import PeekCore

final class Viewer: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate, NSToolbarDelegate, NSMenuItemValidation {
    weak var appDelegate: Application?
    var url: URL?
    let grid = Grid()
    let scroll = NSScrollView()
    let summary = NSTextField(labelWithString: "")
    let details = NSPopUpButton(frame: .zero, pullsDown: true)
    let search = NSSearchField()
    let completions = HeadingCompletions()
    var headingSearch: HeadingSearch?
    let filtersButton = NSButton()
    var showFilters = false
    var valuesPopover: NSPopover?
    let overlay = NSStackView()
    let message = NSTextField(labelWithString: "")
    let openButton = NSButton()
    let icon = NSImageView()
    let progress = NSProgressIndicator()
    var readTask: Task<Void, Never>?
    var filterTask: Task<Void, Never>?
    var revision = 0
    var filterRevision = 0
    var lastUpdate = ContinuousClock.now
    var problem: String?
    var options = Options()
    var reader: Reader?
    var source: Source?
    private var lastRecord: (row: Int, fields: [String])?
    var index: RowIndex?
    var matches: [Int]?
    var result: ResultRows?
    var plan = Query()
    private var sortCache = SortCache()
    private var lastSearch = ""
    var collapsed = Set<Int>()
    var changes = Changes()
    var saving = false
    let editHistory = UndoManager()
    let resetViewButton = NSButton(title: "Reset View", target: nil, action: nil)
    var orderedCount: Int { result?.order.count ?? index?.count ?? 0 }
    var needsQuery: Bool { plan.active || !search.stringValue.isEmpty }
    var dirty: Bool { !changes.isEmpty }
    var canWrite: Bool {
        guard let index else { return false }
        return index.final && !index.unclosed && index.widest <= Format.columnLimit && !saving && problem == nil
    }
    var bodyFont = NSFont.systemFont(ofSize: 13)
    var numberFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    var numericFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    var smart = true
    var overrides = [Int: DisplayStyle]()
    let formatButton = NSButton()
    let formattingPopover = NSPopover()
    var codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    init(appDelegate: Application) {
        self.appDelegate = appDelegate
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 720),
                              styleMask: [.titled,.closable,.miniaturizable,.resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.title = "CSV Peek"
        window.minSize = NSSize(width: 650, height: 360)
        window.setFrameAutosaveName("CSV Peek")
        setup(window)
        blank()
    }
    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) {
        valuesPopover?.close()
        formattingPopover.close()
        revision += 1
        filterRevision += 1
        grid.canvas?.resetRows()
        readTask?.cancel()
        filterTask?.cancel()
        editHistory.removeAllActions()
        appDelegate?.closed(self)
    }
    func open(_ url: URL) {
        self.url = url
        window?.title = url.lastPathComponent
        window?.representedURL = url
        reloadFile()
    }
    @objc func reloadFile() {
        guard let url, !saving else { return }
        if dirty {
            let alert = NSAlert()
            alert.messageText = "Discard edits and reload?"
            alert.informativeText = "Reloading will replace your unsaved changes with the file on disk."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Discard Edits")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            clearChanges()
        }
        revision += 1
        filterRevision += 1
        grid.canvas?.resetRows()
        readTask?.cancel()
        filterTask?.cancel()
        filterTask = nil
        problem = nil
        sortCache = SortCache()
        headingSearch = nil
        completions.dismiss()
        matches = nil
        result = nil
        collapsed.removeAll()
        index = nil
        source = nil
        reader = nil
        lastRecord = nil
        formatButton.isEnabled = false
        filtersButton.isEnabled = false
        valuesPopover?.close()
        formattingPopover.close()
        grid.deselectAll(nil)
        grid.focusColumn = 1
        grid.reloadData()
        for column in grid.tableColumns { grid.removeTableColumn(column) }
        refreshFilterButtons()
        grid.scroll(.zero)
        summary.stringValue = "Opening…"
        scroll.isHidden = false
        details.isHidden = true
        search.isEnabled = true
        overlay.isHidden = true
        progress.isHidden = false
        progress.doubleValue = 0
        window?.makeFirstResponder(grid)
        let version = revision
        let options = self.options
        readTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let file = try Source(url)
                let format = try Format.inspect(file, options: options)
                try Task.checkCancellation()
                await self?.begin(file, format: format, version: version)
                try await RowIndex.build(source: file, format: format) { batch in
                    await self?.accept(batch, version: version)
                }
            } catch is CancellationError {} catch {
                await self?.failed(error.localizedDescription, version: version)
            }
        }
    }

    func begin(_ source: Source, format: Format, version: Int) {
        guard version == revision else { return }
        self.source = source
        reader = Reader(source, viewport: true)
        index = RowIndex(format: format)
        rebuildMenu()
    }

    func accept(_ batch: Batch, version: Int) {
        guard version == revision, let source, problem == nil else { return }
        let first = index?.scanned == 0
        index?.append(batch)
        guard first || batch.final || lastUpdate.duration(to: .now) >= .milliseconds(80) else { return }
        lastUpdate = .now
        progress.doubleValue = 100 * Double(batch.scanned) / Double(max(1,source.size))
        progress.isHidden = batch.final
        addColumns()
        formatButton.isEnabled = (index?.columns ?? 0) > 0
        grid.noteNumberOfRowsChanged()
        if first { grid.reloadData() }
        if batch.final, let index {
            headingSearch = HeadingSearch(index)
            if [plan.sort,plan.group].compactMap({ $0 }).contains(where: { $0 >= index.columns }) ||
                plan.conditions.keys.contains(where: { $0 >= index.columns }) { plan = Query() }
        }
        if batch.final { refreshFilterButtons() }
        if batch.final && needsQuery { updateFilter() }
        else { status() }
    }

    func failed(_ text: String, version: Int) {
        guard version == revision, problem == nil else { return }
        problem = text
        completions.dismiss()
        grid.canvas?.resetRows()
        readTask?.cancel()
        filterTask?.cancel()
        filterRevision += 1
        progress.isHidden = true
        search.isEnabled = false
        filtersButton.isEnabled = false
        valuesPopover?.close()
        summary.stringValue = "Unable to read file"
        scroll.isHidden = true
        message.stringValue = text
        icon.isHidden = true
        openButton.isHidden = false
        overlay.isHidden = false
        if index == nil { rebuildMenu() }
    }

    func fieldsForRow(_ row: Int) -> [String] {
        var values = originalFields(row)
        if let edits = changes[row] {
            for (column, text) in edits {
                if column >= values.count { values += Array(repeating: "", count: column + 1 - values.count) }
                values[column] = text
            }
        }
        return values
    }

    func originalFields(_ row: Int) -> [String] {
        if let lastRecord, lastRecord.row == row { return lastRecord.fields }
        guard let index, row >= 0, row < index.count else { return [] }
        let position = row + (index.format.header ? 1 : 0)
        if index.format.sample.indices.contains(position) { return index.format.sample[position] }
        do {
            let fields = try reader?.fields(row, in: index) ?? []
            lastRecord = (row, fields)
            return fields
        } catch {
            failed(error.localizedDescription, version: revision)
            return []
        }
    }

    func status() {
        guard let index, let source, problem == nil else { return }
        var items = [String]()
        resetViewButton.isHidden = !needsQuery
        if dirty { items.append("Edited") }
        if filterTask != nil { items.append(sortCache.pending == nil ? "Updating…" : "Sorting…") }
        if result != nil && orderedCount != index.count { items.append("\(orderedCount.formatted()) of \(index.count.formatted()) rows") }
        else { items.append("\(index.count.formatted()) \(index.count == 1 ? "row" : "rows")") }
        if let groups = result?.groups, !groups.isEmpty { items.append("\(groups.count.formatted()) \(groups.count == 1 ? "group" : "groups")") }
        if !plan.conditions.isEmpty { items.append("\(plan.conditions.count) \(plan.conditions.count == 1 ? "filter" : "filters")") }
        if index.widest > index.columns { items.append("First \(index.columns) of \(index.widest) columns") }
        else { items.append("\(index.columns.formatted()) \(index.columns == 1 ? "column" : "columns")") }
        if index.unclosed { items.append("Read-only · Unclosed quote in last row") }
        else if index.columns < index.widest { items.append("Read-only") }
        if !index.final { items.append("Indexing…") }
        else { items.append(ByteCountFormatter.string(fromByteCount: Int64(source.size), countStyle: .file)) }
        if saving { return }
        summary.stringValue = items.joined(separator: "   ·   ")
        summary.toolTip = summary.stringValue
        let empty = index.final && filterTask == nil && orderedCount == 0
        if empty {
            message.stringValue = matches != nil ? "No matching rows" : (index.widest > 0 ? "No rows below the header" : "This file is empty")
            icon.isHidden = true
            openButton.isHidden = true
        }
        overlay.isHidden = !empty
    }

    @objc func focusFilter() { window?.makeFirstResponder(search); search.selectText(nil) }
    func clearFilter() {
        completions.dismiss()
        if !search.stringValue.isEmpty { search.stringValue = ""; updateFilter() }
        window?.makeFirstResponder(grid)
    }
    @objc func finishSearch() {
        completions.dismiss()
        if runSortCommand() { return }
        if search.stringValue.isEmpty { clearFilter() }
        else if filterTask == nil && grid.numberOfRows > 0 {
            window?.makeFirstResponder(grid)
            let first = matches?.firstIndex(where: { $0 >= 0 }) ?? 0
            grid.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
            grid.scrollRowToVisible(first)
        }
    }
    func updateFilter(typing: Bool = false, sortOnly: Bool = false) {
        let query = rowSearch
        // Completing the sort clause does not change the preceding filter.
        if typing && query == lastSearch && sortRequest != nil { status(); return }
        if !sortOnly || query != lastSearch { sortCache = SortCache() }
        lastSearch = query
        let sort = plan.group == nil ? plan.sort.map { SortCache.Key(column: $0, numeric: self.plan.numeric) } : nil
        // Both directions are computed together. A second press during the
        // first scan changes only the direction we will display on completion.
        if let sort, sortCache.pending == sort, filterTask != nil { return }
        sortCache.pending = nil
        filterRevision += 1
        filterTask?.cancel()
        filterTask = nil
        guard let index, index.final, let source, problem == nil else { return }
        if !typing && !sortOnly { refreshHeadings() }
        let token = filterRevision
        if !plan.active && query.isEmpty { applyFilter(nil, token: token); return }
        do {
            if let sort {
                if let hit = sortCache.lookup(sort) {
                    try source.verify()
                    applyFilter(hit.rows(descending: plan.descending), token: token)
                    return
                }
                if changes.isEmpty, let orders = try reader?.bufferedSortOrders(plan, search: query, in: index) {
                    finishSort(orders, for: sort, token: token)
                    return
                }
                sortCache.pending = sort
            } else if changes.isEmpty, let instant = try reader?.bufferedQuery(plan, search: query, in: index) {
                applyFilter(instant, token: token)
                return
            }
        } catch {
            failed(error.localizedDescription, version: revision)
            return
        }
        let filteredRows = sortCache.filteredRows
        let plan = self.plan
        let changes = self.changes
        let version = revision
        filterTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                if typing && !query.isEmpty && source.size > 4 << 20 { try await Task.sleep(for: .milliseconds(60)) }
                var reader = Reader(source)
                if let sort {
                    let orders = try reader.sortOrders(column: sort.column, numeric: sort.numeric,
                        conditions: plan.conditions, search: query, changes: changes, in: index, filteredRows: filteredRows)
                    try Task.checkCancellation()
                    await self?.finishSort(orders, for: sort, token: token)
                } else {
                    let result = try reader.query(plan, search: query, changes: changes, in: index)
                    try Task.checkCancellation()
                    await self?.applyFilter(result, token: token)
                }
            } catch is CancellationError {} catch {
                if !Task.isCancelled { await self?.failed(error.localizedDescription, version: version) }
            }
        }
        status()
    }
    private func finishSort(_ orders: SortOrders, for key: SortCache.Key, token: Int) {
        guard filterRevision == token else { return }
        sortCache.pending = nil
        sortCache.insert(orders, for: key)
        applyFilter(orders.rows(descending: plan.descending), token: token)
    }

    func applyFilter(_ result: ResultRows?, token: Int) {
        guard filterRevision == token else { return }
        filterTask = nil
        grid.deselectAll(nil)
        if plan.sort == nil && plan.group == nil { sortCache.filteredRows = result }
        self.result = result
        collapsed.removeAll()
        matches = result?.displayed(collapsed: [])
        grid.reloadData()
        if grid.numberOfRows > 0 { grid.scrollRowToVisible(0) }
        status()
    }

    func rebuildMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let format = index?.format
        let title = format.map { "\($0.encoding.rawValue)   ·   \($0.delimiter.label)   ·   \($0.header ? "Header" : "No header")" } ?? "File Format"
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        func section(_ title: String, _ labels: [String], selection: Int, base: Int) {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            item.submenu = sub
            for (i, label) in labels.enumerated() {
                let choice = sub.addItem(withTitle: label, action: #selector(changeFormat(_:)), keyEquivalent: "")
                choice.tag = base + i
                choice.target = self
                choice.state = i == selection ? .on : .off
            }
        }
        section("First Row", ["Detect Automatically", "Use as Header", "Show as Data"],
                selection: options.header.map { $0 ? 1 : 2 } ?? 0, base: 10)
        section("Separator", ["Detect Automatically"] + Delimiter.allCases.map(\.label),
                selection: options.delimiter.flatMap { Delimiter.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0, base: 20)
        section("Text Encoding", ["Detect Automatically"] + Encoding.allCases.map(\.rawValue),
                selection: options.encoding.flatMap { Encoding.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0, base: 30)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Reset to Automatic", action: #selector(changeFormat(_:)), keyEquivalent: "").target = self
        details.menu = menu
        details.isHidden = false
        details.invalidateIntrinsicContentSize()
    }
    @objc private func changeFormat(_ item: NSMenuItem) {
        guard !dirty && !saving else { NSSound.beep(); return }
        overrides.removeAll()
        plan = Query()
        let i = item.tag % 10
        switch item.tag / 10 {
        case 1: options.header = i == 0 ? nil : i == 1
        case 2: options.delimiter = i == 0 ? nil : Delimiter.allCases[i-1]
        case 3: options.encoding = i == 0 ? nil : Encoding.allCases[i-1]
        default: options = Options()
        }
        reloadFile()
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(reloadFile): url != nil && !saving
        case #selector(saveDocument): dirty && canWrite
        case #selector(saveAs): canWrite
        case #selector(exportView): canWrite && filterTask == nil
        case #selector(editCell): canWrite && grid.focusColumn > 0 && selected != nil
        case #selector(columnActions): index?.final == true && (index?.columns ?? 0) > 0
        case #selector(resetView): needsQuery
        case #selector(showFormatting), #selector(toggleOriginal): formatButton.isEnabled
        case #selector(copyRow): grid.selectedRow >= 0
        case #selector(inspectCell): grid.selectedRow >= 0 && grid.focusColumn > 0
        case #selector(goToRow): (index?.count ?? 0) > 0
        default: index != nil
        }
    }
}
