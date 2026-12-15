import Foundation

/// 归档操作门面：屏蔽 ZIP 原生实现与 7z/RAR 外部引擎的差异
enum ArchiveService {

    // MARK: - 打开

    static func open(url: URL, password: String? = nil) throws -> ArchiveDocument {
        let format = try FormatDetector.detect(url: url)
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date

        let entries: [ArchiveEntry]
        switch format {
        case .zip:
            entries = try ZipCatalog.parse(url: url)
        case .sevenZip:
            entries = try SevenZipEngine.list(archiveURL: url, password: password)
        case .rar:
            entries = try RarEngine.list(archiveURL: url)
        default:
            entries = try GenericEngine.list(archiveURL: url)
        }

        let doc = ArchiveDocument(url: url, format: format, entries: entries, fileSize: size)
        doc.modified = modified
        doc.password = password
        return doc
    }

    // MARK: - 展开选中项（目录 → 其下所有条目）

    static func expand(_ items: [RowItem], in doc: ArchiveDocument) -> [ArchiveEntry] {
        var result: [ArchiveEntry] = []
        for item in items {
            if item.isDirectory {
                let prefix = item.path + "/"
                result.append(contentsOf: doc.entries.filter { $0.path.hasPrefix(prefix) })
            } else if let e = item.entry {
                result.append(e)
            }
        }
        return result
    }

    // MARK: - 解压

    static func extract(doc: ArchiveDocument,
                        entries: [ArchiveEntry],
                        to dest: URL,
                        password: String? = nil,
                        shouldCancel: () -> Bool = { false },
                        onProgress: (Double, String) -> Void = { _, _ in }) throws -> [URL] {
        guard !entries.isEmpty else { return [] }
        if entries.contains(where: { $0.encrypted }) && ((password ?? doc.password)?.isEmpty ?? true) {
            throw ArcError.passwordRequired
        }
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        switch doc.format {
        case .zip:
            return try ZipExtractor.extract(archiveURL: doc.url,
                                            entries: entries,
                                            to: dest,
                                            password: password ?? doc.password,
                                            shouldCancel: shouldCancel,
                                            onProgress: { p in
                                                onProgress(Double(p.completed) / Double(max(p.total, 1)), p.currentName)
                                            })
        case .sevenZip:
            try SevenZipEngine.extract(archiveURL: doc.url, entries: entries, to: dest, password: password ?? doc.password)
            return entries.map { dest.appendingPathComponent($0.path) }
        case .rar:
            try RarEngine.extract(archiveURL: doc.url, entries: entries, to: dest, password: password ?? doc.password)
            return entries.map { dest.appendingPathComponent($0.path) }
        default:
            try GenericEngine.extract(archiveURL: doc.url, entries: entries, to: dest, password: password ?? doc.password)
            return entries.map { dest.appendingPathComponent($0.path) }
        }
    }

    // MARK: - 新增文件到归档

    static func add(doc: ArchiveDocument, fileURLs: [URL], targetFolder: String) throws {
        guard doc.format.supportsWriting else { throw ArcError.notWritable(doc.format) }
        guard !fileURLs.isEmpty else { return }

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("ArcBox_add_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: workDir) }

        // 在临时目录中按归档内目标层级摆放文件
        var relatives: [String] = []
        for file in fileURLs {
            let name = file.lastPathComponent
            let rel = targetFolder.isEmpty ? name : targetFolder + "/" + name
            let dest = workDir.appendingPathComponent(rel)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: file, to: dest)
            relatives.append(rel)
        }

        switch doc.format {
        case .zip:
            guard let zip = ToolRegistry.zipTool() else { throw ArcError.engineMissing(.zip, hint: ToolRegistry.capability(for: .zip).hint) }
            var args = ["-u", "-r", "-q", "-X", doc.url.path]
            args += relatives
            let (output, status) = try ZipExtractor.runTool(zip, args, cwd: workDir)
            if status != 0 { throw ArcError.operationFailed("添加", detail: output.isEmpty ? "zip 返回码 \(status)" : output) }

        case .sevenZip:
            try SevenZipEngine.add(archiveURL: doc.url, files: fileURLs)

        case .rar:
            throw ArcError.notWritable(.rar)
        default:
            throw ArcError.notWritable(doc.format)
        }
    }

    // MARK: - 删除

