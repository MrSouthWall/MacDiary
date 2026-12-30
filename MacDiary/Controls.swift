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
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        lineBreakMode = .byTruncatingTail
        if titles.indices.contains(index) { selectItem(at: index) }
        toolTip = titleOfSelectedItem
        self.selected = changed
        target = self
        action = #selector(trigger)
    }
    @objc private func trigger() {
        guard indexOfSelectedItem >= 0 else { return }
        toolTip = titleOfSelectedItem
        selected(indexOfSelectedItem)
    }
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
        let edge = 1 / (window?.backingScaleFactor ?? 2)
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: edge / 2, dy: edge / 2),
            xRadius: UI.Radius.card, yRadius: UI.Radius.card)
        UI.surface.setFill()
        path.fill()
        if tinted {
            NSGradient(
                starting: NSColor.systemBlue.withAlphaComponent(0.09),
                ending: NSColor.systemBlue.withAlphaComponent(0.015))?.draw(in: path, angle: -20)
        }
        NSColor.labelColor.withAlphaComponent(tinted ? 0.11 : 0.09).setStroke()
        path.lineWidth = edge
        path.stroke()
    }
}

// Switch constraints in place so resizing preserves edits, focus, and table selections.
final class CardPair: NSView {
    private let breakpoint: CGFloat
    private let sideBySide: [NSLayoutConstraint]
    private let stacked: [NSLayoutConstraint]
    private(set) var isSideBySide = false

