import AppKit

final class MainWindow: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    let dashboard: Dashboard
    let sidebar = Sidebar()
    let dates = NSSegmentedControl(
        labels: ["今天", "昨天", "本周", "本月", "今年", "更多"], trackingMode: .selectOne, target: nil, action: nil)
    private let split = NSSplitViewController()
    private let toolbar = NSToolbar(identifier: "MacDiaryToolbar")
    private let rangeID = NSToolbarItem.Identifier("range")
    private let exportID = NSToolbarItem.Identifier("export")
    private let refreshID = NSToolbarItem.Identifier("refresh")

    init(recorder: Recorder, initial: Section? = .overview) {
        dashboard = Dashboard(recorder: recorder)
        // Start the read while AppKit builds the window. No second reload on first display.
        if let initial { dashboard.show(initial) }
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1300, height: 900)
        let size = NSSize(width: min(1160, visible.width - 36), height: min(812, visible.height - 64))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered,
            defer: true)
        super.init(window: window)
        window.delegate = self
        window.title = "MacDiary"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        // The content pane owns the separator so AppKit won't draw a second one.
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 866, height: 585)
        dates.selectedSegment = 0
        dates.target = self
        dates.action = #selector(selectRange)
        dates.segmentStyle = .automatic
        dates.setAccessibilityLabel("时间范围")
        for i in 0..<dates.segmentCount { dates.setWidth(i == 5 ? 74 : 52, forSegment: i) }
        let menu = NSMenu()
        for period in [Period.seven, .thirty, .all, .custom] {
            let item = menu.addItem(withTitle: period.title, action: #selector(extraPeriod(_:)), keyEquivalent: "")
            item.tag = period.rawValue
            item.target = self
        }
        dates.setMenu(menu, forSegment: 5)
        dates.setShowsMenuIndicator(true, forSegment: 5)
        dates.sizeToFit()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.center()
        window.setFrameAutosaveName("MacDiaryWindow")
        // Resolve title bar, toolbar and saved geometry before laying out the split view.
        let item = NSSplitViewItem(sidebarWithViewController: sidebar)
        item.minimumThickness = 192
        item.maximumThickness = 270
        item.preferredThicknessFraction = 0.18
        item.canCollapse = true
        let content = NSSplitViewItem(viewController: dashboard)
        content.minimumThickness = 660
        split.addSplitViewItem(item)
        split.addSplitViewItem(content)
        split.splitView.autosaveName = "MacDiarySplit"
        window.contentViewController = split
        sidebar.didChoose = { [weak self] section in self?.navigate(section) }
        dashboard.navigate = { [weak self] section in self?.navigate(section) }
        dashboard.periodChanged = { [weak self] in self?.syncDates() }
        if let initial { sidebar.select(initial) }
        if initial == .settings || initial == .year { syncDates() }
    }
    required init?(coder: NSCoder) { fatalError() }
    func windowWillClose(_ notification: Notification) {
        dashboard.suspend()
    }
    func windowWillMiniaturize(_ notification: Notification) {
        dashboard.player?.pause()
        if dashboard.section == .keyboard { dashboard.recorder.keyboard.suspend() }
    }
    func windowDidDeminiaturize(_ notification: Notification) { dashboard.update() }
    func navigate(_ section: Section) {
        sidebar.select(section)
        dashboard.show(section)
        syncDates()
    }
    func update() {
        if dashboard.recorder.paused { dashboard.endTrace() }
        sidebar.status(dashboard.recorder)
        if window?.isVisible == true, window?.isMiniaturized == false { dashboard.update() }
    }
    private func syncDates() {
        let period = dashboard.period
        dates.setLabel(period.rawValue >= Period.seven.rawValue ? period.title : "更多", forSegment: 5)
        dates.selectedSegment = min(period.rawValue, 5)
        let order = toolbarDefaultItemIdentifiers(toolbar)
        for id in [rangeID, refreshID, exportID] {
            let summary = dashboard.section != .keyboard
                || (dashboard.recorder.keyboard.showsSummary && dashboard.recorder.keyboard.source != .history)
            let visible = dashboard.showsReport && (id == rangeID ? dashboard.section != .year : summary)
            let position = toolbar.items.firstIndex { $0.itemIdentifier == id }
            if !visible, let position {
                toolbar.removeItem(at: position)
            } else if visible, position == nil, let index = order.firstIndex(of: id) {
                toolbar.insertItem(withItemIdentifier: id, at: min(index, toolbar.items.count))
            }
        }
    }
    @objc private func selectRange() {
        if dates.selectedSegment == 5 {
            if let menu = dates.menu(forSegment: 5) {
                menu.popUp(positioning: nil, at: NSPoint(x: dates.bounds.maxX - 80, y: 0), in: dates)
            }
            syncDates()
        } else if let period = Period(rawValue: dates.selectedSegment) {
            dashboard.select(period)
        }
    }
    @objc private func extraPeriod(_ sender: NSMenuItem) {
        if let period = Period(rawValue: sender.tag) { dashboard.select(period) }
    }
    @objc private func refresh() {
        dashboard.recorder.sample()
        dashboard.reload(afterSample: true)
    }
    @objc private func save(_ sender: NSMenuItem) { dashboard.export(index: sender.tag) }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, rangeID, .flexibleSpace, refreshID, exportID]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        if id == rangeID {
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "时间范围"
            item.view = dates
            return item
        }
        if id == refreshID {
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "立即采样"
            item.toolTip = "立即采样并刷新"
            item.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: item.label)
            item.target = self
            item.action = #selector(refresh)
            return item
        }
        if id == exportID {
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "导出"
            item.toolTip = "导出所选范围"
            item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: item.label)
            item.showsIndicator = true
            let menu = NSMenu()
            for (i, title) in ["导出 CSV 明细…", "导出 JSON 归档…", "保存当前图表和页面 PNG…", "导出硬盘健康报告…"].enumerated() {
                let option = menu.addItem(withTitle: title, action: #selector(save(_:)), keyEquivalent: "")
                option.target = self
                option.tag = i
            }
            item.menu = menu
            return item
        }
        return nil
    }
}