    static func delete(doc: ArchiveDocument, entries: [ArchiveEntry]) throws {
        guard doc.format.supportsWriting else { throw ArcError.notWritable(doc.format) }
        guard !entries.isEmpty else { return }

        switch doc.format {
        case .zip:
            guard let zip = ToolRegistry.zipTool() else { throw ArcError.engineMissing(.zip, hint: ToolRegistry.capability(for: .zip).hint) }
            for e in entries {
                let target = e.isDirectory ? e.path + "/*" : e.path
                let (output, status) = try ZipExtractor.runTool(zip, ["-d", "-q", doc.url.path, target])
                if status != 0 {
                    // 目录模式匹配失败时尝试精确路径
                    let (out2, st2) = try ZipExtractor.runTool(zip, ["-d", "-q", doc.url.path, e.path])
                    if st2 != 0 {
                        throw ArcError.operationFailed("删除", detail: (output + out2).isEmpty ? "zip 返回码 \(status)" : output + out2)
                    }
                }
            }
        case .sevenZip:
            try SevenZipEngine.delete(archiveURL: doc.url, paths: entries.map { $0.path })
        case .rar:
            throw ArcError.notWritable(.rar)
        default:
            throw ArcError.notWritable(doc.format)
        }
    }

    // MARK: - 重命名

    static func rename(doc: ArchiveDocument, entry: ArchiveEntry, to newName: String) throws {
        guard doc.format.supportsWriting else { throw ArcError.notWritable(doc.format) }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != entry.name else { return }
        guard !trimmed.contains("/") else {
            throw ArcError.operationFailed("重命名", detail: "新名称不能包含路径分隔符 “/”。")
        }

        let oldPath = entry.path
        let parent = entry.parentPath
        let newPath = parent.isEmpty ? trimmed : parent + "/" + trimmed

        if doc.format == .sevenZip {
            try SevenZipEngine.rename(archiveURL: doc.url, from: oldPath, to: newPath)
            return
        }

        // ZIP：提取 → 以新名回写 → 删除旧条目
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("ArcBox_rn_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: workDir) }
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)

        let affected = entry.isDirectory
            ? doc.entries.filter { $0.path == oldPath || $0.path.hasPrefix(oldPath + "/") }
            : [entry]
        guard !affected.isEmpty else { throw ArcError.operationFailed("重命名", detail: "在归档中找不到该条目。") }

        let stage = workDir.appendingPathComponent("stage", isDirectory: true)
        _ = try ZipExtractor.extract(archiveURL: doc.url, entries: affected, to: stage, password: doc.password)

        let src = stage.appendingPathComponent(oldPath)
        let dst = stage.appendingPathComponent(newPath)
        guard fm.fileExists(atPath: src.path) else {
            throw ArcError.operationFailed("重命名", detail: "提取暂存失败，无法定位 \(oldPath)。")
        }
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: src, to: dst)

        guard let zip = ToolRegistry.zipTool() else { throw ArcError.engineMissing(.zip, hint: ToolRegistry.capability(for: .zip).hint) }
        let addArgs = ["-u", "-r", "-q", doc.url.path, newPath]
        let (addOut, addStatus) = try ZipExtractor.runTool(zip, addArgs, cwd: stage)
        guard addStatus == 0 else { throw ArcError.operationFailed("重命名", detail: addOut) }

