import AppKit
import PeekCore

final class DropSurface: NSView {
    weak var appDelegate: Application?
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        appDelegate?.openFiles(urls)
        return true
    }
}

final class ColumnHeaderView: NSTableHeaderView {
    private var buttons = [Int:NSButton]()

    // Header tracking normally waits for mouse-up and interprets click counts.
    // Only dividers need tracking. Each press on a title requests exactly one sort.
    func sortTarget(at point: NSPoint) -> Int? {
        let position = column(at: point)
        guard position > 0, headerRect(ofColumn: position).insetBy(dx: 4, dy: 0).contains(point),
              buttons[position]?.frame.contains(point) != true else { return nil }
        return position
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !event.modifierFlags.contains(.control), let position = sortTarget(at: point),
              let viewer = (tableView as? Grid)?.viewer else {
            super.mouseDown(with: event)
            return
        }
        viewer.sortColumn(position)
    }

    override func layout() {
        super.layout()
        positionButtons()
    }

    override func accessibilityChildren() -> [Any]? {
        // AppKit normally exposes only the sort cells of a table header.
        var children = super.accessibilityChildren() ?? []
        for column in buttons.keys.sorted() {
            if let button = buttons[column], !children.contains(where: { ($0 as? NSButton) === button }) {
                children.append(button)
            }
        }
        return children
    }

    func positionButtons() {
        guard let tableView else { return }
        for (position, button) in buttons where position < tableView.numberOfColumns {
            let rect = headerRect(ofColumn: position)
            button.frame = NSRect(x: rect.maxX - 27, y: rect.minY, width: 23, height: rect.height)
        }
    }

    func configureFilters(_ viewer: Viewer) {
        guard let tableView else { return }
        let active = viewer.plan.conditions
        for position in Array(buttons.keys) where position >= tableView.numberOfColumns ||
            (!viewer.showFilters && active[position - 1] == nil) {
            buttons.removeValue(forKey: position)?.removeFromSuperview()
        }
        for (position, column) in tableView.tableColumns.enumerated() where position > 0 {
            let applied = active[position - 1] != nil
            let visible = viewer.showFilters || applied
            (column.headerCell as? ColumnHeader)?.showsFilter = visible
            guard visible else { continue }
            let button: NSButton
            if let existing = buttons[position] { button = existing }
            else {
                button = NSButton()
                button.isBordered = false
                button.imagePosition = .imageOnly
                button.tag = position
                button.target = viewer
                button.action = #selector(Viewer.chooseValues(_:))
                addSubview(button)
                buttons[position] = button
            }
            let name = viewer.index?.heading(at: position - 1) ?? column.title
            let label = applied ? "Edit filter for \(name)" : "Filter \(name)"
            button.setAccessibilityLabel(label)
            button.toolTip = label
            button.image = NSImage(systemSymbolName: applied ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                                   accessibilityDescription: nil)
            button.contentTintColor = applied ? .controlAccentColor : .secondaryLabelColor
        }
        positionButtons()
        needsDisplay = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let position = column(at: convert(event.locationInWindow, from: nil))
        return (tableView as? Grid)?.viewer?.columnMenu(position)
    }
}

