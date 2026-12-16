import AppKit
import PeekCore

// The list lives below the toolbar in the document window. The native search
// field keeps its field editor, selection, input method and keyboard focus.
@MainActor final class HeadingCompletions: NSVisualEffectView {
    enum Action: Int, CaseIterable {
        case complete, contains, equals, ascending, descending
        var title: String { ["", ":", "=", "↑", "↓"][rawValue] }
        var label: String {
            ["Complete", "Contains", "Equals", "Sort ascending by", "Sort descending by"][rawValue]
        }
    }

    private weak var viewer: Viewer?
    private var items = [SearchHeading]()
    private var rows = [[NSButton]]()
    private var selected = -1
    private var first = 0
    private let limit = 6
    private let line: CGFloat = 30
    private let guide = NSTextField(labelWithString: "")
    var highlighted: SearchHeading? { items.indices.contains(selected) ? items[selected] : nil }
    var best: SearchHeading? { highlighted ?? items.first }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 336, height: 0))
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        setAccessibilityLabel("Column suggestions")
        guide.font = .systemFont(ofSize: 11)
        guide.textColor = .secondaryLabelColor
        guide.alignment = .center
        addSubview(guide)
        for i in 0..<limit {
            var row = [NSButton]()
            for action in Action.allCases {
                let button = NSButton(title: action.title, target: self, action: #selector(choose(_:)))
                button.tag = i * Action.allCases.count + action.rawValue
                button.isBordered = false
                button.refusesFirstResponder = true
                button.wantsLayer = true
                if action == .complete {
                    button.alignment = .left
                    button.lineBreakMode = .byTruncatingTail
                    button.font = .systemFont(ofSize: 13, weight: .medium)
                } else {
                    button.font = .systemFont(ofSize: 15, weight: .medium)
                }
                addSubview(button)
                row.append(button)
            }
            rows.append(row)
        }
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    func present(_ results: [SearchHeading], viewer: Viewer) {
        guard !results.isEmpty, let root = viewer.window?.contentView, viewer.search.window != nil else {
            dismiss()
            return
        }
        self.viewer = viewer
        items = results
        selected = -1
        first = 0
        let rect = root.convert(viewer.search.bounds, from: viewer.search)
        let height = line * CGFloat(min(items.count, limit)) + 34
        let right = min(root.bounds.maxX - 8, max(344, rect.maxX))
        frame = NSRect(x: right - 336, y: root.bounds.maxY - height - 2, width: 336, height: height)
        autoresizingMask = [.minXMargin, .minYMargin]
        if superview == nil { root.addSubview(self, positioned: .above, relativeTo: nil) }
        refresh()
    }

    func dismiss() {
        removeFromSuperview()
        items = []
        selected = -1
        viewer = nil
    }

    func move(_ step: Int) {
        guard !items.isEmpty else { return }
        selected = selected < 0 ? (step > 0 ? 0 : items.count - 1) : (selected + step + items.count) % items.count
        first = min(selected, max(first, selected - limit + 1))
        refresh()
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: items[selected].name, .priority: NSAccessibilityPriorityLevel.medium.rawValue
        ])
    }

    private func refresh() {
        layer?.borderColor = NSColor.separatorColor.cgColor
        guide.frame = NSRect(x: 6, y: bounds.height - 24, width: 324, height: 18)
        guide.stringValue = viewer?.sortRequest != nil
            ? "↑ Ascending     ↓ Descending     Return to sort"
            : "Tab to complete      : Contains      = Equals      ↑ ↓ Sort"
        let sorting = viewer?.sortRequest != nil
        for (i, row) in rows.enumerated() {
            let visible = items.indices.contains(first + i)
            for button in row { button.isHidden = !visible }
            guard visible else { continue }
            let heading = items[first + i]
            let chosen = first + i == selected
            for (j, button) in row.enumerated() {
                let action = Action.allCases[j]
                if action == .complete {
                    let title = heading.name == heading.token ? heading.name : "\(heading.token)  \(heading.name)"
                    button.title = "  " + Viewer.preview(title)
                    button.frame = NSRect(x: 6, y: 5 + CGFloat(i) * line, width: sorting ? 258 : 192, height: line)
                } else {
                    button.isHidden = sorting && (action == .contains || action == .equals)
                    button.frame = NSRect(x: 198 + CGFloat(j - 1) * 33, y: 5 + CGFloat(i) * line, width: 33, height: line)
                }
                let label = "\(action.label) \(heading.name)"
                button.setAccessibilityLabel(label)
                button.toolTip = label
                button.layer?.backgroundColor = chosen ? NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor : nil
            }
        }
    }

    @objc private func choose(_ sender: NSButton) {
        let i = first + sender.tag / Action.allCases.count
        guard items.indices.contains(i), let action = Action(rawValue: sender.tag % Action.allCases.count) else { return }
        viewer?.chooseHeading(items[i], action: action)
    }
}