        for e in affected.sorted(by: { $0.path.count > $1.path.count }) {
            let target = e.isDirectory ? e.path + "/*" : e.path
            _ = try ZipExtractor.runTool(zip, ["-d", "-q", doc.url.path, target])
        }
    }

    // MARK: - 新建归档

    static func create(format: ArchiveFormat, files: [URL], outputURL: URL) throws {
        guard format.supportsWriting else { throw ArcError.notWritable(format) }
        guard !files.isEmpty else { throw ArcError.operationFailed("新建", detail: "请先选择至少一个文件或文件夹。") }

        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) { try fm.removeItem(at: outputURL) }

        // 暂存：把待打包项（保留符号链接与 .app/.framework 等包结构）摆放到统一临时目录。
        // 这样做有两个好处：
        //  1) 避免从不同目录多选文件时「公共祖先」退化成根目录、相对路径失效；
        //  2) 让 .app 这类 macOS 包结构稳定可压，且单个不可读文件不会导致整体失败。
        let stage = fm.temporaryDirectory.appendingPathComponent("ArcBox_create_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stage) }
        let tops = try stageForArchive(files, into: stage)

        switch format {
        case .zip:
            guard let zip = ToolRegistry.zipTool() else { throw ArcError.engineMissing(.zip, hint: ToolRegistry.capability(for: .zip).hint) }
            // -X：不写入扩展属性 / 资源派生文件（._ 与 xattr），避免 macOS 包（.app/.framework）
            //      因无法读取 xattr/ACL 而报错；对普通文件无影响。
            var args = ["-r", "-q", "-X", outputURL.path]
            args += tops
            let (output, status) = try ZipExtractor.runTool(zip, args, cwd: stage)
            if status != 0 { throw ArcError.operationFailed("新建 ZIP", detail: output.isEmpty ? "zip 返回码 \(status)" : output) }

        case .sevenZip:
            let abs = tops.map { stage.appendingPathComponent($0).path }
            try SevenZipEngine.create(outputURL: outputURL, files: abs.map { URL(fileURLWithPath: $0) })

        case .rar:
            throw ArcError.notWritable(.rar)
        default:
            throw ArcError.notWritable(format)
        }
    }

    /// 将 files 复制到 stage 目录，顶层名称保持原名；返回顶层名称数组。
    /// 用 `cp -R` 以保留符号链接与包结构（.app/.framework）。单个文件不可读时跳过并收集首个错误。
    private static func stageForArchive(_ files: [URL], into stage: URL) throws -> [String] {
        let fm = FileManager.default
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        var tops: [String] = []
        var firstError: String?
        for f in files {
            let name = f.lastPathComponent
            let dest = stage.appendingPathComponent(name)
            if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
            let (_, status) = try ZipExtractor.runTool("/bin/cp", ["-R", f.path, dest.path])
            if status == 0 {
                tops.append(name)
            } else if firstError == nil {
                firstError = "无法读取：\(f.lastPathComponent)"
            }
        }
        guard !tops.isEmpty else {
            throw ArcError.operationFailed("新建", detail: firstError ?? "所选文件均无法读取。")
        }
        return tops
    }

    // MARK: - 完整性测试

    /// 返回损坏条目路径列表
    static func test(doc: ArchiveDocument,
                     shouldCancel: () -> Bool = { false },
                     onProgress: (Double, String) -> Void = { _, _ in }) throws -> [String] {
        switch doc.format {
        case .zip:
            return try ZipExtractor.test(archiveURL: doc.url, entries: doc.entries, shouldCancel: shouldCancel) { p in
                onProgress(Double(p.completed) / Double(max(p.total, 1)), p.currentName)
            }
        case .sevenZip:
            _ = try SevenZipEngine.test(archiveURL: doc.url)
            return []
        case .rar:
            _ = try RarEngine.test(archiveURL: doc.url)
            return []
        default:
            _ = try GenericEngine.test(archiveURL: doc.url)
            return []
        }
    }

    // MARK: - 设置 / 移除密码（重新打包整个归档）

    /// 用新密码重写整个归档：newPassword 为 nil 或空表示移除加密。
    static func setPassword(doc: ArchiveDocument, currentPassword: String?, newPassword: String?) throws {
        guard doc.format.supportsWriting else { throw ArcError.notWritable(doc.format) }
        let fm = FileManager.default
        guard !doc.entries.isEmpty else { throw ArcError.operationFailed("设置密码", detail: "归档为空，无法操作。") }

        // 1) 用旧密码把全部条目解压到暂存目录
        let stage = fm.temporaryDirectory.appendingPathComponent("ArcBox_enc_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stage) }
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        _ = try ArchiveService.extract(doc: doc, entries: doc.entries, to: stage, password: currentPassword)

        // 2) 收集顶层根（目录或文件），作为压缩根
        let roots = Set(doc.entries.map { ($0.path as NSString).pathComponents.first ?? $0.path })

        // 3) 以新密码重建到临时输出
        let tmpOut = fm.temporaryDirectory
            .appendingPathComponent("ArcBox_rebuilt_\(UUID().uuidString)")
            .appendingPathExtension(doc.format.fileExtension)
        defer { try? fm.removeItem(at: tmpOut) }

        switch doc.format {
        case .zip:
            guard let zip = ToolRegistry.zipTool() else { throw ArcError.engineMissing(.zip, hint: ToolRegistry.capability(for: .zip).hint) }
            var args: [String] = []
            if let pw = newPassword, !pw.isEmpty { args += ["-P", pw] }
            args += ["-r", "-q", "-X", tmpOut.path]
            args += roots.map { $0 }
            let (output, status) = try ZipExtractor.runTool(zip, args, cwd: stage)
            if status != 0 { throw ArcError.operationFailed("设置密码", detail: output.isEmpty ? "zip 返回码 \(status)" : output) }

        case .sevenZip:
            guard let seven = ToolRegistry.sevenZipTool() else { throw ArcError.engineMissing(.sevenZip, hint: ToolRegistry.capability(for: .sevenZip).hint) }
            var args = ["a", "-y", tmpOut.path]
            if let pw = newPassword, !pw.isEmpty { args += ["-p\(pw)", "-mhe=on"] }
            args += roots.map { $0 }
            let (output, status) = try ZipExtractor.runTool(seven, args, cwd: stage)
            if status != 0 { throw ArcError.operationFailed("设置密码", detail: output.isEmpty ? "7z 返回码 \(status)" : output) }

        default:
            throw ArcError.notWritable(doc.format)
        }

        // 4) 原子替换原文件
        try fm.removeItem(at: doc.url)
        try fm.moveItem(at: tmpOut, to: doc.url)
    }
}
