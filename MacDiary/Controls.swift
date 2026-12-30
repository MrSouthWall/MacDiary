import AppKit

extension NSView {
    @discardableResult func fixed(_ width: CGFloat? = nil, _ height: CGFloat? = nil) -> Self {
        if let width { widthAnchor.constraint(equalToConstant: width).isActive = true }
        if let height { heightAnchor.constraint(equalToConstant: height).isActive = true }
        return self
    }
    func pin(in parent: NSView, inset: CGFloat = 0) {
        translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset),
        ])
    }
}

final class ActionButton: NSButton {
    var actionBlock: () -> Void = {}
    convenience init(_ title: String, icon: String? = nil, run: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        if let icon {
            image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
        target = self
        action = #selector(trigger)
        actionBlock = run
    }
    @objc private func trigger() { actionBlock() }
}

final class Choice: NSPopUpButton {
    var selected: (Int) -> Void = { _ in }
    convenience init(_ titles: [String], index: Int = 0, changed: @escaping (Int) -> Void) {
        self.init(frame: .zero, pullsDown: false)
        addItems(withTitles: titles)
        if titles.indices.contains(index) { selectItem(at: index) }
        self.selected = changed
        target = self
        action = #selector(trigger)
    }
    @objc private func trigger() { if indexOfSelectedItem >= 0 { selected(indexOfSelectedItem) } }
}

final class Toggle: NSButton {
    private var changed: (Bool) -> Void = { _ in }
    convenience init(_ title: String, _ on: Bool, changed: @escaping (Bool) -> Void) {
        self.init(frame: .zero)
        setButtonType(.switch)
        self.title = title
        state = on ? .on : .off
        self.changed = changed
        target = self
        action = #selector(trigger)
    }
    @objc private func trigger() { changed(state == .on) }
}

final class DayPicker: NSDatePicker {
    private var changed: (Date) -> Void = { _ in }
    convenience init(_ date: Date, changed: @escaping (Date) -> Void) {
        self.init(frame: .zero)
        datePickerStyle = .textFieldAndStepper
        datePickerElements = .yearMonthDay
        maxDate = Date()
        dateValue = date
        self.changed = changed
        target = self
        action = #selector(trigger)
    }
    @objc private func trigger() { changed(dateValue) }
}

final class Surface: NSView {
    var tinted = false
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 16, yRadius: 16)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        if tinted {
            NSGradient(
                starting: NSColor.systemBlue.withAlphaComponent(0.115),
                ending: NSColor.systemBlue.withAlphaComponent(0.014))?.draw(in: path, angle: -24)
        }
        NSColor.separatorColor.withAlphaComponent(0.23).setStroke()
        path.lineWidth = 0.7
        path.stroke()
    }
}

