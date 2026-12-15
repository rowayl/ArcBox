import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 右键菜单动作集合

struct MenuActions {
    var onOpen: ([RowItem]) -> Void = { _ in }
    var onExtract: ([RowItem]) -> Void = { _ in }
    var onDelete: ([RowItem]) -> Void = { _ in }
    var onRename: (RowItem) -> Void = { _ in }
    var onProperties: ([RowItem]) -> Void = { _ in }
    var onCopyPath: ([RowItem]) -> Void = { _ in }
    var onAddFiles: () -> Void = { }
    var onRefresh: () -> Void = { }
}

// MARK: - AppKit 表格（原生 NSTableView：支持多列排序、右键菜单、文件承诺拖拽）

/// 具备兜底拖拽能力的表格：若 NSTableView 内建拖拽未触发，则在 mouseDragged 中显式发起会话
final class DragCapableTableView: NSTableView {
    /// 返回 true 表示已由外部接管并发起拖拽会话
    var startDrag: ((NSEvent) -> Bool)?
    private var downEvent: NSEvent?
    private var sessionStarted = false

    override func mouseDown(with event: NSEvent) {
        downEvent = event
        sessionStarted = false
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if sessionStarted { return }
        if let start = startDrag, let down = downEvent, start(down) {
            sessionStarted = true
            return
        }
        super.mouseDragged(with: event)
    }

    func markSessionStarted() { sessionStarted = true }
}

struct EntryTable: NSViewRepresentable {

    var items: [RowItem]
    @Binding var selection: Set<String>
    var menuActions: MenuActions
    var dragContext: DragContext?
    var onActivate: (RowItem) -> Void
    var onOpenBlank: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let tv = DragCapableTableView(frame: .zero)
        tv.startDrag = { event in context.coordinator.manualStartDrag(with: event) }
        tv.dataSource = context.coordinator
        tv.delegate = context.coordinator
        tv.allowsMultipleSelection = true
        tv.allowsColumnSelection = false
        tv.usesAlternatingRowBackgroundColors = true
        tv.rowSizeStyle = .medium
        tv.style = .inset
        tv.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tv.setDraggingSourceOperationMask(.copy, forLocal: false)
        tv.target = context.coordinator
        tv.doubleAction = #selector(Coordinator.doubleClicked(_:))

        for (id, title, width, key) in Self.columns {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = width
            col.minWidth = 60
            if let key {
                col.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
            }
            tv.addTableColumn(col)
        }
        tv.autosaveName = nil