final class Sidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row: Equatable {
        case group(String), page(Section)
    }
    private let table = NSTableView()
    private let rows: [Row] = [
        .page(.overview),
        .group("活动"), .page(.keyboard), .page(.mouse), .page(.apps),
        .group("系统"), .page(.disks), .page(.memory), .page(.performance), .page(.network), .page(.battery), .page(.events),
        .group("回顾"), .page(.replay), .page(.year), .page(.compare),
    ]
    private let state = UI.label("正在记录", .emphasis)
    private let dot = UI.icon("circle.fill", 8, color: .systemGreen)
    var didChoose: ((Section) -> Void)?
    private var selecting = false
    private var settings: ActionButton!
    override func loadView() {
        let base = NSVisualEffectView()
        base.material = .sidebar
        base.blendingMode = .behindWindow
        view = base
        let list = NSScrollView()
        list.automaticallyAdjustsContentInsets = false
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.drawsBackground = false
        table.style = .sourceList
        table.rowSizeStyle = .default
        table.headerView = nil
        table.addTableColumn(NSTableColumn(identifier: .init("sections")))
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        table.allowsEmptySelection = true
        list.documentView = table
        settings = ActionButton("", icon: "gearshape") { [weak self] in self?.didChoose?(.settings) }
        settings.toolTip = "设置"
        settings.setAccessibilityLabel("设置")
        settings.isBordered = false
        settings.fixed(28, 24)
        let separator = UI.divider()
        let footer = UI.row([dot, state, UI.space(), settings])
        for child in [list, separator, footer] {
            child.translatesAutoresizingMaskIntoConstraints = false
            base.addSubview(child)
        }
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: base.safeAreaLayoutGuide.topAnchor),
            list.leadingAnchor.constraint(equalTo: base.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: base.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: separator.topAnchor),
            separator.leadingAnchor.constraint(equalTo: base.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: base.trailingAnchor),
            footer.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: UI.Space.row),
            footer.leadingAnchor.constraint(equalTo: base.leadingAnchor, constant: UI.Space.inset),
            footer.trailingAnchor.constraint(equalTo: base.trailingAnchor, constant: -UI.Space.section),
            footer.bottomAnchor.constraint(equalTo: base.bottomAnchor, constant: -UI.Space.row),
        ])
    }
    func status(_ recorder: Recorder) {
        state.stringValue =
            recorder.failure != nil ? "存储异常" : recorder.paused ? "已暂停" : recorder.importing ? "正在导入" : "正在记录"
        dot.contentTintColor = recorder.failure != nil ? .systemRed : recorder.paused ? .systemOrange : .systemGreen
    }
    func select(_ section: Section) {
        _ = view
        selecting = true
        defer { selecting = false }
        settings.contentTintColor = section == .settings ? .systemBlue : .secondaryLabelColor
        if let index = rows.firstIndex(of: .page(section)) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        } else {
            table.deselectAll(nil)
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .group = rows[row] { return true }
        return false
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .page = rows[row] { return true }
        return false
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: "")
        cell.addSubview(label)
        cell.textField = label
        switch rows[row] {
        case .group(let title):
            label.stringValue = title
        case .page(let section):
            label.stringValue = section.title
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: section.icon, accessibilityDescription: nil)
            cell.addSubview(icon)
            cell.imageView = icon
        }
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if !selecting, rows.indices.contains(table.selectedRow), case .page(let section) = rows[table.selectedRow] {
            didChoose?(section)
        }
    }
}
