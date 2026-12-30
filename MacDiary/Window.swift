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

    init(recorder: Recorder) {
        dashboard = Dashboard(recorder: recorder)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1160, height: 816),
            styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        super.init(window: window)
        window.delegate = self
        let item = NSSplitViewItem(sidebarWithViewController: sidebar)
        item.minimumThickness = 184
        item.maximumThickness = 270
        item.preferredThicknessFraction = 0.18
        item.canCollapse = true
        let content = NSSplitViewItem(viewController: dashboard)
        content.minimumThickness = 660
        split.addSplitViewItem(item)
        split.addSplitViewItem(content)
        split.splitView.autosaveName = "MacDiarySplit"
        window.contentViewController = split
        window.title = "MacDiary"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 866, height: 585)
        dates.selectedSegment = 0
        dates.target = self
        dates.action = #selector(selectRange)
        dates.segmentStyle = .automatic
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
        let visible = window.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1300, height: 900)
        window.setContentSize(NSSize(width: min(1160, visible.width - 36), height: min(812, visible.height - 64)))
        window.center()
        window.setFrameAutosaveName("MacDiaryWindow")
        sidebar.didChoose = { [weak self] section in self?.navigate(section) }
        dashboard.navigate = { [weak self] section in self?.navigate(section) }
        dashboard.periodChanged = { [weak self] in self?.syncDates() }
        navigate(.overview)
    }
    required init?(coder: NSCoder) { fatalError() }
    func windowWillClose(_ notification: Notification) {
        dashboard.endTrace()
    }
    func navigate(_ section: Section) {
        sidebar.select(section)
        dashboard.show(section)
        syncDates()
    }
    func update() {
        if dashboard.recorder.paused { dashboard.endTrace() }
        sidebar.status(dashboard.recorder)
        if window?.isVisible == true { dashboard.update() }
    }
    private func syncDates() {
        let period = dashboard.period
        dates.setLabel(period.rawValue >= Period.seven.rawValue ? period.title : "更多", forSegment: 5)
        dates.selectedSegment = min(period.rawValue, 5)
        dates.isEnabled = dashboard.section != .settings && dashboard.section != .year
        if dashboard.section == .year { dates.selectedSegment = 4 }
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
        dashboard.reload()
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
    private let table = NSTableView()
    private let rows: [Section?] = [
        .overview, nil, .keyboard, .mouse, .apps, nil, .disks, .memory, .performance, .network, .battery, .events, nil,
        .replay, .year, .compare,
    ]
    private let state = UI.label("正在记录", size: 12, weight: .medium)
    private let dot = UI.icon("circle.fill", 8, color: .systemGreen)
    var didChoose: ((Section) -> Void)?
    private var selecting = false
    private var settings: ActionButton!
    override func loadView() {
        let base = NSVisualEffectView()
        base.material = .sidebar
        base.blendingMode = .behindWindow
        view = base
        let icon = UI.icon("waveform.path.ecg.rectangle.fill", 23)
        let brand = UI.row([icon, UI.label("MacDiary", size: 19, weight: .bold)], gap: 8)
        let list = NSScrollView()
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.drawsBackground = false
        table.style = .sourceList
        table.backgroundColor = .clear
        table.headerView = nil
        table.addTableColumn(NSTableColumn(identifier: .init("sections")))
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.intercellSpacing = .init(width: 0, height: 3)
        table.delegate = self
        table.dataSource = self
        table.allowsEmptySelection = true
        list.documentView = table
        settings = ActionButton("", icon: "gearshape") { [weak self] in self?.didChoose?(.settings) }
        settings.toolTip = "设置"
        settings.isBordered = false
        settings.fixed(28, 25)
        let footer = UI.glass(UI.row([dot, state, UI.space(), settings], gap: 5), radius: 20)
        for child in [brand, list, footer] {
            child.translatesAutoresizingMaskIntoConstraints = false
            base.addSubview(child)
        }
        NSLayoutConstraint.activate([
            brand.topAnchor.constraint(equalTo: base.safeAreaLayoutGuide.topAnchor, constant: 12),
            brand.leadingAnchor.constraint(equalTo: base.leadingAnchor, constant: 20),
            brand.trailingAnchor.constraint(equalTo: base.trailingAnchor, constant: -10),
            list.topAnchor.constraint(equalTo: brand.bottomAnchor, constant: 14),
            list.leadingAnchor.constraint(equalTo: base.leadingAnchor, constant: 5),
            list.trailingAnchor.constraint(equalTo: base.trailingAnchor, constant: -5),
            list.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -5),
            footer.leadingAnchor.constraint(equalTo: base.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: base.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: base.bottomAnchor, constant: -12),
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
        if let index = rows.firstIndex(of: section) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        } else {
            table.deselectAll(nil)
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows[row] == nil }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row] != nil }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row] == nil ? 29 : 32 }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let section = rows[row] else {
            return UI.label(
                row == 1 ? "活动" : row == 5 ? "系统" : "回顾", size: 11, weight: .semibold, color: .secondaryLabelColor)
        }
        let cell = NSTableCellView()
        let symbol = UI.icon(section.icon, 15)
        let label = UI.label(section.title, size: 13, weight: .medium)
        cell.textField = label
        cell.imageView = symbol
        let line = UI.row([symbol, label], gap: 8)
        line.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 5),
            line.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            line.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
        ])
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if !selecting, rows.indices.contains(table.selectedRow), let section = rows[table.selectedRow] {
            didChoose?(section)
        }
    }
}