        let menu = NSMenu()
        menu.delegate = context.coordinator
        tv.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)

        context.coordinator.tableView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let tv = scroll.documentView as? NSTableView ?? context.coordinator.tableView
        context.coordinator.items = items
        context.coordinator.menuActions = menuActions
        context.coordinator.dragContext = dragContext
        context.coordinator.onActivate = onActivate
        context.coordinator.onOpenBlank = onOpenBlank
        context.coordinator.tableView = tv
        context.coordinator.applySort()
        tv?.reloadData()
        context.coordinator.syncSelection(selection)
    }

    static let columns: [(String, String, CGFloat, String?)] = [
        ("name", "名称", 300, nil),
        ("size", "大小", 90, nil),
        ("packed", "压缩后", 90, nil),
        ("ratio", "压缩率", 70, nil),
        ("date", "修改时间", 140, nil),
        ("crc", "CRC32", 90, nil),
        ("method", "算法", 90, nil),
        ("attr", "属性", 80, nil)
    ]

    // MARK: - Coordinator

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSDraggingSource {

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? [.copy, .move] : [.copy]
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            session.animatesToStartingPositionsOnCancelOrFail = true
        }

        var items: [RowItem] = []
        var displayed: [RowItem] = []
        var menuActions = MenuActions()
        var dragContext: DragContext?
        var onActivate: (RowItem) -> Void = { _ in }
        var onOpenBlank: () -> Void = { }
        var selection: Binding<Set<String>> = .constant([])
        weak var tableView: NSTableView?

        private var sortKey: String?
        private var ascending = true
        private var isSyncingSelection = false

        convenience init(selection: Binding<Set<String>>) {
            self.init()
            self.selection = selection
        }

        func applySort() {
            guard let key = sortKey else { displayed = items; return }
            displayed = items.sorted { a, b in
                let r: Bool
                switch key {
                case "size": r = (a.entry?.size ?? 0) < (b.entry?.size ?? 0)
                case "packed": r = (a.entry?.packedSize ?? 0) < (b.entry?.packedSize ?? 0)
                case "date": r = (a.entry?.modified ?? .distantPast) < (b.entry?.modified ?? .distantPast)
                default: r = a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
                return ascending ? r : !r
            }
        }

        // MARK: 数据源

        func numberOfRows(in tableView: NSTableView) -> Int { displayed.count }

        func tableView(_ tv: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            sortKey = tv.sortDescriptors.first?.key
            ascending = tv.sortDescriptors.first?.ascending ?? true
            applySort()
            tv.reloadData()
        }

        func tableView(_ tv: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
            guard let col, displayed.indices.contains(row) else { return nil }
            let item = displayed[row]
            let cellId = NSUserInterfaceItemIdentifier(col.identifier.rawValue)
            let cell: NSTableCellView
            if let reused = tv.makeView(withIdentifier: cellId, owner: self) as? NSTableCellView {
                cell = reused
            } else {
                cell = NSTableCellView()
                cell.identifier = cellId
                let iv = NSImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                let tf = NSTextField(labelWithString: "")
                tf.translatesAutoresizingMaskIntoConstraints = false
                tf.isEditable = false
                tf.isBezeled = false
                tf.drawsBackground = false
                tf.lineBreakMode = .byTruncatingMiddle
                tf.font = NSFont.systemFont(ofSize: 13)
                cell.addSubview(iv)
                cell.addSubview(tf)
                cell.imageView = iv
                cell.textField = tf
                NSLayoutConstraint.activate([
                    iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                    iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 18),
                    iv.heightAnchor.constraint(equalToConstant: 18),
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
                    tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                    tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            }

            let isName = col.identifier.rawValue == "name"
            cell.imageView?.isHidden = !isName

            if isName {
                cell.imageView?.image = icon(for: item)
                cell.textField?.stringValue = item.name
                cell.textField?.font = NSFont.systemFont(ofSize: 13, weight: item.isUp ? .medium : .regular)
                cell.textField?.textColor = item.isUp ? .secondaryLabelColor : .labelColor
            } else {
                cell.textField?.stringValue = Self.value(for: col.identifier.rawValue, item: item)
                cell.textField?.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                cell.textField?.textColor = .secondaryLabelColor
                cell.textField?.alignment = (col.identifier.rawValue == "size" || col.identifier.rawValue == "packed" || col.identifier.rawValue == "ratio") ? .right : .left
            }
            return cell
        }

        private static func value(for column: String, item: RowItem) -> String {
            guard let e = item.entry else { return column == "attr" ? (item.isUp ? "" : "D") : "" }
            switch column {
            case "size": return e.isDirectory ? "--" : ByteFormat.string(e.size)
            case "packed": return e.isDirectory ? "--" : ByteFormat.string(e.packedSize)
            case "ratio": return e.isDirectory ? "--" : String(format: "%.0f%%", e.compressionRatio * 100)
            case "date": return DateFormat.string(e.modified)
            case "crc": return e.crc == 0 ? "-" : String(format: "%08X", e.crc)
            case "method": return e.method
            case "attr": return e.attributes
            default: return ""
            }
        }

        private func icon(for item: RowItem) -> NSImage {
            if item.isUp {
                return NSImage(systemSymbolName: "arrow.uturn.up", accessibilityDescription: nil) ?? NSImage()
            }
            if item.isDirectory {
                return NSWorkspace.shared.icon(for: UTType.folder)
            }
            let ext = (item.name as NSString).pathExtension
            if let t = UTType(filenameExtension: ext) {
                return NSWorkspace.shared.icon(for: t)
            }
            if let t = UTType(filenameExtension: ext.isEmpty ? "public.data" : ext) { return NSWorkspace.shared.icon(for: t) }
            return NSWorkspace.shared.icon(for: UTType.data)
        }

        // MARK: 选择

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelection, let tv = tableView else { return }
            let ids = Set(tv.selectedRowIndexes.compactMap { displayed.indices.contains($0) ? displayed[$0].id : nil })
            DispatchQueue.main.async { self.selection.wrappedValue = ids }
        }

        func syncSelection(_ ids: Set<String>) {
            guard let tv = tableView else { return }
            isSyncingSelection = true
            var indexes = IndexSet()
            for (i, item) in displayed.enumerated() where ids.contains(item.id) { indexes.insert(i) }
            tv.selectRowIndexes(indexes, byExtendingSelection: false)
            isSyncingSelection = false
        }

        // MARK: 双击

        @objc func doubleClicked(_ sender: Any?) {
            guard let tv = tableView, tv.clickedRow >= 0, displayed.indices.contains(tv.clickedRow) else {
                onOpenBlank()
                return
            }
            onActivate(displayed[tv.clickedRow])
        }

        // MARK: 拖拽（文件承诺，落点确认后才解压）

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard displayed.indices.contains(row), let ctx = dragContext else { return nil }
            return DragItemFactory.pasteboardWriter(for: displayed[row], context: ctx)
        }

        func tableView(_ tableView: NSTableView,
                       draggingSession session: NSDraggingSession,
                       willBeginAt screenPoint: NSPoint,
                       forRowIndexes rowIndexes: IndexSet) {
            session.draggingFormation = .default
            (tableView as? DragCapableTableView)?.markSessionStarted()
        }

        // MARK: 兜底：显式发起拖拽会话

        func manualStartDrag(with event: NSEvent) -> Bool {
            guard let tv = tableView, let ctx = dragContext else { return false }
            let point = tv.convert(event.locationInWindow, from: nil)
            let row = tv.row(at: point)
            guard row >= 0, displayed.indices.contains(row) else { return false }

            var indexes = tv.selectedRowIndexes
            if !indexes.contains(row) { indexes = IndexSet(integer: row) }
            let targets = indexes.compactMap { displayed.indices.contains($0) ? displayed[$0] : nil }.filter { !$0.isUp }
            guard !targets.isEmpty else { return false }

            var draggingItems: [NSDraggingItem] = []
            var rowIndex = 0
            for target in targets {
                guard let writer = DragItemFactory.pasteboardWriter(for: target, context: ctx) else { continue }
                let item = NSDraggingItem(pasteboardWriter: writer)
                let row = indexes.integerGreaterThan(rowIndex) ?? indexes.first ?? 0
                rowIndex = row
                let rect = tv.rect(ofRow: row)
                if let rep = tv.bitmapImageRepForCachingDisplay(in: rect) {
                    tv.cacheDisplay(in: rect, to: rep)
                    let image = NSImage(size: rect.size)
                    image.addRepresentation(rep)
                    item.setDraggingFrame(rect, contents: image)
                } else {
                    item.draggingFrame = rect
                }
                draggingItems.append(item)
            }
            guard !draggingItems.isEmpty else { return false }

            tv.beginDraggingSession(with: draggingItems, event: event, source: self)
            return true
        }

        // MARK: 右键菜单

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let tv = tableView else { return }
            let clicked = tv.clickedRow

            if clicked < 0 || !displayed.indices.contains(clicked) {
                menu.addItem(withTitle: "添加文件到归档…", action: #selector(doAddFiles), keyEquivalent: "")
                menu.addItem(withTitle: "刷新", action: #selector(doRefresh), keyEquivalent: "")
                menu.items.forEach { $0.target = self }
                return
            }

            var indexes = tv.selectedRowIndexes
            if !indexes.contains(clicked) { indexes = IndexSet(integer: clicked) }
            let targets = indexes.compactMap { displayed.indices.contains($0) ? displayed[$0] : nil }
            let usable = targets.filter { !$0.isUp }
            guard !usable.isEmpty else { return }

            let titleItem = NSMenuItem(title: usable.count == 1 ? usable[0].name : "已选中 \(usable.count) 项", action: nil, keyEquivalent: "")
            titleItem.isEnabled = false
            menu.addItem(titleItem)
            menu.addItem(.separator())

            add(menu, "打开", #selector(doOpen), "")
            add(menu, "解压到…", #selector(doExtract), "")
            menu.addItem(.separator())
            add(menu, "重命名…", #selector(doRename), "")
            add(menu, "删除", #selector(doDelete), "")
            menu.addItem(.separator())
            add(menu, "属性…", #selector(doProperties), "")
            add(menu, "复制包内路径", #selector(doCopyPath), "")
        }

        private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }

        private func currentTargets() -> [RowItem] {
            guard let tv = tableView else { return [] }
            var indexes = tv.selectedRowIndexes
            let clicked = tv.clickedRow
            if clicked >= 0, !indexes.contains(clicked) { indexes = IndexSet(integer: clicked) }
            return indexes.compactMap { displayed.indices.contains($0) ? displayed[$0] : nil }.filter { !$0.isUp }
        }

        @objc func doOpen() { menuActions.onOpen(currentTargets()) }
        @objc func doExtract() { menuActions.onExtract(currentTargets()) }
        @objc func doDelete() { menuActions.onDelete(currentTargets()) }
        @objc func doProperties() { menuActions.onProperties(currentTargets()) }
        @objc func doCopyPath() { menuActions.onCopyPath(currentTargets()) }
        @objc func doAddFiles() { menuActions.onAddFiles() }
        @objc func doRefresh() { menuActions.onRefresh() }
        @objc func doRename() {
            if let first = currentTargets().first { menuActions.onRename(first) }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }
}

// MARK: - 格式化

enum ByteFormat {
    static func string(_ bytes: UInt64) -> String {
        if bytes == 0 { return "0 B" }
        let f = ByteCountFormatter()
        f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        f.countStyle = .file
        return f.string(fromByteCount: Int64(bytes))
    }
}

enum DateFormat {
    static func string(_ d: Date?) -> String {
        guard let d else { return "-" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }
}