    init(_ first: NSView, _ second: NSView, minimumWidth: CGFloat) {
        let gap = UI.Space.section
        breakpoint = 2 * minimumWidth + gap
        sideBySide = [
            second.leadingAnchor.constraint(equalTo: first.trailingAnchor, constant: gap),
            second.widthAnchor.constraint(equalTo: first.widthAnchor),
            second.topAnchor.constraint(equalTo: first.topAnchor),
            second.bottomAnchor.constraint(equalTo: first.bottomAnchor),
        ]
        stacked = [
            second.topAnchor.constraint(equalTo: first.bottomAnchor, constant: gap),
            second.leadingAnchor.constraint(equalTo: first.leadingAnchor),
            second.trailingAnchor.constraint(equalTo: first.trailingAnchor),
        ]
        super.init(frame: .zero)
        for child in [first, second] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate(stacked + [
            first.leadingAnchor.constraint(equalTo: leadingAnchor),
            first.topAnchor.constraint(equalTo: topAnchor),
            second.trailingAnchor.constraint(equalTo: trailingAnchor),
            second.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if (newSize.width >= breakpoint) != isSideBySide { needsUpdateConstraints = true }
    }

    override func updateConstraints() {
        let wide = bounds.width >= breakpoint
        if wide != isSideBySide {
            isSideBySide = wide
            NSLayoutConstraint.deactivate(wide ? stacked : sideBySide)
            NSLayoutConstraint.activate(wide ? sideBySide : stacked)
        }
        super.updateConstraints()
    }
}

enum UI {
    enum Space {
        static let tight: CGFloat = 4
        static let small: CGFloat = 8
        static let row: CGFloat = 12
        static let section: CGFloat = 16
        static let inset: CGFloat = 20
        static let page: CGFloat = 24
    }
    enum Radius {
        static let card: CGFloat = 16
        static let control: CGFloat = 8
        static let key: CGFloat = 6
    }
    enum Style {
        case page, title, heading, body, emphasis, secondary, caption, axis
        case number, smallNumber, amount, timestamp

        var font: NSFont {
            switch self {
            case .page: return .systemFont(ofSize: 26, weight: .bold)
            case .title: return .systemFont(ofSize: 16, weight: .semibold)
            case .heading: return .systemFont(ofSize: 14, weight: .semibold)
            case .body, .secondary: return .systemFont(ofSize: 13)
            case .emphasis: return .systemFont(ofSize: 13, weight: .medium)
            case .caption: return .systemFont(ofSize: 12, weight: .medium)
            case .axis: return .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            case .number: return .monospacedDigitSystemFont(ofSize: 24, weight: .semibold)
            case .smallNumber: return .monospacedDigitSystemFont(ofSize: 20, weight: .semibold)
            case .amount: return .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            case .timestamp: return .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            }
        }
        var color: NSColor {
            switch self {
            case .secondary, .caption, .axis: return .secondaryLabelColor
            default: return .labelColor
            }
        }
    }
    static let canvas = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.105, green: 0.11, blue: 0.125, alpha: 1)
            : NSColor(srgbRed: 0.955, green: 0.962, blue: 0.975, alpha: 1)
    }
    static let surface = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.155, green: 0.162, blue: 0.178, alpha: 1) : .white
    }

    static func label(_ text: String, _ style: Style = .body, color: NSColor? = nil) -> NSTextField {
        let view = NSTextField(labelWithString: text)
        view.textColor = color ?? style.color
        view.font = style.font
        view.lineBreakMode = .byTruncatingTail
        view.maximumNumberOfLines = 1
        view.setContentCompressionResistancePriority(.init(400), for: .horizontal)
        view.setContentHuggingPriority(.init(249), for: .horizontal)
        return view
    }
    static func wrapping(_ text: String, _ style: Style = .secondary) -> NSTextField {
        let view = NSTextField(wrappingLabelWithString: text)
        view.font = style.font
        view.textColor = style.color
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }
    static func icon(_ symbol: String, _ size: CGFloat = 16, color: NSColor = .systemBlue) -> NSImageView {
        let view = NSImageView()
        view.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(
            .init(pointSize: size, weight: .medium))
        view.contentTintColor = color
        view.setAccessibilityElement(false)
        view.imageScaling = .scaleProportionallyDown
        return view.fixed(size + 4, size + 4)
    }
    static func space() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        view.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        return view.fixed(nil, 1)
    }
    static func row(_ children: [NSView], gap: CGFloat = Space.small, equal: Bool = false) -> NSStackView {
        let stack = NSStackView(views: children)
        stack.orientation = .horizontal
        stack.spacing = gap
        stack.alignment = .centerY
        stack.detachesHiddenViews = true
        if equal { stack.distribution = .fillEqually }
        return stack
    }
    static func column(_ children: [NSView], gap: CGFloat = Space.row) -> NSStackView {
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
    static func card(_ children: [NSView], gap: CGFloat = Space.row, tinted: Bool = false,
                     balanceRows: Bool = false) -> NSView {
        let surface = Surface()
        surface.tinted = tinted
        let stack = column(children, gap: gap)
        let inset = Space.section
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        // Share extra height between rows in paired cards, without stretching controls.
        if balanceRows && children.count > 1 {
            stack.distribution = .equalSpacing
            stack.setHuggingPriority(.init(100), for: .vertical)
        }
        // Align headings across unequal lists. A single summary row can float in its card.
        let placement = children.count == 1
            ? stack.centerYAnchor.constraint(equalTo: surface.centerYAnchor)
            : stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: inset)
        let bottom = stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -inset)
        bottom.priority = .init(200)
        NSLayoutConstraint.activate([
            placement,
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -inset),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: surface.bottomAnchor, constant: -inset),
            bottom,
        ])
        return surface
    }
    static func info(_ text: String, label: String = "统计说明") -> NSButton {
        info(label: label) {
            let message = wrapping(text, .body).fixed(280)
            message.preferredMaxLayoutWidth = 280
            return message
        }
    }
    static func info(label: String, content: @escaping () -> NSView) -> NSButton {
        let button = ActionButton("", icon: "info.circle") {}
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = label
        button.setAccessibilityLabel(label)
        let popover = NSPopover()
        popover.behavior = .transient
        button.actionBlock = { [weak button] in
            guard let button else { return }
            if popover.isShown {
                popover.performClose(nil)
                return
            }
            let controller = NSViewController()
            let container = NSView()
            content().pin(in: container, inset: Space.section)
            container.setFrameSize(container.fittingSize)
            controller.view = container
            controller.preferredContentSize = container.frame.size
            popover.contentViewController = controller
            popover.contentSize = container.frame.size
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        }
        return button.fixed(20, 20)
    }
    static func title(_ text: String, symbol: String? = nil, help: String? = nil, trailing: NSView? = nil) -> NSView {
        var items = [NSView]()
        if let symbol { items.append(icon(symbol, 16)) }
        let heading = label(text, .title)
        heading.toolTip = text
        items.append(heading)
        if let help { items.append(info(help, label: text + "说明")) }
        items.append(space())
        if let trailing { items.append(trailing) }
        let line = row(items)
        line.heightAnchor.constraint(greaterThanOrEqualToConstant: Space.page).isActive = true
        return line
    }
    static func divider() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        return box
    }
    static func line(_ title: String, _ value: String) -> NSView {
        let v = label(value, .amount)
        v.alignment = .right
        v.toolTip = value
        v.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return row([label(title, .secondary), space(), v])
    }

    // Keep each reading as a single accessible value while de-emphasizing its units.
    static func number(_ title: String, _ value: String, primary: Bool = true) -> NSTextField {
        let style: Style = primary ? .number : .smallNumber
        let number = label(value, style, color: value == "—" ? .tertiaryLabelColor : .labelColor)
        if value.first?.isNumber == true {
            let formatted = NSMutableAttributedString(attributedString: number.attributedStringValue)
            for index in value.indices where value[index].isLetter || value[index] == "%" || value[index] == "°" {
                formatted.addAttributes([.font: Style.heading.font, .foregroundColor: NSColor.secondaryLabelColor],
                    range: NSRange(index...index, in: value))
            }
            number.attributedStringValue = formatted
        }
        number.toolTip = title + "  " + value
        return number
    }
    static func metric(_ title: String, _ value: String, _ symbol: String, primary: Bool = true, color: NSColor = .systemBlue) -> NSView {
        let heading = row([icon(symbol, 14, color: color), label(title, .emphasis, color: .secondaryLabelColor)])
        return column([heading, number(title, value, primary: primary)], gap: Space.tight)
    }
    typealias Tile = (String, String, String)
    static func grid(_ tiles: [Tile], columns: Int = 3, tinted: Bool = false) -> NSView {
        let tiles = tiles.filter { $0.1 != "—" }
        guard !tiles.isEmpty else { return empty("这段时间暂无记录") }
        let columns = tiles.count == 4 && columns == 3 ? 2 : min(columns, tiles.count)
        var rows = [NSView]()
        for i in stride(from: 0, to: tiles.count, by: columns) {
            if i > 0 { rows.append(divider()) }
            let cells: [NSView] = (i..<(i + columns)).map { index in
                if index >= tiles.count { return NSView() }
                let (title, value, symbol) = tiles[index]
                return metric(title, value, symbol, primary: tinted)
            }
            rows.append(row(cells, gap: Space.inset, equal: true))
        }
        return card(rows, gap: Space.row, tinted: tinted)
    }
    static func link(_ title: String, action: @escaping () -> Void) -> NSButton {
        let button = ActionButton(title, icon: "chevron.right", run: action)
        button.isBordered = false
        button.imagePosition = .imageTrailing
        button.contentTintColor = .linkColor
        button.font = Style.emphasis.font
        button.image = button.image?.withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        button.setAccessibilityLabel(title)
        return button
    }
    static func pair(_ left: NSView, _ right: NSView, minimumWidth: CGFloat = 344) -> NSView {
        CardPair(left, right, minimumWidth: minimumWidth)
    }
    static func empty(_ text: String, icon: String = "chart.bar", action: NSView? = nil) -> NSView {
        var items: [NSView] = [self.icon(icon, 20, color: .secondaryLabelColor), wrapping(text)]
        if let action { items += [space(), action] }
        return card([row(items, gap: Space.row)])
    }
    static func details(_ pairs: [(String, String)], columns: Int = 2) -> NSView {
        var lines = [NSView]()
        for i in stride(from: 0, to: pairs.count, by: columns) {
            let cells: [NSView] = (i..<(i + columns)).map { idx in
                guard idx < pairs.count else { return NSView() }
                return line(pairs[idx].0, pairs[idx].1)
            }
            lines.append(row(cells, gap: Space.page * 1.5, equal: true))
        }
        return column(lines)
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        UI.canvas.setFill()
        dirtyRect.fill()
    }
}

