import AppKit
import PeekCore

extension Viewer {
    func prediction(_ position: Int) -> Prediction {
        if let list = index?.format.predictions, list.indices.contains(position - 1) {
            return list[position - 1]
        }
        return Prediction.infer(heading: "", values: [])
    }
    func displayStyle(_ position: Int) -> DisplayStyle {
        guard smart, position > 0 else { return .original }
        return overrides[position] ?? prediction(position).style
    }
    func sampleValues(_ position: Int) -> [String] {
        guard let format = index?.format, position > 0 else { return [] }
        return format.sample.dropFirst(format.header ? 1 : 0).prefix(128).compactMap {
            $0.indices.contains(position - 1) && !$0[position - 1].isEmpty ? $0[position - 1] : nil
        }
    }

    func refreshFormatButton() {
        formatButton.title = smart ? "Smart Format" : "Original"
        formatButton.image = NSImage(systemSymbolName: smart ? "wand.and.stars" : "doc.plaintext", accessibilityDescription: nil)
        formatButton.sizeToFit()
    }

    @objc func toggleOriginal() {
        formattingPopover.close()
        smart.toggle()
        refreshFormatButton()
        fitColumns()
    }

    @objc func showFormatting() {
        if formattingPopover.isShown { formattingPopover.performClose(nil); return }
        presentFormatting(max(1, grid.focusColumn))
    }

    func presentFormatting(_ position: Int) {
        guard let index, position > 0 && position <= index.columns else { return }
        formattingPopover.close()
        valuesPopover?.close()
        formattingPopover.behavior = .transient
        formattingPopover.contentViewController = FormatPanel(self, position: position)
        formattingPopover.show(relativeTo: formatButton.bounds, of: formatButton, preferredEdge: .minY)
    }
}

final class FormatPanel: NSViewController {
    private weak var viewer: Viewer?
    private var position: Int
    private let mode = NSSegmentedControl(labels: ["Smart","Original"], trackingMode: .selectOne, target: nil, action: nil)
    private let columns = NSPopUpButton()
    private let styles = NSPopUpButton()
    private let evidence = NSTextField(wrappingLabelWithString: "")
    private let heading = NSTextField(labelWithString: "")
    private let example = NSTextField(labelWithString: "")
    private let reset = NSButton(title: "Reset All", target: nil, action: nil)

    init(_ viewer: Viewer, position: Int) {
        self.viewer = viewer
        self.position = position
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        guard let viewer, let index = viewer.index else { view = NSView(); return }
        let top = NSTextField(labelWithString: "Formatting")
        top.font = .systemFont(ofSize: 15, weight: .semibold)
        mode.target = self
        mode.action = #selector(changePresentation)
        let titleLine = NSStackView(views: [top, NSView(), mode])
        titleLine.alignment = .centerY
        for i in 1...index.columns {
            let name = String(Viewer.preview(index.heading(at: i - 1)).prefix(60))
            columns.addItem(withTitle: "\(i).  \(name)   ·   \(viewer.prediction(i).style.rawValue)")
        }
        columns.selectItem(at: position - 1)
        columns.target = self
        columns.action = #selector(changeColumn)
        columns.setAccessibilityLabel("Column and suggested format")
        styles.target = self
        styles.action = #selector(changeStyle)
        styles.setAccessibilityLabel("Display format")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        evidence.textColor = .secondaryLabelColor
        evidence.font = .systemFont(ofSize: 12)
        evidence.preferredMaxLayoutWidth = 326
        example.lineBreakMode = .byTruncatingMiddle
        example.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        example.maximumNumberOfLines = 1
        let note = NSTextField(labelWithString: "Copy always uses original values.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        reset.target = self
        reset.action = #selector(resetAll)
        reset.controlSize = .small
        let bottom = NSStackView(views: [note, NSView(), reset])
        let separator = NSBox()
        separator.boxType = .separator
        let stack = NSStackView(views: [titleLine, columns, heading, evidence, styles, example, separator, bottom])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(5, after: heading)
        stack.setCustomSpacing(15, after: titleLine)
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 14, right: 18)
        for v in stack.arrangedSubviews {
            v.widthAnchor.constraint(equalToConstant: 326).isActive = true
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        view = stack
        refresh()
    }
    private func refresh() {
        guard let viewer else { return }
        mode.selectedSegment = viewer.smart ? 0 : 1
        let p = viewer.prediction(position)
        heading.stringValue = "Suggested   ·   \(p.style.rawValue)"
        evidence.stringValue = p.reason + (p.sampleCount > 0 ? " Based on \(p.sampleCount) \(p.sampleCount == 1 ? "value" : "values")." : "")
        styles.removeAllItems()
        styles.addItem(withTitle: "Automatic (\(p.style.rawValue))")
        for style in DisplayStyle.allCases {
            let title: String
            switch style {
            case .fraction: title = "Fraction to percent  (0.25 → 25%)"
            case .percent: title = "Percent  (25 → 25%)"
            case .money: title = "Currency  ($ if unspecified)"
            case .date: title = "Date  (YYYY-MM-DD)"
            default: title = style.rawValue
            }
            styles.addItem(withTitle: title)
        }
        let selection = viewer.overrides[position].flatMap { DisplayStyle.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        styles.selectItem(at: selection)
        styles.isEnabled = viewer.smart
        reset.isEnabled = !viewer.overrides.isEmpty || !viewer.smart
        let values = viewer.sampleValues(position)
        let kind = viewer.displayStyle(position)
        if let raw = values.first(where: { kind.render($0) != $0 }) ?? values.first {
            let shown = kind.render(raw)
            example.stringValue = Viewer.preview(shown == raw ? raw : "\(raw)  →  \(shown)")
        } else { example.stringValue = "No sample available" }
        example.toolTip = example.stringValue
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
    }

    @objc private func changeColumn() {
        position = columns.indexOfSelectedItem + 1
        viewer?.grid.scrollColumnToVisible(position)
        refresh()
    }
    @objc private func changePresentation() {
        viewer?.smart = mode.selectedSegment == 0
        viewer?.refreshFormatButton()
        viewer?.fitColumns()
        refresh()
    }
    @objc private func changeStyle() {
        guard let viewer, viewer.grid.tableColumns.indices.contains(position) else { return }
        let option = styles.indexOfSelectedItem
        viewer.overrides[position] = option > 0 ? DisplayStyle.allCases[option - 1] : nil
        viewer.style(viewer.grid.tableColumns[position], position: position)
        viewer.refreshHeadings()
        if viewer.plan.sort == position - 1 {
            viewer.plan.numeric = (viewer.overrides[position] ?? viewer.prediction(position).style).numeric
            viewer.updateFilter()
        }
        viewer.grid.reloadData()
        refresh()
    }
    @objc private func resetAll() {
        viewer?.smart = true
        viewer?.overrides.removeAll()
        viewer?.refreshFormatButton()
        viewer?.fitColumns()
        refresh()
    }
}
