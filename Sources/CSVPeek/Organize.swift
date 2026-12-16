import AppKit
import PeekCore

extension Viewer {
    @objc func columnActions() {
        let position = max(1, grid.focusColumn)
        guard let menu = columnMenu(position), let header = grid.headerView else { return }
        grid.scrollColumnToVisible(position)
        let rect = header.headerRect(ofColumn: position)
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.maxY), in: header)
    }

    func sortColumn(_ position: Int, descending: Bool? = nil) {
        guard let index, position > 0, position <= index.columns, !saving else { return }
        let numeric = (overrides[position] ?? prediction(position).style).numeric
        completions.dismiss()
        let previous = plan.sort
        plan.sortBy(position - 1, numeric: numeric, descending: descending)
        grid.focusColumn = position
        if let previous, previous != plan.sort { refreshHeading(previous + 1) }
        refreshHeading(position)
        // A click during indexing is applied when the final batch arrives.
        if index.final { updateFilter(sortOnly: true) }
    }

    func columnMenu(_ position: Int) -> NSMenu? {
        guard let index, position > 0 && position <= index.columns else { return nil }
        let c = position - 1
        let name = String(Self.preview(index.heading(at: c)).prefix(44))
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ tag: Int, _ symbol: String, active: Bool = false) {
            let item = menu.addItem(withTitle: title, action: #selector(organize(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.representedObject = position
            item.state = active ? .on : .off
            item.isEnabled = (index.final && !saving) || tag == 9
        }
        menu.addItem(withTitle: name, action: nil, keyEquivalent: "").isEnabled = false
        add("Sort Ascending", 1, "arrow.up", active: plan.sort == c && !plan.descending)
        add("Sort Descending", 2, "arrow.down", active: plan.sort == c && plan.descending)
        if plan.sort != nil { add("Clear Sort", 3, "arrow.up.arrow.down") }
        menu.addItem(.separator())
        add("Filter Values…", 10, "checklist")
        add("Filter by Condition…", 4, "line.3.horizontal.decrease.circle")
        if plan.conditions[c] != nil { add("Clear This Filter", 5, "xmark.circle") }
        if plan.group != c { add("Group by \(name)", 6, "square.stack.3d.up") }
        if plan.group != nil { add("Ungroup", 7, "rectangle.split.3x1") }
        if needsQuery { add("Reset View", 8, "arrow.counterclockwise") }
        menu.addItem(.separator())
        add("Format Column…", 9, "paintbrush")
        return menu
    }

    @objc private func organize(_ item: NSMenuItem) {
        guard let position = item.representedObject as? Int else { return }
        let c = position - 1
        switch item.tag {
        case 1,2: sortColumn(position, descending: item.tag == 2); return
        case 3: plan.sort = nil; plan.numeric = false
        case 4: filterColumn(c); return
        case 5: plan.conditions[c] = nil
        case 6: plan.group = c
        case 7: plan.group = nil
        case 8: resetView(); return
        case 9: presentFormatting(position); return
        case 10: showValues(position); return
        default: return
        }
        updateFilter()
    }
    @objc func resetView() {
        completions.dismiss()
        plan = Query()
        search.stringValue = ""
        updateFilter()
        window?.makeFirstResponder(grid)
    }
    @objc func filterSelection() {
        let c = grid.focusColumn - 1
        guard let selected, c >= 0 else { return }
        let raw = selected.fields.indices.contains(c) ? selected.fields[c] : ""
        plan.conditions[c] = raw.isEmpty ? Condition(.blank, "") : Condition(.equals, raw)
        updateFilter()
    }
    func filterColumn(_ column: Int) {
        guard let window, let index else { return }
        let alert = NSAlert()
        alert.messageText = "Filter \(String(index.heading(at: column).prefix(64)))"
        alert.informativeText = "Compare original values. Rows must match every active filter."
        let choice = NSPopUpButton(frame: NSRect(x: 0, y: 38, width: 320, height: 26))
        choice.addItems(withTitles: Comparison.allCases.map(\.rawValue))
        let previous = plan.conditions[column]
        choice.selectItem(withTitle: Comparison.contains.rawValue)
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
        if case let .rule(operation, value) = previous {
            input.stringValue = value
            choice.selectItem(withTitle: operation.rawValue)
        } else if previous != nil {
            alert.informativeText = "Applying a condition replaces the checked values in this column."
        }
        input.placeholderString = "Value"
        input.setAccessibilityLabel("Filter value")
        let container = NSView(frame: NSRect(x: 0,y: 0,width: 320,height: 66))
        container.addSubview(input)
        container.addSubview(choice)
        choice.target = self
        choice.action = #selector(filterOperationChanged(_:))
        filterOperationChanged(choice)
        alert.accessoryView = container
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")
        if previous != nil { alert.addButton(withTitle: "Clear Filter") }
        alert.window.initialFirstResponder = input.isEnabled ? input : choice
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response != .alertSecondButtonReturn else { return }
            let operation = Comparison.allCases[choice.indexOfSelectedItem]
            if response == .alertThirdButtonReturn || (input.isEnabled && input.stringValue.isEmpty) {
                self.plan.conditions[column] = nil
            } else {
                self.plan.conditions[column] = Condition(operation, input.stringValue)
            }
            self.updateFilter()
        }
    }
    @objc private func filterOperationChanged(_ popup: NSPopUpButton) {
        let selected = Comparison.allCases[popup.indexOfSelectedItem]
        let field = popup.superview?.subviews.compactMap { $0 as? NSTextField }.first
        field?.isEnabled = selected != .blank && selected != .filled
    }

    func refreshHeading(_ position: Int) {
        guard let index, position > 0, grid.tableColumns.indices.contains(position) else { return }
        let c = position - 1
        var prefix = ""
        if plan.sort == c { prefix += plan.descending ? "↓ " : "↑ " }
        if plan.group == c { prefix += "≡ " }
        grid.tableColumns[position].title = prefix + Self.preview(index.heading(at: c))
    }
    func refreshHeadings() {
        for position in grid.tableColumns.indices where position > 0 { refreshHeading(position) }
        refreshFilterButtons()
    }
    func groupIndex(_ row: Int) -> Int? {
        guard let matches, matches.indices.contains(row), matches[row] < 0 else { return nil }
        return ~matches[row]
    }
    // Keep the table at a fixed row height. Implementing isGroupRow makes
    // AppKit measure every record each time the row order or count changes.
    // The canvas and native value provider already render the group titles.

    func groupTitle(_ id: Int) -> String? {
        guard let result, result.groups.indices.contains(id) else { return nil }
        let group = result.groups[id]
        let value = group.name.isEmpty ? "(Empty)" : Self.preview(group.name)
        let marker = collapsed.contains(id) ? "▸" : "▾"
        return "\(marker)  \(value)    ·    \(group.range.count.formatted()) \(group.range.count == 1 ? "row" : "rows")"
    }
    func toggleGroup(_ row: Int) {
        guard let id = groupIndex(row) else { return }
        if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
        matches = result?.displayed(collapsed: collapsed)
        grid.deselectAll(nil)
        grid.reloadData()
        grid.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        window?.makeFirstResponder(grid)
    }
}
