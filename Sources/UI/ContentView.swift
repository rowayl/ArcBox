import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var state = AppState()

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            pathBar
            Divider()
            mainArea
            Divider()
            statusBar
        }
        .frame(minWidth: 940, minHeight: 600)
        .background(Color(nsColor: .windowBackgroundColor))
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { state.open(url: url) } }
            }
            return true
        }
        .onReceive(NotificationCenter.default.publisher(for: .arcBoxOpenFile)) { note in
            if let url = note.object as? URL { state.open(url: url) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .arcBoxNewArchive)) { _ in
            state.showNewArchive = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .arcBoxPromptOpen)) { _ in
            state.promptOpen()
        }
        .sheet(isPresented: $state.showNewArchive) { NewArchiveWizard(state: state) }
        .sheet(isPresented: $state.showProperties) { PropertiesSheet(items: state.propertiesItems, isPresented: $state.showProperties) }
        .sheet(isPresented: $state.showEngines) { EngineSheet(isPresented: $state.showEngines) }
    }

    // MARK: - 工具栏

    private var toolbar: some View {
        HStack(spacing: 6) {
            ToolButton("打开", icon: "folder") { state.promptOpen() }
            ToolButton("新建", icon: "plus.square.dashed") { state.showNewArchive = true }
            ToolButton("关闭", icon: "xmark.square") { state.close() }
                .disabled(state.document == nil)

            Divider().frame(height: 20)

            ToolButton("添加", icon: "plus") { state.addFiles() }
                .disabled(state.document == nil || !state.canModify)
            ToolButton("解压到", icon: "arrow.down.doc") {
                let items = state.selectedItems
                state.extract(items.isEmpty ? (state.document?.items(in: state.currentPath) ?? []) : items)
            }
            .disabled(state.document == nil)
            ToolButton("删除", icon: "trash") { state.delete(state.selectedItems) }
                .disabled(state.selectedItems.isEmpty || !state.canModify)
            ToolButton("重命名", icon: "pencil") {
                if let first = state.selectedItems.first { state.rename(first) }
            }
            .disabled(state.selectedItems.count != 1 || !state.canModify)
            ToolButton("属性", icon: "info.circle") { state.showProperties(state.selectedItems) }
                .disabled(state.selectedItems.isEmpty)
            ToolButton("密码", icon: "lock") { state.setPasswordAction() }
                .disabled(state.document == nil || !state.canModify)

            Divider().frame(height: 20)

            ToolButton("测试", icon: "checkmark.shield") { state.testIntegrity() }
                .disabled(state.document == nil)
            ToolButton("刷新", icon: "arrow.clockwise") { state.reload() }
                .disabled(state.document == nil)
            ToolButton("引擎", icon: "gearshape") { state.showEngines = true }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("在包内搜索…", text: $state.filterText)
                    .textFieldStyle(.plain)
                    .frame(width: 180)
                if !state.filterText.isEmpty {
                    Button { state.filterText = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Material.thin, in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Material.bar)
    }

    // MARK: - 路径栏

    private var pathBar: some View {
        HStack(spacing: 4) {
            if let doc = state.document {
                // 压缩包在磁盘上的绝对路径（点击可在访达中显示）
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([doc.url])
                } label: {
                    Image(systemName: "doc.zipper")
                }
                .buttonStyle(.plain)
                .help("在访达中显示该压缩包")

                Text(doc.url.path)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(doc.url.path)

                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)

                // 包内层级导航（以压缩包本身为根）
                Button { state.navigateTo(-1) } label: { Image(systemName: "house") }
                    .buttonStyle(.plain)
                    .help("回到根目录")
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)

                ForEach(Array(state.pathComponents.enumerated()), id: \.offset) { index, comp in
                    Button(comp) { state.navigateTo(index) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.link)
                    if index < state.pathComponents.count - 1 {
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            } else {
                Text("未打开压缩包").font(.caption).foregroundStyle(.tertiary)
            }

            Spacer()

            if let doc = state.document {
                Label(doc.format.displayName, systemImage: "doc.zipper")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if doc.isEncrypted {
                    Label("已加密", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .font(.system(.body))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Material.bar)
    }

    // MARK: - 主区域

    private var mainArea: some View {
        Group {
            if let doc = state.document {
                EntryTable(
                    items: state.displayItems,
                    selection: $state.selection,
                    menuActions: MenuActions(
                        onOpen: { state.openInDefaultApp($0) },
                        onExtract: { state.extract($0) },
                        onDelete: { state.delete($0) },
                        onRename: { state.rename($0) },
                        onProperties: { state.showProperties($0) },
                        onCopyPath: { state.copyPaths($0) },
                        onAddFiles: { state.addFiles() },
                        onRefresh: { state.reload() }
                    ),
                    dragContext: DragContext(document: doc,
                                             notify: { state.statusText = $0 },
                                             onError: { state.present($0) }),
                    onActivate: { state.enter($0) },
                    onOpenBlank: { state.promptOpen() }
                )
            } else {
                emptyState
            }
        }
        .frame(minHeight: 320)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.zipper")
                .font(.system(size: 62))
                .foregroundStyle(.secondary)
            Text("把压缩包拖到这里")
                .font(.title3).fontWeight(.semibold)
            HStack(spacing: 10) {
                Button("打开压缩包…") { state.promptOpen() }
                    .buttonStyle(.borderedProminent)
                Button("新建压缩包…") { state.showNewArchive = true }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 状态栏

    private var statusBar: some View {
        HStack(spacing: 10) {
            if state.isBusy {
                ProgressView(value: state.progress)
                    .frame(width: 110)
                Button("取消") { state.cancelOperation() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.red)
            }
            Text(state.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if let doc = state.document {
                Text("\(doc.entries.count) 个条目")
                    .font(.caption).foregroundStyle(.secondary)
                Text("原始 \(ByteFormat.string(doc.totalUncompressed))")
                    .font(.caption).foregroundStyle(.secondary)
                Text("压缩后 \(ByteFormat.string(doc.totalPacked))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !state.selectedItems.isEmpty {
                Text("已选 \(state.selectedItems.count) 项")
                    .font(.caption).foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Material.bar)
    }
}

// MARK: - 工具栏按钮

struct ToolButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    init(_ title: String, icon: String, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 15))
                Text(title).font(.caption2)
            }
            .frame(width: 54, height: 34)
            .background(Material.thin, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 新建压缩包向导

struct NewArchiveWizard: View {
    @ObservedObject var state: AppState
    @State private var files: [URL] = []
    @State private var format: ArchiveFormat = .zip

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建压缩包").font(.headline)

            HStack {
                Text("格式").frame(width: 52, alignment: .leading)
                ForEach(ArchiveFormat.allCases.filter { $0.supportsWriting }) { f in
                    Button {
                        if f.supportsWriting { format = f }
                    } label: {
                        Label(f.displayName, systemImage: f == format ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(f.supportsWriting ? (f == format ? Color.accentColor : .primary) : .secondary)
                    .help(f.readOnlyReason ?? "")
                }
                Spacer()
            }

            if !format.supportsWriting || !engineReady {
                Text(engineHint)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("内容").frame(width: 52, alignment: .leading)
                Button("添加文件…") {
                    let picked = Dialogs.pickFiles(message: "选择要打包的文件或文件夹")
                    for p in picked where !files.contains(p) { files.append(p) }
                }
                Button("清空") { files.removeAll() }
                    .disabled(files.isEmpty)
                Spacer()
            }

            List {
                ForEach(files, id: \.self) { url in
                    HStack {
                        Image(systemName: url.hasDirectoryPath ? "folder" : "doc")
                        Text(url.lastPathComponent)
                        Spacer()
                        Text(url.deletingLastPathComponent().path)
                            .font(.caption2).foregroundStyle(.tertiary)
                        Button { files.removeAll { $0 == url } } label: {
                            Image(systemName: "minus.circle").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(minHeight: 160)
            .overlay {
                if files.isEmpty {
                    Text("尚未选择文件").foregroundStyle(.secondary)
                }
            }

            HStack {
                Text("共 \(files.count) 项").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { state.showNewArchive = false }
                Button("创建…") { create() }
                    .buttonStyle(.borderedProminent)
                    .disabled(files.isEmpty || !format.supportsWriting || !engineReady)
            }
        }
        .padding(20)
        .frame(width: 620, height: 460)
    }

    private var engineReady: Bool {
        switch format {
        case .zip: return ToolRegistry.capability(for: .zip).isAvailable
        case .sevenZip: return ToolRegistry.capability(for: .sevenZip).isAvailable
        default: return false
        }
    }

    private var engineHint: String {
        if !format.supportsWriting { return format.readOnlyReason ?? "" }
        switch ToolRegistry.capability(for: format) {
        case .available: return ""
        case .missing(let h): return h
        }
    }

    private func create() {
        let base = files.first?.deletingLastPathComponent().lastPathComponent ?? "Archive"
        let defaultName = "\(base).\(format.fileExtension)"
        guard let out = Dialogs.saveArchive(defaultName: defaultName, format: format) else { return }
        state.showNewArchive = false
        state.createArchive(format: format, files: files, outputURL: out)
    }
}

// MARK: - 属性面板

struct PropertiesSheet: View {
    let items: [RowItem]
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(items.count == 1 ? "文件属性" : "多选属性").font(.headline)
            Divider()

            if items.count == 1, let e = items[0].entry {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    row("名称", e.name)
                    row("包内路径", e.path)
                    row("类型", e.isDirectory ? "文件夹" : "文件")
                    row("大小", ByteFormat.string(e.size))
                    row("压缩后", ByteFormat.string(e.packedSize))
                    row("压缩率", String(format: "%.1f%%", e.compressionRatio * 100))
                    row("算法", e.method)
                    row("CRC32", e.crc == 0 ? "-" : String(format: "%08X", e.crc))
                    row("修改时间", DateFormat.string(e.modified))
                    row("加密", e.encrypted ? "是（需要密码）" : "否")
                    row("属性", e.attributes)
                }
            } else {
                let total = items.compactMap { $0.entry?.size }.reduce(0, +)
                let packed = items.compactMap { $0.entry?.packedSize }.reduce(0, +)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    row("选中项", "\(items.count)")
                    row("合计大小", ByteFormat.string(total))
                    row("压缩后", ByteFormat.string(packed))
                    row("名称", items.prefix(8).map { $0.name }.joined(separator: "、"))
                }
            }

            Spacer()
            HStack {
                Spacer()
                Button("关闭") { isPresented = false }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 460, height: 400)
    }

    @ViewBuilder
    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
            Text(v).textSelection(.enabled)
        }
    }
}

// MARK: - 引擎与格式

struct EngineSheet: View {
    @Binding var isPresented: Bool
    @State private var tick = 0

    /// 引擎及其负责的格式（按工具聚合）
    private let engines: [(ToolRegistry.ExternalEngine, [ArchiveFormat])] = [
        (.zip, [.zip]),
        (.sevenZip, [.sevenZip, .rar, .tar, .tarGz, .tarBz2, .tarXz, .tarZstd, .gzip, .bzip2, .xz, .zstd, .iso])
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("引擎与格式").font(.headline)
            Text("ZIP 由程序内置解析；其余格式由外部引擎提供，缺少时对应格式只能浏览、无法解压。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(engines, id: \.0) { engine, formats in
                        engineBlock(engine: engine, formats: formats)
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 300)

            HStack {
                Spacer()
                Button("重新检测") { tick += 1 }
                Button("关闭") { isPresented = false }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 580, height: 460)
    }

    @ViewBuilder
    private func engineBlock(engine: ToolRegistry.ExternalEngine, formats: [ArchiveFormat]) -> some View {
        let path = engine.path
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: path != nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(path != nil ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(engine.displayName + (path != nil ? "（可用）" : "（未安装）"))
                        .fontWeight(.medium)
                    if let p = path {
                        Text(p).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    } else {
                        Text("安装命令：\(engine.installCommand)")
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                Spacer()
                HStack(spacing: 6) {
                    Button("复制安装命令") { copy(engine.installCommand) }
                    if path != nil {
                        Button("在访达中显示") { reveal(path!) }
                        Button("复制卸载命令") { copy(engine.uninstallCommand) }
                    }
                }
                .font(.caption)
            }
            if !formats.isEmpty {
                let names = formats.map { "\($0.displayName)\($0.supportsWriting ? "（读写）" : "（只读）")" }.joined(separator: "、")
                Text("负责格式：\(names)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .id(tick)
        Divider()
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
    private func reveal(_ p: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
    }
}
