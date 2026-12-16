import AppKit
import Testing
@testable import CSVPeek

@MainActor
private final class Choices: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var toggled = [Int]()
    func numberOfRows(in tableView: NSTableView) -> Int { 3 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = ChoiceCell()
        cell.check.title = "Complete"
        cell.count.stringValue = "2"
        cell.check.tag = row
        cell.check.target = self
        cell.check.action = #selector(record(_:))
        return cell
    }

    @objc private func record(_ button: NSButton) { toggled.append(button.tag) }
}

@MainActor func checkFilterClicks() throws {
    _ = NSApplication.shared
    let choices = Choices()
    let frame = NSRect(x: 0, y: 0, width: 324, height: 212)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    let scroll = NSScrollView(frame: frame)
    window.contentView = scroll
    let table = ChoiceTable(frame: frame)
    table.style = .plain
    table.headerView = nil
    table.rowHeight = 26
    table.intercellSpacing = .zero
    table.selectionHighlightStyle = .none
    table.addTableColumn(NSTableColumn(identifier: .init("value")))
    table.delegate = choices
    table.dataSource = choices
    scroll.documentView = table
    table.sizeLastColumnToFit()
    table.reloadData()
    window.layoutIfNeeded()

    let row = 1
    let cell = try #require(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? ChoiceCell)
    table.layoutSubtreeIfNeeded()
    let bounds = table.rect(ofRow: row)
    let count = table.convert(cell.count.bounds, from: cell.count)
    let points = [
        NSPoint(x: 12, y: bounds.midY), // checkbox
        NSPoint(x: 55, y: bounds.midY), // title
        NSPoint(x: bounds.midX, y: bounds.midY),
        NSPoint(x: count.midX, y: count.midY),
        NSPoint(x: bounds.minX + 1, y: bounds.minY + 1),
        NSPoint(x: bounds.maxX - 1, y: bounds.maxY - 1)
    ]
    for point in points {
        let target = try #require(table.hitTest(table.convert(point, to: table.superview)))
        let location = table.convert(point, to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        choices.toggled.removeAll()
        let wasChecked = cell.check.state == .on
        let down = try event(.leftMouseDown)
        try #require(target === table)
        target.mouseDown(with: down)
        #expect(choices.toggled == [row])
        #expect((cell.check.state == .on) != wasChecked)
    }
}