final class Grid: NSTableView {
    weak var viewer: Viewer?
    var focusColumn = 1 {
        didSet { if oldValue != focusColumn { refreshHighlight() } }
    }
    var canvas: GridCanvas?
    func refreshHighlight() { canvas?.needsDisplay = true }
    override func reloadData() {
        super.reloadData()
        canvas?.changed()
    }
    override func noteNumberOfRowsChanged() {
        super.noteNumberOfRowsChanged()
        canvas?.changed()
    }
    override func draw(_ dirtyRect: NSRect) {
        if canvas == nil { super.draw(dirtyRect) }
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let viewer, viewer.groupIndex(row(at: point)) != nil { viewer.toggleGroup(row(at: point)); return }
        let index = column(at: point)
        if index >= 0 { focusColumn = index }
        super.mouseDown(with: event)
        refreshHighlight()
    }
    override func keyDown(with event: NSEvent) {
        if [36, 49, 76].contains(event.keyCode), let viewer, viewer.groupIndex(selectedRow) != nil {
            viewer.toggleGroup(selectedRow)
            return
        }
        switch event.keyCode {
        case 123, 124:
            if numberOfColumns > 1 {
                focusColumn = min(numberOfColumns - 1, max(0, focusColumn + (event.keyCode == 123 ? -1 : 1)))
                if selectedRow < 0 && numberOfRows > 0 { selectRowIndexes([0], byExtendingSelection: false) }
                scrollColumnToVisible(focusColumn)
            }
        case 49: viewer?.inspectCell()
        case 36, 76: viewer?.editCell()
        case 53: viewer?.clearFilter()
        default: super.keyDown(with: event)
        }
    }
    @objc func copy(_ sender: Any?) { viewer?.copySelection() }
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let selected = row(at: point), field = column(at: point)
        guard selected >= 0 && field >= 0 else { return nil }
        focusColumn = field
        selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
        let menu = NSMenu()
        func add(_ label: String, _ symbol: String, _ action: Selector, key: String = "", target: AnyObject?) {
            let item = menu.addItem(withTitle: label, action: action, keyEquivalent: key)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = target
        }
        if field > 0 {
            add("Edit Cell…", "pencil", #selector(Viewer.editCell), key: "e", target: viewer)
            add("Filter by This Value", "line.3.horizontal.decrease.circle", #selector(Viewer.filterSelection), target: viewer)
            add("Copy Cell", "doc.on.doc", #selector(copy(_:)), key: "c", target: self)
            add("Inspect Cell", "text.magnifyingglass", #selector(Viewer.inspectCell), target: viewer)
        }
        add("Copy Row", "rectangle.grid.3x1", #selector(Viewer.copyRow), key: "C", target: viewer)
        return menu
    }
}

extension Viewer: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { matches?.count ?? index?.count ?? 0 }

    func tableViewColumnDidResize(_ notification: Notification) {
        (grid.headerView as? ColumnHeaderView)?.positionButtons()
        grid.canvas?.changed()
    }

    func tableViewSelectionDidChange(_ notification: Notification) { grid.refreshHighlight() }

    // Cell-based AppKit metadata is provided lazily for accessibility, tooltips
    // and native fallback. No row view, label or button is built for grid data.
    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row >= 0, row < numberOfRows(in: grid),
              let tableColumn, let pos = Int(tableColumn.identifier.rawValue) else { return nil }
        if let group = groupIndex(row) { return pos == 0 ? groupTitle(group) : nil }
        let real = matches?[row] ?? row
        if pos == 0 { return (real + 1).formatted() }
        let fields = fieldsForRow(real)
        guard fields.indices.contains(pos - 1) else { return "" }
        return Self.preview(displayStyle(pos).render(fields[pos - 1]))
    }

    func tableView(_ tableView: NSTableView, toolTipFor cell: NSCell, rect: NSRectPointer,
                   tableColumn: NSTableColumn?, row: Int, mouseLocation: NSPoint) -> String {
        guard row >= 0, row < numberOfRows(in: grid),
              let tableColumn, let pos = Int(tableColumn.identifier.rawValue) else { return "" }
        if let group = groupIndex(row) { return groupTitle(group) ?? "" }
        if pos == 0 { return "Select to copy this row" }
        let fields = fieldsForRow(matches?[row] ?? row)
        return fields.indices.contains(pos - 1) ? String(fields[pos - 1].prefix(1500)) : ""
    }

    nonisolated static func preview(_ value: String) -> String {
        let short = value.utf8.count > 4096 ? String(value.prefix(1000)) + "…" : value
        if !short.utf8.contains(where: { $0 == 10 || $0 == 13 || $0 == 9 }) { return short }
        return short.replacingOccurrences(of: "\r\n", with: " ↵ ").replacingOccurrences(of: "\n", with: " ↵ ")
            .replacingOccurrences(of: "\r", with: " ↵ ").replacingOccurrences(of: "\t", with: " ⇥ ")
    }

    static func statusColor(_ text: String) -> NSColor {
        let tone: NSColor
        switch text.lowercased() {
        case "complete","completed","approved","active","paid","yes","true","delivered","passed": tone = .systemGreen
        case "pending","in progress","on hold","unpaid","processing","open": tone = .systemOrange
        case "rejected","failed","no","false","error","overdue": tone = .systemRed
        case "refunded","closed","cancelled","canceled","inactive": tone = .systemPurple
        default: tone = .systemBlue
        }
        return NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua
            return tone.blended(withFraction: dark ? 0.28 : 0.38, of: dark ? .white : .black) ?? tone
        }
    }

    func font(for kind: DisplayStyle) -> NSFont {
        switch kind {
        case .identifier: codeFont
        case .status: .systemFont(ofSize: bodyFont.pointSize - 1, weight: .medium)
        case .date, .phone: numericFont
        default: kind.numeric ? numericFont : bodyFont
        }
    }

    func style(_ column: NSTableColumn, position: Int) {
        guard let index else { return }
        column.minWidth = 52
        column.maxWidth = 2500
        let rowNumbers = position == 0
        let header = rowNumbers ? "#" : Self.preview(index.heading(at: position - 1))
        let kind = displayStyle(position)
        let headingCell = ColumnHeader(textCell: header)
        headingCell.kind = rowNumbers || !smart ? nil : kind
        column.headerCell = headingCell
        column.title = header
        column.headerToolTip = rowNumbers ? "Source row" : "\(header)  ·  \(kind.rawValue)  ·  Click to sort. Right-click for column options."
        let values = sampleValues(position)
        let font = font(for: kind)
        var measured = [String: CGFloat]()
        let widths = values.prefix(64).map { raw -> CGFloat in
            if let width = measured[raw] { return width }
            let width = (Self.preview(kind.render(raw)) as NSString).size(withAttributes: [.font: font]).width
            measured[raw] = width
            return width
        }.sorted()
        let typical = widths.isEmpty ? 60 : widths[Int(ceil(Double(widths.count - 1) * 0.96))]
        let heading = (header as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width
        let padding: CGFloat = kind == .status ? 44 : 30
        column.width = rowNumbers ? ceil(("8,888,888" as NSString).size(withAttributes: [.font: numberFont]).width) + 22
            : ceil(min(420, max(86, heading + 46, typical + padding)))
        column.headerCell.alignment = kind.numeric || rowNumbers ? .right : .left
        column.isEditable = false
        if let cell = column.dataCell as? NSTextFieldCell {
            cell.setAccessibilityLabel(rowNumbers ? "Row" : header)
            cell.font = rowNumbers ? numberFont : font
            cell.alignment = column.headerCell.alignment
            cell.lineBreakMode = .byTruncatingTail
            cell.usesSingleLineMode = true
        }
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        guard let position = Int(tableColumn.identifier.rawValue), position > 0 else { return }
        sortColumn(position)
    }

    func addColumns() {
        guard let index, index.columns > 0 else { return }
        while grid.numberOfColumns <= index.columns {
            let position = grid.numberOfColumns
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(position)))
            style(column, position: position)
            grid.addTableColumn(column)
            refreshHeading(position)
        }
    }
    @objc func fitColumns() {
        for (pos, column) in grid.tableColumns.enumerated() { style(column, position: pos) }
        refreshHeadings()
        grid.reloadData()
    }
    @objc func zoomText(_ item: NSMenuItem) {
        let size: CGFloat = item.tag == 0 ? 13 : min(24, max(10, bodyFont.pointSize + CGFloat(item.tag)))
        bodyFont = .systemFont(ofSize: size)
        numberFont = .monospacedDigitSystemFont(ofSize: size - 1, weight: .regular)
        numericFont = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        codeFont = .monospacedSystemFont(ofSize: size - 1, weight: .regular)
        grid.rowHeight = ceil(size * 2.12)
        fitColumns()
    }
}

final class ColumnHeader: NSTableHeaderCell {
    var kind: DisplayStyle?
    var showsFilter = false
    override func drawInterior(withFrame rect: NSRect, in view: NSView) {
        var area = rect.insetBy(dx: 10, dy: 0)
        if showsFilter { area.size.width -= 19 }
        guard area.width > 0, !stringValue.isEmpty else { return }
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
        let title = stringValue as NSString
        let size = title.size(withAttributes: attributes)
        if !showsFilter, let kind, area.width > 36, let symbol = NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium).applying(.init(paletteColors: [.secondaryLabelColor]))) {
            let x = alignment == .right ? max(area.minX, area.maxX - size.width - 19) : area.minX
            symbol.draw(in: NSRect(x: x, y: floor(area.midY - symbol.size.height / 2), width: symbol.size.width, height: symbol.size.height))
            area.origin.x += 19
            area.size.width -= 19
        }
        area.origin.y = floor(area.midY - size.height / 2)
        area.size.height = ceil(size.height)
        title.draw(in: area, withAttributes: attributes)
    }
}
