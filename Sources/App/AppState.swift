import SwiftUI
import AppKit

/// 应用主状态：持有归档文档、浏览路径、选择与所有操作
final class AppState: ObservableObject {

    @Published var document: ArchiveDocument?
    @Published var currentPath: String = ""
    @Published var selection: Set<String> = []
    @Published var statusText: String = "就绪"
    @Published var isBusy: Bool = false
    @Published var progress: Double = 0
    @Published var progressLabel: String = ""
    @Published var filterText: String = ""
    @Published var showNewArchive = false
    @Published var showProperties = false
    @Published var showEngines = false
    @Published var propertiesItems: [RowItem] = []
    @Published var lastOpenedFolder: URL?

    private var cancelFlag = false
    private var reloadScheduled = false

    // MARK: - 派生数据

    var displayItems: [RowItem] {
        guard let doc = document else { return [] }
        if !filterText.isEmpty { return doc.search(filterText) }
        var rows: [RowItem] = []
        if !currentPath.isEmpty {
            let parent = (currentPath as NSString).deletingLastPathComponent
            rows.append(.up(parent == "." ? "" : parent))
        }
        rows.append(contentsOf: doc.items(in: currentPath))
        return rows
    }

    var selectedItems: [RowItem] {
        let ids = selection
        return displayItems.filter { ids.contains($0.id) && !$0.isUp }
    }

    var pathComponents: [String] {
        currentPath.isEmpty ? [] : currentPath.split(separator: "/").map(String.init)
    }

    var canModify: Bool {
        guard let f = document?.format else { return false }
        return f.supportsWriting
    }

    // MARK: - 打开 / 关闭

