import AppKit
import PeekCore

extension Viewer {
    @objc func toggleFilters() {
        valuesPopover?.close()
        showFilters.toggle()
        refreshFilterButtons()
    }

    func refreshFilterButtons() {
        filtersButton.isEnabled = index?.final == true && (index?.columns ?? 0) > 0 && problem == nil
        filtersButton.state = showFilters ? .on : .off
        let count = plan.conditions.count
        filtersButton.title = count == 0 ? "Filters" : "Filters (\(count))"
        let icon = showFilters || count > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
        filtersButton.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        filtersButton.sizeToFit()
        (grid.headerView as? ColumnHeaderView)?.configureFilters(self)
    }

    @objc func chooseValues(_ button: NSButton) { showValues(button.tag) }

    func showValues(_ position: Int) {
        guard let index, index.final, position > 0, position <= index.columns,
              let header = grid.headerView, let source, problem == nil else { return }
        valuesPopover?.close()
        formattingPopover.close()
        grid.scrollColumnToVisible(position)
        let popover = NSPopover()
        let panel = ValueFilters(viewer: self, column: position - 1, index: index)
        popover.contentViewController = panel
        popover.behavior = .transient
        valuesPopover = popover
        var anchor = header.headerRect(ofColumn: position).intersection(header.visibleRect)
        if anchor.width > 30 { anchor.origin.x = anchor.maxX - 30; anchor.size.width = 30 }
        popover.show(relativeTo: anchor, of: header, preferredEdge: .maxY)
        panel.loadValues(source: source, index: index, plan: plan, query: rowSearch, changes: changes)
    }
}

final class ChoiceTable: NSTableView {
    // One mouse target across the entire row, including the button. Keyboard
    // and accessibility presses still go through the native checkbox.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil else { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard index >= 0, let cell = view(atColumn: 0, row: index, makeIfNecessary: true) as? ChoiceCell else {
            super.mouseDown(with: event)
            return
        }
        // Use the checkbox's own action once, including clicks in the margins or on the count.
        // performClick adds a synchronous press animation on each click.
        cell.check.state = cell.check.state == .on ? .off : .on
        cell.check.sendAction(cell.check.action, to: cell.check.target)
    }
}

final class ChoiceCell: NSTableCellView {
    let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let count = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        check.alignment = .left
        check.lineBreakMode = .byTruncatingTail
        check.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        for v in [check, count] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            v.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            check.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            check.trailingAnchor.constraint(equalTo: count.leadingAnchor, constant: -10),
            count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        ])
    }
    required init?(coder: NSCoder) { nil }
}

private final class ValueFilters: NSViewController, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate {
    private weak var viewer: Viewer?
    private let column: Int
    private let heading: String
    private let search = NSSearchField()
    private let table = ChoiceTable()
    private let info = NSTextField(labelWithString: "")
    private let notice = NSTextField(labelWithString: "Loading values…")
    private let selectAll = NSButton(title: "Select All", target: nil, action: nil)
    private let none = NSButton(title: "None", target: nil, action: nil)
    private let clear = NSButton(title: "Clear Filter", target: nil, action: nil)
    private let apply = NSButton(title: "Apply", target: nil, action: nil)
    private var all = [ColumnValue]()
    private var visible = [ColumnValue]()
    private var checked = Set<String>()
    private var loading = true
    private var busy = false
    private var valuesTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var version = 0
    private var existingRule: String?

