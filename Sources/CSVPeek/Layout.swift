import AppKit
import PeekCore

private extension NSToolbarItem.Identifier {
    static let open = Self("Open")
    static let formatting = Self("Formatting")
    static let columnFilters = Self("ColumnFilters")
    static let filter = Self("Filter")
}

extension Viewer {
    func setup(_ window: NSWindow) {
        let root = DropSurface()
        root.appDelegate = appDelegate
        root.registerForDraggedTypes([.fileURL])
        window.contentView = root
        search.placeholderString = "Filter rows or type a column"
        search.setAccessibilityLabel("Filter rows")
        search.toolTip = "Filter rows (⌘F) · Column:value contains · Column=value equals · sort:Column"
        search.setAccessibilityHelp("Type a column name. Use Tab to complete it, colon for contains, or equals for an exact match.")
        search.delegate = self
        search.target = self
        search.action = #selector(finishSearch)
        search.sendsWholeSearchString = true
        search.widthAnchor.constraint(equalToConstant: 242).isActive = true
        filtersButton.title = "Filters"
        filtersButton.bezelStyle = .texturedRounded
        filtersButton.setButtonType(.toggle)
        filtersButton.imagePosition = .imageLeading
        filtersButton.target = self
        filtersButton.action = #selector(toggleFilters)
        filtersButton.toolTip = "Show or hide filter buttons in column headings"
        filtersButton.isEnabled = false
        refreshFilterButtons()
        formatButton.target = self
        formatButton.action = #selector(showFormatting)
        formatButton.bezelStyle = .texturedRounded
        formatButton.imagePosition = .imageLeading
        formatButton.isEnabled = false
        formatButton.toolTip = "Review suggested column formats (⌘I)"
        refreshFormatButton()
        let toolbar = NSToolbar(identifier: "Viewer")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbarStyle = .unifiedCompact
        window.toolbar = toolbar

        grid.style = .plain
        grid.headerView = ColumnHeaderView(frame: grid.headerView?.frame ?? NSRect(x: 0, y: 0, width: 0, height: 26))
        grid.usesAlternatingRowBackgroundColors = true
        grid.gridStyleMask = [.solidVerticalGridLineMask]
        grid.gridColor = .separatorColor
        grid.intercellSpacing = NSSize(width: 1, height: 0)
        grid.allowsColumnReordering = false
        grid.allowsColumnResizing = true
        grid.allowsMultipleSelection = false
        grid.allowsEmptySelection = true
        grid.usesAutomaticRowHeights = false
        grid.rowHeight = 28
        grid.columnAutoresizingStyle = .noColumnAutoresizing
        grid.focusRingType = .default
        grid.setAccessibilityLabel("File contents")
        grid.delegate = self
        grid.dataSource = self
        grid.viewer = self
        grid.target = self
        grid.doubleAction = #selector(editCell)
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        grid.canvas = GridCanvas(grid: grid, scroll: scroll)

        summary.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        details.bezelStyle = .accessoryBarAction
        details.controlSize = .small
        details.setAccessibilityLabel("File format")
        details.toolTip = "Change first row, separator or text encoding"
        details.setContentCompressionResistancePriority(.required, for: .horizontal)
        progress.style = .bar
        progress.controlSize = .small
        progress.isIndeterminate = false
        progress.maxValue = 100
        progress.setAccessibilityLabel("Reading file")
        let separator = NSBox()
        separator.boxType = .separator
        resetViewButton.controlSize = .small
        resetViewButton.target = self
        resetViewButton.action = #selector(resetView)
        resetViewButton.isHidden = true
        let footer = NSStackView(views: [summary,progress,resetViewButton,NSView(),details])
        footer.orientation = .horizontal
        footer.spacing = 12
        footer.alignment = .centerY

        overlay.orientation = .vertical
        overlay.alignment = .centerX
        overlay.spacing = 14
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.image = NSApp.applicationIconImage
        message.alignment = .center
        message.maximumNumberOfLines = 4
        message.lineBreakMode = .byWordWrapping
        message.font = .systemFont(ofSize: 15, weight: .medium)
        message.textColor = .secondaryLabelColor
        openButton.title = "Open File…"
        openButton.bezelStyle = .rounded
        openButton.target = appDelegate
        openButton.action = #selector(Application.openPanel)
        openButton.controlSize = .large
        overlay.addArrangedSubview(icon)
        overlay.addArrangedSubview(message)
        overlay.addArrangedSubview(openButton)
        for view in [scroll,separator,footer,overlay] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: separator.topAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.heightAnchor.constraint(equalToConstant: 34),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            progress.widthAnchor.constraint(equalToConstant: 108),
            overlay.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            overlay.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
            icon.widthAnchor.constraint(equalToConstant: 104),
            icon.heightAnchor.constraint(equalToConstant: 104)
        ])
    }

    func blank() {
        scroll.isHidden = true
        search.isEnabled = false
        progress.isHidden = true
        details.isHidden = true
        summary.stringValue = "Files stay on this Mac"
        message.stringValue = "Drop a CSV or TSV file here"
        window?.makeFirstResponder(openButton)
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.open,.flexibleSpace,.formatting,.columnFilters,.filter]
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace,.open,.formatting,.columnFilters,.filter]
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.autovalidates = false
        switch identifier {
        case .open:
            item.label = "Open"
            item.toolTip = "Open File (⌘O)"
            item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Open file")
            item.target = appDelegate
            item.action = #selector(Application.openPanel)
        case .formatting:
            item.label = "Column Formatting"
            item.view = formatButton
        case .columnFilters:
            item.label = "Filters"
            item.view = filtersButton
        case .filter:
            item.label = "Filter"
            item.view = search
        default: return nil
        }
        return item
    }

    var selected: (row: Int, fields: [String])? {
        let row = grid.selectedRow
        guard row >= 0 && row < numberOfRows(in: grid) else { return nil }
        let real = matches?[row] ?? row
        guard real >= 0 else { return nil }
        return (real, fieldsForRow(real))
    }

    func copySelection() {
        let position = grid.focusColumn - 1
        guard position >= 0 else { copyRow(); return }
        guard let selected, selected.fields.indices.contains(position) else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selected.fields[position], forType: .string)
    }

    @objc func copyRow() {
        guard let selected else { NSSound.beep(); return }
        let line = selected.fields.map { value in
            if value.contains("\"") || value.contains("\t") || value.contains(where: { $0.isNewline }) {
                return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return value
        }.joined(separator: "\t")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(line, forType: .string)
    }

    @objc func inspectCell() {
        let pos = grid.focusColumn - 1
        guard let window, let index, pos >= 0, let selected else { return }
        let field = selected.fields.indices.contains(pos) ? selected.fields[pos] : ""
        let sheet = NSAlert()
        sheet.messageText = String(Self.preview(index.heading(at: pos)).prefix(90))
        sheet.informativeText = "Row \((selected.row + 1).formatted())   ·   Column \(pos + 1)   ·   Original value"
        let scroller = NSScrollView(frame: NSRect(x: 0, y: 0, width: 444, height: 170))
        scroller.hasVerticalScroller = true
        scroller.borderType = .bezelBorder
        let text = NSTextView(frame: scroller.bounds)
        text.textContainerInset = NSSize(width: 7, height: 8)
        text.textContainer?.widthTracksTextView = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.font = .systemFont(ofSize: 14)
        text.isEditable = false
        text.isSelectable = true
        text.string = field
        scroller.documentView = text
        sheet.accessoryView = scroller
        sheet.addButton(withTitle: "Done")
        sheet.addButton(withTitle: "Copy Cell")
        sheet.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(field, forType: .string)
            }
        }
    }

    @objc func goToRow() {
        guard let window, let index, index.count > 0 else { return }
        let sheet = NSAlert()
        sheet.messageText = "Go to Row"
        sheet.informativeText = "Enter a row number from 1 to \(index.count.formatted())." +
            (needsQuery ? " Going to a row resets sorting, filtering and grouping." : "")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
        input.setAccessibilityLabel("Row number")
        sheet.accessoryView = input
        sheet.addButton(withTitle: "Go")
        sheet.addButton(withTitle: "Cancel")
        sheet.window.initialFirstResponder = input
        sheet.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            guard let row = Int(input.stringValue.replacingOccurrences(of: ",", with: "")),
                  row > 0 && row <= (self.index?.count ?? 0) else { NSSound.beep(); self.goToRow(); return }
            self.resetView()
            self.grid.selectRowIndexes(IndexSet(integer: row - 1), byExtendingSelection: false)
            self.grid.scrollRowToVisible(row - 1)
        }
    }
}