    func open(url: URL) {
        isBusy = true
        statusText = "正在读取归档结构…"
        progress = 0
        let target = url
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let doc = try self.openWithPassword(target)
                DispatchQueue.main.async {
                    self.document = doc
                    self.currentPath = ""
                    self.selection = []
                    self.filterText = ""
                    self.isBusy = false
                    let enc = doc.isEncrypted ? "（加密）" : ""
                    self.statusText = "已打开 \(doc.url.lastPathComponent) · \(doc.format.displayName) · \(doc.entries.count) 个条目\(enc)"
                    if doc.isEncrypted {
                        Dialogs.message(title: "压缩包已加密",
                                        text: "「\(doc.url.lastPathComponent)」中的部分或全部条目被加密。\n解压这些条目时会要求输入密码，也可点击工具栏「密码」提前设置。")
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.statusText = "打开失败"
                    self.present(error)
                }
            }
        }
    }

    /// 打开归档；若头部加密（7z），循环提示密码后重试
    private func openWithPassword(_ url: URL, preset: String? = nil) throws -> ArchiveDocument {
        var password: String? = preset
        for attempt in 0..<3 {
            do {
                let doc = try ArchiveService.open(url: url, password: password)
                doc.password = password
                return doc
            } catch {
                guard let arc = error as? ArcError, arc == .passwordRequired else { throw error }
                var input: String?
                DispatchQueue.main.sync {
                    input = Dialogs.password(reason: "「\(url.lastPathComponent)」头部已加密，请输入密码以查看内容。",
                                             previousFailed: attempt > 0)
                }
                guard let value = input else { throw ArcError.cancelled }
                password = value
            }
        }
        throw ArcError.wrongPassword
    }

    func close() {
        document = nil
        currentPath = ""
        selection = []
        filterText = ""
        statusText = "就绪"
    }

    func promptOpen() {
        if let url = Dialogs.openArchive() { open(url: url) }
    }

    func reload() {
        guard let url = document?.url else { return }
        let keepPath = currentPath
        let existingPassword = document?.password
        isBusy = true
        statusText = "正在刷新…"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let doc = try self.openWithPassword(url, preset: existingPassword)
                DispatchQueue.main.async {
                    self.document = doc
                    // 刷新后若原路径已不存在则回到根目录
                    if !keepPath.isEmpty && doc.items(in: keepPath).isEmpty && doc.entries.allSatisfy({ !$0.path.hasPrefix(keepPath + "/") }) {
                        self.currentPath = ""
                    }
                    self.selection = []
                    self.isBusy = false
                    self.statusText = "已刷新 · \(doc.entries.count) 个条目"
                }
            } catch {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.present(error)
                }
            }
        }
    }

    // MARK: - 导航

    func enter(_ item: RowItem) {
        if item.isUp {
            goUp()
        } else if item.isDirectory {
            currentPath = item.path
            selection = []
        } else {
            openInDefaultApp([item])
        }
    }

    func goUp() {
        let parent = (currentPath as NSString).deletingLastPathComponent
        currentPath = parent == "." ? "" : parent
        selection = []
    }

    func navigateTo(_ index: Int) {
        if index < 0 { currentPath = "" }
        else { currentPath = pathComponents[0...index].joined(separator: "/") }
        selection = []
    }

    // MARK: - 解压

    func extract(_ items: [RowItem]) {
        guard let doc = document, !items.isEmpty else { return }
        guard let dest = Dialogs.pickFolder(message: "选择解压目标目录", prompt: "解压到此处") else { return }

        let entries = ArchiveService.expand(items, in: doc)
        let names = items.map { $0.name }.joined(separator: "、")

        perform("正在解压 \(entries.count) 个条目…") { cancel in
            try self.runWithPassword(doc) { pw in
                _ = try ArchiveService.extract(doc: doc,
                                            entries: entries,
                                            to: dest,
                                            password: pw,
                                            shouldCancel: { cancel() },
                                            onProgress: { value, name in
                                                DispatchQueue.main.async {
                                                    self.progress = value
                                                    self.progressLabel = name
                                                }
                                            })
            }
            DispatchQueue.main.async {
                self.statusText = "已解压 \(entries.count) 个条目到 \(dest.lastPathComponent)"
                if entries.count <= 3 {
                    NSWorkspace.shared.activateFileViewerSelecting([dest])
                }
            }
            _ = names
        }
    }

    func extractAll() {
        guard let doc = document else { return }
        extract(doc.items(in: "").map { RowItem.folder($0.path) } )
    }

    // MARK: - 用默认应用打开（临时释放，不改原包）

    func openInDefaultApp(_ items: [RowItem]) {
        guard let doc = document, !items.isEmpty else { return }
        let entries = ArchiveService.expand(items, in: doc)
        perform("正在释放到临时目录…") { cancel in
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("ArcBox_view_\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            do {
                try self.runWithPassword(doc) { pw in
                    _ = try ArchiveService.extract(doc: doc, entries: entries, to: tmp, password: pw, shouldCancel: { cancel() })
                }
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                throw error
            }
            let targets = entries.prefix(4).map { tmp.appendingPathComponent($0.path) }
            DispatchQueue.main.async {
                for t in targets where FileManager.default.fileExists(atPath: t.path) {
                    NSWorkspace.shared.open(t)
                }
                self.statusText = "已在系统默认应用中打开（临时目录，不影响原包）"
            }
        }
    }

    // MARK: - 添加文件

    func addFiles() {
        guard let doc = document else { return }
        guard doc.format.supportsWriting else { present(ArcError.notWritable(doc.format)); return }
        let files = Dialogs.pickFiles(message: "选择要添加到「\(doc.url.lastPathComponent)」的文件")
        guard !files.isEmpty else { return }

        perform("正在添加 \(files.count) 个文件…") { _ in
            try ArchiveService.add(doc: doc, fileURLs: files, targetFolder: self.currentPath)
            DispatchQueue.main.async {
                self.statusText = "已添加 \(files.count) 个文件"
                self.reload()
            }
        }
    }

    // MARK: - 删除

    func delete(_ items: [RowItem]) {
        guard let doc = document, !items.isEmpty else { return }
        guard doc.format.supportsWriting else { present(ArcError.notWritable(doc.format)); return }

        let ok = Dialogs.confirm(title: "确认删除",
                                 text: "将从归档中永久移除 \(items.count) 项：\n" + items.prefix(6).map { "· " + $0.name }.joined(separator: "\n"),
                                 confirmTitle: "删除")
        guard ok else { return }

        let entries = ArchiveService.expand(items, in: doc)
        perform("正在从归档中移除…") { _ in
            try ArchiveService.delete(doc: doc, entries: entries)
            DispatchQueue.main.async {
                self.statusText = "已移除 \(items.count) 项"
                self.selection = []
                self.reload()
            }
        }
    }

    // MARK: - 重命名

    func rename(_ item: RowItem) {
        guard let doc = document else { return }
        guard doc.format.supportsWriting else { present(ArcError.notWritable(doc.format)); return }
        var base = item.entry
        if base == nil, item.isDirectory {
            base = doc.entries.first { $0.path == item.path }
        }
        guard let entry = base else {
            Dialogs.message(title: "无法重命名", text: "该目录由路径推导生成，归档中没有对应条目。", style: .warning)
            return
        }
        guard let newName = Dialogs.rename(current: item.name) else { return }

        perform("正在重命名…") { _ in
            try ArchiveService.rename(doc: doc, entry: entry, to: newName)
            DispatchQueue.main.async {
                self.statusText = "已重命名为 \(newName)"
                self.reload()
            }
        }
    }

    // MARK: - 属性

    func showProperties(_ items: [RowItem]) {
        propertiesItems = items
        showProperties = true
    }

    func copyPaths(_ items: [RowItem]) {
        let text = items.map { $0.path }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusText = "已复制 \(items.count) 条包内路径"
    }

    // MARK: - 新建压缩包

    func createArchive(format: ArchiveFormat, files: [URL], outputURL: URL) {
        perform("正在创建 \(format.displayName) 压缩包…") { _ in
            try ArchiveService.create(format: format, files: files, outputURL: outputURL)
            DispatchQueue.main.async {
                self.statusText = "已创建 \(outputURL.lastPathComponent)"
                self.open(url: outputURL)
            }
        }
    }

    // MARK: - 完整性测试

    func testIntegrity() {
        guard let doc = document else { return }
        perform("正在校验数据完整性…") { cancel in
            let damaged = try ArchiveService.test(doc: doc, shouldCancel: { cancel() }) { value, name in
                DispatchQueue.main.async {
                    self.progress = value
                    self.progressLabel = name
                }
            }
            DispatchQueue.main.async {
                if damaged.isEmpty {
                    self.statusText = "完整性校验通过"
                    Dialogs.message(title: "校验通过", text: "全部条目 CRC 校验一致，压缩包完好。")
                } else {
                    self.statusText = "发现 \(damaged.count) 个损坏条目"
                    Dialogs.detail(title: "压缩包存在损坏数据",
                                   subtitle: "以下 \(damaged.count) 个条目校验失败，可能无法正常解压：",
                                   detail: damaged.joined(separator: "\n"))
                }
            }
        }
    }

    func cancelOperation() {
        cancelFlag = true
        statusText = "正在取消…"
    }

    // MARK: - 设置 / 移除密码

    func setPasswordAction() {
        guard let doc = document else { return }
        guard doc.format.supportsWriting else { present(ArcError.notWritable(doc.format)); return }
        guard let result = Dialogs.setPassword(current: doc.password) else { return }
        let newPw = result.newPassword.isEmpty ? nil : result.newPassword
        let action = newPw == nil ? "移除密码" : "设置密码"
        perform("正在重新打包并\(action)…") { _ in
            try ArchiveService.setPassword(doc: doc, currentPassword: result.current, newPassword: newPw)
            doc.password = newPw
            DispatchQueue.main.async {
                self.statusText = newPw == nil ? "已移除密码" : "已设置密码"
                self.reload()
            }
        }
    }

    // MARK: - 通用执行器

    private func perform(_ label: String, _ work: @escaping (() -> Bool) throws -> Void) {
        isBusy = true
        progress = 0
        statusText = label
        cancelFlag = false
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try work({ self.cancelFlag })
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.progress = 1
                    self.progressLabel = ""
                }
            } catch {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.progress = 0
                    self.progressLabel = ""
                    self.statusText = "操作未完成"
                    self.present(error)
                }
            }
        }
    }

    /// 需要密码时自动弹出原生输入框并重试（最多 3 次）
    private func runWithPassword(_ doc: ArchiveDocument, _ op: (String?) throws -> Void) throws {
        var pw = doc.password
        for attempt in 0..<3 {
            do {
                try op(pw)
                doc.password = pw
                return
            } catch {
                guard let arc = error as? ArcError else { throw error }
                switch arc {
                case .passwordRequired, .wrongPassword:
                    var input: String?
                    DispatchQueue.main.sync {
                        input = Dialogs.password(reason: "「\(doc.url.lastPathComponent)」已加密，请输入解压密码。",
                                                 previousFailed: attempt > 0)
                    }
                    guard let value = input else { throw ArcError.cancelled }
                    pw = value
                default:
                    throw error
                }
            }
        }
        throw ArcError.wrongPassword
    }

    // MARK: - 错误呈现

    func present(_ error: Error) {
        guard let arc = error as? ArcError else {
            Dialogs.showError(error)
            return
        }
        switch arc {
        case .unsupportedFormat(let name, let detail):
            Dialogs.detail(title: "暂不支持的格式", subtitle: "无法打开「\(name)」。", detail: detail)
        case .engineMissing(let format, let hint):
            Dialogs.detail(title: "缺少 \(format.displayName) 引擎", subtitle: hint, detail: hint)
        case .corrupted(let name, let detail):
            Dialogs.detail(title: "压缩包已损坏", subtitle: "「\(name)」的结构或数据不完整。", detail: detail)
        case .notWritable(let format):
            Dialogs.message(title: "只读格式", text: format.readOnlyReason ?? "该格式不支持修改。", style: .warning)
        case .cancelled:
            statusText = "操作已取消"
        case .wrongPassword:
            Dialogs.message(title: "密码错误", text: "连续多次输入错误，已停止。可重新选择条目再试一次。", style: .warning)
        default:
            Dialogs.showError(error)
        }
        statusText = arc.errorDescription ?? "操作未完成"
    }
}