// Optional in-cell bars use one scale across the entire column, including offscreen rows.
private final class ReadingCell: NSTableCellView {
    var fraction: CGFloat = 0 { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard fraction > 0, backgroundStyle != .emphasized else { return }
        var rect = bounds.insetBy(dx: 0, dy: 4)
        rect.size.width *= fraction
        NSColor.systemBlue.withAlphaComponent(0.13).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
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
    private var numericColumns = Set<Int>()
    private let barColumn: Int?
    private let barMaximum: Double
    init(_ headers: [String], rows: [Row], height: CGFloat = 320, barColumn: Int? = nil, selection: ((String) -> Void)? = nil) {
        self.rows = rows
        self.chosen = selection
        self.barColumn = barColumn
        if let column = barColumn {
            barMaximum = rows.compactMap { $0.numbers.indices.contains(column - 1) ? $0.numbers[column - 1] : nil }.max() ?? 0
        } else {
            barMaximum = 0
        }
        super.init(frame: .zero)
        table.style = .inset
        table.backgroundColor = .clear
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 30
        table.intercellSpacing = NSSize(width: 8, height: 2)
        // Start at minimum widths so the table can fit before its first resize.
        table.columnAutoresizingStyle = headers.count > 6 ? .firstColumnOnlyAutoresizingStyle : .uniformColumnAutoresizingStyle
        for (i, header) in headers.enumerated() {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(i)))
            col.title = header
            if i > 0, let first = rows.first, first.numbers.indices.contains(i - 1) {
                numericColumns.insert(i)
                col.headerCell.alignment = .right
            }
            col.minWidth = i == 0 ? 106 : 76
            col.width = headers.count <= 6 ? col.minWidth : (i == 0 ? 160 : 108)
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
        fixed(nil, min(height, CGFloat(max(rows.count, 1)) * 32 + 32))
    }
    required init?(coder: NSCoder) { fatalError() }
    // A page snapshot can include tables below the main scroll view's viewport.
    // Instantiate just the rows that fit inside each table, even when offscreen.
    func prepareForSnapshot() {
        let range = table.rows(in: contentView.bounds)
        guard range.location != NSNotFound else { return }
        for row in range.location..<NSMaxRange(range) {
            _ = table.rowView(atRow: row, makeIfNecessary: true)
        }
        table.layoutSubtreeIfNeeded()
    }
    @objc private func selectRow() {
        guard rows.indices.contains(table.clickedRow) else { return }
        chosen?(rows[table.clickedRow].id)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, let index = Int(id.rawValue), rows[row].values.indices.contains(index)
        else { return nil }
        let cell = table.makeView(withIdentifier: id, owner: nil) as? ReadingCell ?? ReadingCell()
        if index == barColumn, barMaximum > 0, rows[row].numbers.indices.contains(index - 1) {
            cell.fraction = rows[row].numbers[index - 1] / barMaximum
        } else {
            cell.fraction = 0
        }
        if cell.textField == nil {
            cell.identifier = id
            let field = UI.label("", index == 0 ? .emphasis : .body)
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            cell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        guard let label = cell.textField else { return nil }
        label.stringValue = rows[row].values[index]
        label.toolTip = rows[row].values.joined(separator: "   ·   ")
        if numericColumns.contains(index) {
            label.font = UI.Style.amount.font
            label.alignment = .right
        }
        label.textColor = label.stringValue == "—" ? .secondaryLabelColor : index == 0 && chosen != nil ? .linkColor : .labelColor
        return cell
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