enum UI {
    static let blue = NSColor.systemBlue
    static let secondary = NSColor.secondaryLabelColor
    static func label(
        _ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor
    ) -> NSTextField {
        let view = NSTextField(labelWithString: text)
        view.textColor = color
        view.font = .systemFont(ofSize: size, weight: weight)
        view.lineBreakMode = .byTruncatingTail
        view.maximumNumberOfLines = 1
        view.setContentCompressionResistancePriority(.init(400), for: .horizontal)
        view.setContentHuggingPriority(.init(249), for: .horizontal)
        return view
    }
    static func note(_ text: String, color: NSColor = .secondaryLabelColor) -> NSTextField {
        let view = NSTextField(wrappingLabelWithString: text)
        view.font = .systemFont(ofSize: 12)
        view.textColor = color
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }
    static func icon(_ symbol: String, _ size: CGFloat = 16, color: NSColor = .systemBlue) -> NSImageView {
        let view = NSImageView()
        view.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(
            .init(pointSize: size, weight: .medium))
        view.contentTintColor = color
        view.imageScaling = .scaleProportionallyDown
        return view.fixed(size + 5, size + 5)
    }
    static func space() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        view.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        return view.fixed(nil, 1)
    }
    static func row(_ children: [NSView], gap: CGFloat = 10, equal: Bool = false) -> NSStackView {
        let stack = NSStackView(views: children)
        stack.orientation = .horizontal
        stack.spacing = gap
        stack.alignment = .centerY
        stack.detachesHiddenViews = true
        if equal { stack.distribution = .fillEqually }
        return stack
    }
    static func column(_ children: [NSView], gap: CGFloat = 12) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = gap
        stack.alignment = .leading
        for child in children { append(child, to: stack) }
        return stack
    }
    static func append(_ view: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    static func card(_ children: [NSView], inset: CGFloat = 18, gap: CGFloat = 13, tinted: Bool = false) -> NSView {
        let surface = Surface()
        surface.tinted = tinted
        column(children, gap: gap).pin(in: surface, inset: inset)
        return surface
    }
    static func glass(_ child: NSView, radius: CGFloat = 18) -> NSView {
        let content = NSView()
        child.pin(in: content, inset: 9)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = radius
            glass.contentView = content
            content.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                content.widthAnchor.constraint(equalTo: glass.widthAnchor),
                content.heightAnchor.constraint(equalTo: glass.heightAnchor),
            ])
            return glass
        }
        let material = NSVisualEffectView()
        material.material = .popover
        material.blendingMode = .withinWindow
        material.wantsLayer = true
        material.layer?.cornerRadius = radius
        material.layer?.masksToBounds = true
        content.pin(in: material)
        return material
    }
    static func title(_ text: String, symbol: String? = nil, trailing: NSView? = nil) -> NSView {
        var items = [NSView]()
        if let symbol { items.append(icon(symbol, 15)) }
        let label = label(text, size: 15, weight: .semibold)
        items += [label, space()]
        if let trailing { items.append(trailing) }
        return row(items, gap: 7)
    }
    static func divider() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        return box
    }
    static func line(_ title: String, _ value: String, icon: String? = nil, color: NSColor = .labelColor) -> NSView {
        var views = [NSView]()
        if let icon { views.append(self.icon(icon, 14)) }
        let v = label(value, weight: .medium, color: color)
        v.alignment = .right
        v.toolTip = value
        v.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return row(views + [label(title, color: secondary), space(), v])
    }
    static func metric(_ title: String, _ value: String, _ symbol: String, color: NSColor = .systemBlue) -> NSView {
        let heading = row(
            [icon(symbol, 14, color: color), label(title, size: 12, weight: .medium, color: secondary)], gap: 5)
        let number = label(value, size: 21, weight: .semibold)
        number.font = .monospacedDigitSystemFont(ofSize: 21, weight: .semibold)
        number.toolTip = title + "  " + value
        return column([heading, number], gap: 6)
    }
    typealias Tile = (String, String, String)
    static func grid(_ tiles: [Tile], columns: Int = 3, tinted: Bool = false) -> NSView {
        var rows = [NSView]()
        for i in stride(from: 0, to: tiles.count, by: columns) {
            if i > 0 { rows.append(divider()) }
            let cells: [NSView] = (i..<(i + columns)).map { index in
                if index >= tiles.count { return NSView() }
                let (title, value, symbol) = tiles[index]
                return metric(title, value, symbol)
            }
            rows.append(row(cells, gap: 16, equal: true))
        }
        return card(rows, inset: 19, gap: 14, tinted: tinted)
    }
    static func empty(_ text: String, icon: String = "chart.bar") -> NSView {
        card([row([self.icon(icon, 21, color: .secondaryLabelColor), note(text)])], inset: 21)
    }
    static func details(_ pairs: [(String, String)], columns: Int = 2) -> NSView {
        var lines = [NSView]()
        for i in stride(from: 0, to: pairs.count, by: columns) {
            let cells: [NSView] = (i..<(i + columns)).map { idx in
                guard idx < pairs.count else { return NSView() }
                return line(pairs[idx].0, pairs[idx].1)
            }
            lines.append(row(cells, gap: 30, equal: true))
        }
        return column(lines)
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

// A native, scrollable and sortable table. A selection opens a detail view
// without creating one view hierarchy per stored process or event.
final class DiaryTable: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    struct Row {
        var id: String
        var values: [String]
        var numbers: [Double]
        init(_ id: String, _ values: [String], _ numbers: [Double] = []) {
            self.id = id
            self.values = values
            self.numbers = numbers
        }
    }
    private var rows: [Row] = []
    private let table = NSTableView()
    private var chosen: ((String) -> Void)?
    init(_ headers: [String], rows: [Row], height: CGFloat = 320, selection: ((String) -> Void)? = nil) {
        self.rows = rows
        self.chosen = selection
        super.init(frame: .zero)
        table.style = .inset
        table.backgroundColor = .clear
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 28
        table.intercellSpacing = NSSize(width: 6, height: 3)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for (i, header) in headers.enumerated() {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(i)))
            col.title = header
            col.width = i == 0 ? 155 : (headers.count <= 3 ? 170 : 104)
            col.minWidth = i == 0 ? 115 : 70
            col.sortDescriptorPrototype = NSSortDescriptor(key: String(i), ascending: i == 0)
            table.addTableColumn(col)
        }
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(selectRow)
        documentView = table
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        fixed(nil, min(height, CGFloat(max(rows.count, 1)) * 31 + 34))
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func selectRow() {
        guard rows.indices.contains(table.clickedRow) else { return }
        chosen?(rows[table.clickedRow].id)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, let index = Int(id.rawValue), rows[row].values.indices.contains(index)
        else { return nil }
        let label =
            table.makeView(withIdentifier: id, owner: nil) as? NSTextField
            ?? UI.label("", size: 12, weight: index == 0 ? .medium : .regular)
        label.identifier = id
        label.stringValue = rows[row].values[index]
        label.toolTip = rows[row].values.joined(separator: "   ·   ")
        if index == 0 && chosen != nil { label.textColor = .systemBlue }
        return label
    }
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let sort = table.sortDescriptors.first, let key = sort.key, let index = Int(key) else { return }
        rows.sort { lhs, rhs in
            let a = sort.ascending ? lhs : rhs
            let b = sort.ascending ? rhs : lhs
            if index > 0 && a.numbers.indices.contains(index - 1) && b.numbers.indices.contains(index - 1) {
                return a.numbers[index - 1] < b.numbers[index - 1]
            }
            return a.values[index].localizedStandardCompare(b.values[index]) == .orderedAscending
        }
        table.reloadData()
    }
}