extension Viewer {
    // A trailing sort command may follow a filter. Return commits the sort
    // to the normal column header and leaves the filter in the search field.
    var sortRequest: (filter: String, name: String, descending: Bool)? {
        let text = search.stringValue
        guard let range = text.range(of: "sort:", options: [.backwards, .caseInsensitive]),
              range.lowerBound == text.startIndex || text[text.index(before: range.lowerBound)].isWhitespace,
              headingSearch?.heading(named: "sort") == nil else { return nil }
        let term = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
        let filter = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        return (filter, term.hasPrefix("-") ? String(term.dropFirst()) : term, term.hasPrefix("-"))
    }

    var rowSearch: String {
        let text = sortRequest?.filter ?? search.stringValue
        if let field = headingSearch?.filter(text), field.value.isEmpty { return "" }
        return text
    }

    func controlTextDidChange(_ notification: Notification) {
        let text = search.stringValue
        if let editor = search.currentEditor() as? NSTextView, !editor.hasMarkedText(),
           editor.selectedRange() == NSRange(location: text.utf16.count, length: 0), let catalog = headingSearch {
            // Tab supplies a colon. An immediate equals sign switches it to exact.
            if text.hasSuffix(":="), let heading = catalog.heading(named: String(text.dropLast(2))) {
                chooseHeading(heading, action: .equals)
                return
            }
            if let last = text.last, (last == ":" || last == "="), sortRequest == nil, let best = completions.best {
                let prefix = String(text.dropLast()).lowercased()
                if completions.highlighted != nil || (!prefix.isEmpty && best.token.lowercased().hasPrefix(prefix)
                    && catalog.suggestions(prefix).count == 1 && catalog.filter(text) == nil) {
                    chooseHeading(best, action: last == ":" ? .contains : .equals)
                    return
                }
            }
            let choices: [SearchHeading]
            if let request = sortRequest {
                choices = request.name.isEmpty ? catalog.headings : catalog.suggestions(request.name)
            } else {
                choices = catalog.filter(text) == nil ? catalog.suggestions(text) : []
            }
            completions.present(choices, viewer: self)
        } else {
            completions.dismiss()
        }
        updateFilter(typing: true)
    }

    func controlTextDidEndEditing(_ notification: Notification) { completions.dismiss() }
    func windowDidResignKey(_ notification: Notification) { completions.dismiss() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === search, !textView.hasMarkedText(), let heading = completions.best else { return false }
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)): completions.move(1)
        case #selector(NSResponder.moveUp(_:)): completions.move(-1)
        case #selector(NSResponder.cancelOperation(_:)): completions.dismiss()
        case #selector(NSResponder.insertTab(_:)): chooseHeading(heading, action: .complete)
        case #selector(NSResponder.insertNewline(_:)):
            guard completions.highlighted != nil || sortRequest != nil else { return false }
            chooseHeading(heading, action: .complete)
        default: return false
        }
        return true
    }

    func runSortCommand() -> Bool {
        guard let request = sortRequest, let heading = headingSearch?.heading(named: request.name) else { return false }
        chooseHeading(heading, action: .complete)
        return true
    }

    func chooseHeading(_ heading: SearchHeading, action: HeadingCompletions.Action) {
        let request = sortRequest
        completions.dismiss()
        if action == .ascending || action == .descending || request != nil {
            let descending = action == .descending || (action == .complete && request?.descending == true)
            search.stringValue = request?.filter ?? ""
            window?.makeFirstResponder(grid)
            grid.scrollColumnToVisible(heading.column + 1)
            sortColumn(heading.column + 1, descending: descending)
        } else {
            let text = heading.token + (action == .equals ? "=" : ":")
            window?.makeFirstResponder(search)
            search.stringValue = text
            search.currentEditor()?.selectedRange = NSRange(location: text.utf16.count, length: 0)
            updateFilter(typing: true)
        }
    }
}