    init(viewer: Viewer, column: Int, index: RowIndex) {
        self.viewer = viewer
        self.column = column
        heading = Viewer.preview(index.heading(at: column))
        super.init(nibName: nil, bundle: nil)
        switch viewer.plan.conditions[column] {
        case .oneOf(let values): checked = values
        case .rule(.contains, let value): search.stringValue = value
        case let .rule(op, value): existingRule = "\(op.rawValue) \(value)"
        case nil: break
        }
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let title = NSTextField(labelWithString: "Filter \(heading)")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.toolTip = heading
        search.placeholderString = "Search values"
        search.setAccessibilityLabel("Search \(heading) values")
        search.delegate = self
        search.target = self
        search.action = #selector(submitSearch)
        search.sendsWholeSearchString = true
        let actions = NSStackView(views: [selectAll, none, NSView(), info])
        actions.spacing = 8
        for button in [selectAll, none] {
            button.controlSize = .small
            button.target = self
            button.action = #selector(selectValues(_:))
        }
        info.font = .systemFont(ofSize: 11)
        info.textColor = .secondaryLabelColor
        info.lineBreakMode = .byTruncatingTail
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        table.style = .plain
        table.headerView = nil
        table.allowsColumnResizing = false
        table.allowsColumnReordering = false
        table.rowHeight = 26
        table.intercellSpacing = .zero
        table.usesAlternatingRowBackgroundColors = true
        table.selectionHighlightStyle = .none
        table.setAccessibilityLabel("Values and row counts")
        let valueColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("value"))
        valueColumn.resizingMask = .autoresizingMask
        table.addTableColumn(valueColumn)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        scroll.heightAnchor.constraint(equalToConstant: 212).isActive = true
        notice.textColor = .secondaryLabelColor
        notice.alignment = .center
        notice.maximumNumberOfLines = 4
        notice.lineBreakMode = .byWordWrapping
        notice.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(notice)
        NSLayoutConstraint.activate([
            notice.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            notice.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            notice.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -24)
        ])
        clear.target = self
        clear.action = #selector(removeFilter)
        clear.isEnabled = viewer?.plan.conditions[column] != nil
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelOperation(_:)))
        cancel.keyEquivalent = "\u{1b}"
        apply.target = self
        apply.action = #selector(commit)
        apply.keyEquivalent = "\r"
        let footer = NSStackView(views: [clear, NSView(), cancel, apply])
        footer.spacing = 6
        let stack = NSStackView(views: [title, search, actions, scroll, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 14, right: 16)
        for v in stack.arrangedSubviews {
            v.widthAnchor.constraint(equalToConstant: 324).isActive = true
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        view = stack
        preferredContentSize = view.fittingSize
        refreshControls()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        table.sizeLastColumnToFit()
        view.window?.makeFirstResponder(search)
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        valuesTask?.cancel()
        searchTask?.cancel()
        version += 1
        if viewer?.valuesPopover?.contentViewController === self { viewer?.valuesPopover = nil }
    }

    func loadValues(source: Source, index: RowIndex, plan: Query, query: String, changes: Changes) {
        let column = self.column
        valuesTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                var reader = Reader(source)
                let list = try reader.columnValues(column, plan: plan, search: query, changes: changes, in: index)
                try Task.checkCancellation()
                await self?.receive(list)
            } catch is CancellationError {} catch {
                await self?.showProblem(error.localizedDescription)
            }
        }
    }

    private func showProblem(_ description: String) {
        notice.stringValue = description
        search.isEnabled = false
    }
    private func receive(_ list: [ColumnValue]) {
        all = list
        loading = false
        filterList()
    }

    func controlTextDidChange(_ notification: Notification) { filterList() }

    private func filterList() {
        guard !loading else { return }
        version += 1
        searchTask?.cancel()
        let term = search.stringValue
        let token = version
        let list = all
        if term.isEmpty { display(list, token: token); return }
        busy = true
        refreshControls()
        searchTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let result = try? ColumnValue.matching(term, in: list), !Task.isCancelled else { return }
            await self?.display(result, token: token)
        }
    }

    private func display(_ result: [ColumnValue], token: Int) {
        guard version == token else { return }
        busy = false
        visible = result
        table.reloadData()
        if !result.isEmpty { table.scrollRowToVisible(0) }
        notice.isHidden = !result.isEmpty
        notice.setAccessibilityElement(result.isEmpty)
        notice.stringValue = result.isEmpty
            ? (search.stringValue.isEmpty ? "No values match the other filters" : "No matching values")
            : ""
        refreshControls()
    }

    private func refreshControls() {
        selectAll.title = search.stringValue.isEmpty ? "Select All" : "Select Matches"
        selectAll.isEnabled = !busy && !visible.isEmpty
        none.isEnabled = !checked.isEmpty
        let useSearch = checked.isEmpty && !search.stringValue.isEmpty
        apply.title = useSearch ? "Apply Matches" : "Apply"
        apply.isEnabled = !loading && !busy && (useSearch ? !visible.isEmpty : !checked.isEmpty)
        if loading { info.stringValue = "" }
        else if busy { info.stringValue = "Searching…" }
        else if !checked.isEmpty { info.stringValue = "\(checked.count.formatted()) selected" }
        else if let existingRule, search.stringValue.isEmpty { info.stringValue = existingRule }
        else { info.stringValue = "\(visible.count.formatted()) \(visible.count == 1 ? "value" : "values")" }
        info.toolTip = info.stringValue
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visible.indices.contains(row) else { return nil }
        let entry = visible[row]
        let identifier = NSUserInterfaceItemIdentifier("choice")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? ChoiceCell ?? ChoiceCell()
        cell.identifier = identifier
        cell.check.title = entry.text.isEmpty ? "(Empty)" : Viewer.preview(entry.text)
        cell.check.toolTip = entry.text.isEmpty ? "Blank or missing value" : String(entry.text.prefix(1500))
        cell.check.target = self
        cell.check.action = #selector(toggleValue(_:))
        cell.check.tag = row
        cell.check.state = checked.contains(entry.text) ? .on : .off
        cell.count.stringValue = entry.count.formatted()
        cell.count.setAccessibilityLabel("Matching rows")
        return cell
    }

    @objc private func toggleValue(_ button: NSButton) {
        guard visible.indices.contains(button.tag) else { return }
        let value = visible[button.tag].text
        if button.state == .on { checked.insert(value) } else { checked.remove(value) }
        refreshControls()
    }
    @objc private func selectValues(_ sender: NSButton) {
        if sender === none { checked.removeAll() }
        else { checked.formUnion(visible.lazy.map(\.text)) }
        table.reloadData()
        refreshControls()
    }
    @objc private func submitSearch() {
        if !search.stringValue.isEmpty && apply.isEnabled && view.window?.currentEvent?.type == .keyDown {
            commit()
        }
    }
    override func cancelOperation(_ sender: Any?) { viewer?.valuesPopover?.close() }
    @objc private func removeFilter() { finish(nil) }
    @objc private func commit() {
        guard apply.isEnabled else { return }
        if checked.isEmpty { finish(Condition(.contains, search.stringValue)) }
        else { finish(.oneOf(checked)) }
    }
    private func finish(_ condition: Condition?) {
        guard let viewer, viewer.valuesPopover?.contentViewController === self else { return }
        viewer.valuesPopover?.close()
        viewer.plan.conditions[column] = condition
        viewer.updateFilter()
        viewer.window?.makeFirstResponder(viewer.grid)
    }
}
