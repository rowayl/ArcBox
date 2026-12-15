import Foundation

// MARK: - 外部引擎探测

enum ToolRegistry {

    static var searchDirectories: [String] {
        var dirs = ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/usr/local/bin", "/opt/homebrew/bin", "/opt/local/bin"]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            dirs.append(contentsOf: path.split(separator: ":").map(String.init))
        }
        return dirs
    }

    /// 在常见目录中查找可执行工具（不依赖 shell，避免 PATH 不一致）
    static func find(_ names: [String]) -> String? {
        let fm = FileManager.default
        for dir in searchDirectories {
            for name in names {
                let p = (dir as NSString).appendingPathComponent(name)
                if fm.isExecutableFile(atPath: p) { return p }
            }
        }
        return nil
    }

    static func zipTool() -> String? { find(["zip"]) }
    static func unzipTool() -> String? { find(["unzip", "bsdtar"]) }
    static func sevenZipTool() -> String? { find(["7zz", "7z", "7za"]) }
    static func unrarTool() -> String? { find(["unrar", "rar"]) }
    static func bsdtarTool() -> String? { find(["bsdtar", "tar"]) }

    // MARK: - 外部引擎（按工具聚合，用于能力展示与配置）

    enum ExternalEngine: Hashable {
        case zip
        case sevenZip
        case bsdtar

        var displayName: String {
            switch self {
            case .zip: return "zip / unzip（系统自带）"
            case .sevenZip: return "7-Zip"
            case .bsdtar: return "libarchive（bsdtar）"
            }
        }

        var path: String? {
            switch self {
            case .zip: return ToolRegistry.zipTool() ?? ToolRegistry.unzipTool()
            case .sevenZip: return ToolRegistry.sevenZipTool()
            case .bsdtar: return ToolRegistry.bsdtarTool()
            }
        }

        var isAvailable: Bool { path != nil }

        var installCommand: String {
            switch self {
            case .zip: return "（macOS 系统自带，通常无需安装）"
            case .sevenZip: return "brew install sevenzip"
            case .bsdtar: return "brew install libarchive"
            }
        }

        var uninstallCommand: String {
            switch self {
            case .zip: return "（系统组件，不建议卸载）"
            case .sevenZip: return "brew uninstall sevenzip"
            case .bsdtar: return "brew uninstall libarchive"
            }
        }
    }

    enum Capability {
        case available(String)
        case missing(String)

        var isAvailable: Bool {
            if case .available = self { return true }
            return false
        }
    }

    static func capability(for format: ArchiveFormat) -> Capability {
        switch format {
        case .zip:
            if let t = zipTool() { return .available(t) }
            return .missing("系统自带 zip/unzip 未找到，请检查 macOS 安装完整性。")
        case .sevenZip:
            if let t = sevenZipTool() { return .available(t) }
            return .missing("未检测到 7-Zip 引擎。\n\n安装方式（任选其一）：\n• brew install sevenzip\n• brew install p7zip\n\n安装后点击「重新检测引擎」即可生效。")
        default:
            // 其余只读格式：优先 7-Zip，缺省时回退到系统 libarchive（bsdtar）
            if let t = sevenZipTool() { return .available(t) }
            if let t = bsdtarTool() { return .available(t + "（libarchive 兜底）") }
            return .missing("读取 \(format.displayName) 需要 7-Zip 或 libarchive 引擎。\n\n安装方式（任选其一）：\n• brew install sevenzip\n• brew install libarchive\n\n安装后点击「重新检测引擎」即可生效。")
        }
    }
}

// MARK: - 格式识别（魔数优先，扩展名兜底）

enum FormatDetector {

    static func detect(url: URL) throws -> ArchiveFormat {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ArcError.fileNotFound(url.lastPathComponent)
        }
        guard let handle = FileHandle(forReadingAtPath: url.path) else {
            throw ArcError.unreadable(url.lastPathComponent)
        }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 512)) ?? Data()

        // 优先按扩展名判定：复合压缩格式（.tgz/.txz…）的魔数与单流格式相同，必须由扩展名区分
        let name = url.lastPathComponent.lowercased()
        switch true {
        case name.hasSuffix(".tar"): return .tar
        case name.hasSuffix(".tar.gz"), name.hasSuffix(".tgz"): return .tarGz
        case name.hasSuffix(".tar.xz"), name.hasSuffix(".txz"): return .tarXz
        case name.hasSuffix(".tar.bz2"), name.hasSuffix(".tbz2"), name.hasSuffix(".tbz"): return .tarBz2
        case name.hasSuffix(".tar.zst"), name.hasSuffix(".tzst"): return .tarZstd
        case name.hasSuffix(".zip"), name.hasSuffix(".zipx"), name.hasSuffix(".cbz"),
             name.hasSuffix(".apk"), name.hasSuffix(".jar"), name.hasSuffix(".whl"): return .zip
        case name.hasSuffix(".7z"): return .sevenZip
        case name.hasSuffix(".rar"): return .rar
        case name.hasSuffix(".gz"): return .gzip
        case name.hasSuffix(".xz"): return .xz
        case name.hasSuffix(".bz2"): return .bzip2
        case name.hasSuffix(".zst"): return .zstd
        case name.hasSuffix(".iso"): return .iso
        default:
            break
        }

        // 扩展名未命中：再按魔数兜底（无扩展名的文件）
        if let f = detectByMagic(head) { return f }

        throw ArcError.unsupportedFormat(url.lastPathComponent,
            detail: describeUnknown(head, url: url) + "\n\n当前支持：ZIP、7z、RAR、TAR 及 gzip/xz/bz2/zstd/iso 等。")
    }

    private static func detectByMagic(_ d: Data) -> ArchiveFormat? {
        guard d.count >= 8 else { return nil }
        let b = [UInt8](d.prefix(8))
        // ZIP: PK\x03\x04 / PK\x05\x06 / PK\x07\x08
        if b[0] == 0x50 && b[1] == 0x4B && (b[2] == 0x03 || b[2] == 0x05 || b[2] == 0x07) { return .zip }
        // 7z: 37 7A BC AF 27 1C
        if b[0] == 0x37 && b[1] == 0x7A && b[2] == 0xBC && b[3] == 0xAF && b[4] == 0x27 && b[5] == 0x1C { return .sevenZip }
        // RAR: 52 61 72 21 1A 07 00/01
        if b[0] == 0x52 && b[1] == 0x61 && b[2] == 0x72 && b[3] == 0x21 && b[4] == 0x1A && b[5] == 0x07 { return .rar }
        // gzip 单流
        if b[0] == 0x1F && b[1] == 0x8B { return .gzip }
        // xz
        if b[0] == 0xFD && b[1] == 0x37 && b[2] == 0x7A && b[3] == 0x58 && b[4] == 0x5A && b[5] == 0x00 { return .xz }
        // bzip2
        if b[0] == 0x42 && b[1] == 0x5A && b[2] == 0x68 { return .bzip2 }
        // zstd
        if b[0] == 0x28 && b[1] == 0xB5 && b[2] == 0x2F && b[3] == 0xFD { return .zstd }
        // TAR: "ustar" 位于偏移 257
        if d.count >= 263, let s = String(data: d.subdata(in: 257..<263), encoding: .ascii), s.hasPrefix("ustar") { return .tar }
        return nil
    }

    private static func describeUnknown(_ d: Data, url: URL) -> String {
        let b = [UInt8](d.prefix(8))
        let hex = b.map { String(format: "%02X", $0) }.joined(separator: " ")
        var kind = "无法识别的二进制格式（文件头：\(hex)）"
        if b[0] == 0x1F && b[1] == 0x8B {
            kind = "这是 gzip 压缩流（.gz），仅压缩单个文件、不含目录结构"
        } else if b[0] == 0xFD && b[1] == 0x37 {
            kind = "这是 xz 压缩流（.xz）"
        } else if b[0] == 0x42 && b[1] == 0x5A && b[2] == 0x68 {
            kind = "这是 bzip2 压缩流（.bz2）"
        } else if d.count > 262, let s = String(data: d.subdata(in: 257..<262), encoding: .ascii), s == "ustar" {
            kind = "这是 tar 归档（.tar），未压缩的磁带归档格式"
        } else if url.pathExtension.lowercased() == "dmg" {
            kind = "这是 macOS 磁盘映像（.dmg）"
        } else if let text = String(data: d.prefix(64), encoding: .utf8), text.allSatisfy({ $0.isASCII }) {
            kind = "这看起来是纯文本文件，不是归档"
        }
        return kind + "。"
    }
}

// MARK: - 7z / RAR 引擎

enum SevenZipEngine {

    static func list(archiveURL: URL, password: String? = nil) throws -> [ArchiveEntry] {
        guard let tool = ToolRegistry.sevenZipTool() else {
            throw ArcError.engineMissing(.sevenZip, hint: ToolRegistry.capability(for: .sevenZip).hint)
        }
        var args = ["l", "-slt", "-y"]
        if let pw = password, !pw.isEmpty { args.append("-p\(pw)") }
        args.append(archiveURL.path)
        let (output, status) = try ZipExtractor.runTool(tool, args)
        if status != 0 {
            if isPasswordError(output) { throw ArcError.passwordRequired }
            throw ArcError.corrupted(archiveURL.lastPathComponent, detail: output.isEmpty ? "7z 返回码 \(status)" : output)
        }
        return parseSLT(output, archivePath: archiveURL.path, passwordPrompted: isPasswordError(output))
    }

    static func parseSLT(_ text: String, archivePath: String? = nil, passwordPrompted: Bool = false) -> [ArchiveEntry] {
        var entries: [ArchiveEntry] = []
        var index = 0
        var current: [String: String] = [:]

        func flush() {
            guard let path = current["Path"], !path.isEmpty else { current = [:]; return }
            // 7z 归档自身的信息块（含 Type / Physical Size）不是条目，必须跳过。
            // 注意：单流压缩（.xz/.gz…）的条目名称恰为归档名，不能用 path == archivePath 误删。
            let isArchiveHeader = current["Type"] != nil || current["Physical Size"] != nil
            guard !isArchiveHeader else { current = [:]; return }
            let isDir = (current["Folder"] == "+") || (current["Size"] == nil && (current["Attributes"] ?? "").contains("D"))
            let size = UInt64(current["Size"] ?? "") ?? 0
            let packed = UInt64(current["Packed Size"] ?? "") ?? 0
            let crc = UInt32(current["CRC"] ?? "", radix: 16) ?? 0
            let enc = (current["Encrypted"] == "+") || passwordPrompted
            let modified = DateParsers.parse(current["Modified"] ?? "")

            entries.append(ArchiveEntry(
                id: index,
                path: ZipCatalog.normalize(path),
                isDirectory: isDir,
                size: isDir ? 0 : size,
                packedSize: packed,
                crc: crc,
                method: current["Method"] ?? "-",
                methodCode: 0,
                localOffset: 0,
                modified: modified,
                encrypted: enc,
                attributes: current["Attributes"] ?? "-"
            ))
            index += 1
            current = [:]
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let line = rawLine.trimmingCharacters(in: .newlines)
            if line.hasPrefix("----------") { flush(); continue }
            guard let eq = line.range(of: " = ") else { continue }
            let key = String(line[line.startIndex..<eq.lowerBound]).trimmingCharacters(in: .whitespaces)
            let value = String(line[eq.upperBound...])
            if key == "Path" { flush() }
            current[key] = value
        }
        flush()
        return entries
    }

    static func isPasswordError(_ output: String) -> Bool {
        let l = output.lowercased()
        return l.contains("wrong password") || l.contains("enter password") || l.contains("can not open encrypted")
    }

    // MARK: 操作

    static func extract(archiveURL: URL, entries: [ArchiveEntry], to dest: URL, password: String?) throws {
        guard let tool = ToolRegistry.sevenZipTool() else {
            throw ArcError.engineMissing(.sevenZip, hint: ToolRegistry.capability(for: .sevenZip).hint)
        }
        var args = ["x", "-y", "-o\(dest.path)"]
        if let pw = password, !pw.isEmpty { args.append("-p\(pw)") }
        args.append(archiveURL.path)
        args += entries.map { $0.path }
        let (output, status) = try ZipExtractor.runTool(tool, args)
        if status != 0 {
            if isPasswordError(output) { throw ArcError.wrongPassword }
            throw ArcError.operationFailed("解压", detail: output.isEmpty ? "7z 返回码 \(status)" : output)
        }
    }

    static func create(outputURL: URL, files: [URL]) throws {
        guard let tool = ToolRegistry.sevenZipTool() else {
            throw ArcError.engineMissing(.sevenZip, hint: ToolRegistry.capability(for: .sevenZip).hint)
        }
        var args = ["a", "-y", "-t7z", outputURL.path]
        args += files.map { $0.path }
        let (output, status) = try ZipExtractor.runTool(tool, args)
        if status != 0 { throw ArcError.operationFailed("创建 7z", detail: output) }
    }

    static func add(archiveURL: URL, files: [URL]) throws {
        guard let tool = ToolRegistry.sevenZipTool() else {
            throw ArcError.engineMissing(.sevenZip, hint: ToolRegistry.capability(for: .sevenZip).hint)
        }
        var args = ["a", "-y", archiveURL.path]
        args += files.map { $0.lastPathComponent }
        let (output, status) = try ZipExtractor.runTool(tool, args)
        if status != 0 { throw ArcError.operationFailed("添加到归档", detail: output) }
    }

    static func delete(archiveURL: URL, paths: [String]) throws {
        guard let tool = ToolRegistry.sevenZipTool() else {
            throw ArcError.engineMissing(.sevenZip, hint: ToolRegistry.capability(for: .sevenZip).hint)
        }
        var args = ["d", "-y", archiveURL.path]
        args += paths
        let (output, status) = try ZipExtractor.runTool(tool, args)
        if status != 0 { throw ArcError.operationFailed("删除", detail: output) }
    }

    static func rename(archiveURL: URL, from old: String, to new: String) throws {
        guard let tool = ToolRegistry.sevenZipTool() else {
            throw ArcError.engineMissing(.sevenZip, hint: ToolRegistry.capability(for: .sevenZip).hint)
        }
        let (output, status) = try ZipExtractor.runTool(tool, ["rn", "-y", archiveURL.path, old, new])
        if status != 0 { throw ArcError.operationFailed("重命名", detail: output) }
    }

    static func test(archiveURL: URL) throws -> String {
        guard let tool = ToolRegistry.sevenZipTool() else {
            throw ArcError.engineMissing(.sevenZip, hint: ToolRegistry.capability(for: .sevenZip).hint)
        }
        let (output, status) = try ZipExtractor.runTool(tool, ["t", "-y", archiveURL.path])
        if status != 0 { throw ArcError.corrupted(archiveURL.lastPathComponent, detail: output) }
        return output
    }
}

// MARK: - RAR 引擎（只读）

enum RarEngine {

    static func list(archiveURL: URL) throws -> [ArchiveEntry] {
        if ToolRegistry.sevenZipTool() != nil {
            return try SevenZipEngine.list(archiveURL: archiveURL)
        }
        guard let tool = ToolRegistry.unrarTool() else {
            throw ArcError.engineMissing(.rar, hint: ToolRegistry.capability(for: .rar).hint)
        }
        let (output, status) = try ZipExtractor.runTool(tool, ["lt", "-y", archiveURL.path])
        if status != 0 {
            if output.lowercased().contains("password") { throw ArcError.passwordRequired }
            throw ArcError.corrupted(archiveURL.lastPathComponent, detail: output)
        }
        return parseUnrar(output)
    }

    private static func parseUnrar(_ text: String) -> [ArchiveEntry] {
        var entries: [ArchiveEntry] = []
        var index = 0
        let pattern = #"^\s*([-drwxAD.HS]{9,10})\s+(\d+)\s+(\d+)\s+(\d+)%\s+(\d{4}-\d{2}-\d{2})\s+(\d{2}:\d{2})\s+(\S*)\s+(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return entries }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let line = rawLine.trimmingCharacters(in: .newlines)
            guard let m = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let attrsRange = Range(m.range(at: 1), in: line),
                  let sizeRange = Range(m.range(at: 2), in: line),
                  let packedRange = Range(m.range(at: 3), in: line),
                  let dateRange = Range(m.range(at: 5), in: line),
                  let timeRange = Range(m.range(at: 6), in: line),
                  let crcRange = Range(m.range(at: 7), in: line),
                  let nameRange = Range(m.range(at: 8), in: line) else { continue }

            let attrs = String(line[attrsRange])
            let isDir = attrs.hasPrefix("d")
            let name = String(line[nameRange]).trimmingCharacters(in: .whitespaces)
            let crc = UInt32(String(line[crcRange]), radix: 16) ?? 0

            entries.append(ArchiveEntry(
                id: index,
                path: ZipCatalog.normalize(name),
                isDirectory: isDir,
                size: UInt64(line[sizeRange]) ?? 0,
                packedSize: UInt64(line[packedRange]) ?? 0,
                crc: crc,
                method: "RAR",
                methodCode: 0,
                localOffset: 0,
                modified: DateParsers.parse("\(line[dateRange]) \(line[timeRange])"),
                encrypted: false,
                attributes: attrs
            ))
            index += 1
        }
        return entries
    }

    static func extract(archiveURL: URL, entries: [ArchiveEntry], to dest: URL, password: String?) throws {
        if ToolRegistry.sevenZipTool() != nil {
            try SevenZipEngine.extract(archiveURL: archiveURL, entries: entries, to: dest, password: password)
            return
        }
        guard let tool = ToolRegistry.unrarTool() else {
            throw ArcError.engineMissing(.rar, hint: ToolRegistry.capability(for: .rar).hint)
        }
        var args = ["x", "-y"]
        if let pw = password, !pw.isEmpty { args.append("-p\(pw)") }
        args.append(archiveURL.path)
        args += entries.map { $0.path }
        args.append("\(dest.path)/")
        let (output, status) = try ZipExtractor.runTool(tool, args)
        if status != 0 {
            if output.lowercased().contains("password") { throw ArcError.wrongPassword }
            throw ArcError.operationFailed("解压", detail: output)
        }
    }

    static func test(archiveURL: URL) throws -> String {
        if ToolRegistry.sevenZipTool() != nil { return try SevenZipEngine.test(archiveURL: archiveURL) }
        guard let tool = ToolRegistry.unrarTool() else {
            throw ArcError.engineMissing(.rar, hint: ToolRegistry.capability(for: .rar).hint)
        }
        let (output, status) = try ZipExtractor.runTool(tool, ["t", "-y", archiveURL.path])
        if status != 0 { throw ArcError.corrupted(archiveURL.lastPathComponent, detail: output) }
        return output
    }
}

// MARK: - 通用只读引擎（TAR 系列、gzip/xz/bz2/zstd 单流、ISO 等）

/// 用 7-Zip 引擎负责 7z 之外的只读格式浏览与解压；7zz 缺失时回退到系统 bsdtar。
enum GenericEngine {

    static func engineTool() -> String? {
        ToolRegistry.sevenZipTool() ?? ToolRegistry.bsdtarTool()
    }

    /// tar 系列与 gzip/bz2 优先用系统 bsdtar（libarchive 原生递归）；xz/zst 单流本机 bsdtar 读不了，走 7zz
    static func shouldUseBsdtar(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext != "xz" && ext != "zst"
    }

    static func list(archiveURL: URL) throws -> [ArchiveEntry] {
        if shouldUseBsdtar(archiveURL), let bsdtar = ToolRegistry.bsdtarTool() {
            let (output, status) = try ZipExtractor.runTool(bsdtar, ["-tvf", archiveURL.path])
            if status == 0 { return parseBsdtar(output) }
            // bsdtar 解析失败则回落 7zz
        }
        guard let seven = ToolRegistry.sevenZipTool() else {
            throw ArcError.engineMissing(.iso, hint: ToolRegistry.capability(for: .iso).hint)
        }
        let (output, status) = try ZipExtractor.runTool(seven, ["l", "-slt", "-y", archiveURL.path])
        if status != 0 {
            if SevenZipEngine.isPasswordError(output) { throw ArcError.passwordRequired }
            throw ArcError.corrupted(archiveURL.lastPathComponent, detail: output.isEmpty ? "引擎返回码 \(status)" : output)
        }
        return SevenZipEngine.parseSLT(output, archivePath: archiveURL.path)
    }

    /// 解析 `bsdtar -tvf` 输出：权限 链接 所有者 组 大小 日期 时间 名称
    private static func parseBsdtar(_ text: String) -> [ArchiveEntry] {
        var entries: [ArchiveEntry] = []
        var index = 0
        let pattern = #"^(.{10,11})\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\d{4}-\d{2}-\d{2})\s+(\d{2}:\d{2})\s+(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return entries }
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let line = rawLine.trimmingCharacters(in: .newlines)
            guard let m = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let permRange = Range(m.range(at: 1), in: line),
                  let sizeRange = Range(m.range(at: 2), in: line),
                  let dateRange = Range(m.range(at: 3), in: line),
                  let timeRange = Range(m.range(at: 4), in: line),
                  let nameRange = Range(m.range(at: 5), in: line) else { continue }
            let perms = String(line[permRange])
            guard !perms.contains("/") else { continue } // 跳过总览行
            let isDir = perms.hasPrefix("d")
            let name = String(line[nameRange]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            entries.append(ArchiveEntry(
                id: index,
                path: ZipCatalog.normalize(name),
                isDirectory: isDir,
                size: UInt64(line[sizeRange]) ?? 0,
                packedSize: 0,
                crc: 0,
                method: isDir ? "-" : "存储",
                methodCode: 0,
                localOffset: 0,
                modified: DateParsers.parse("\(line[dateRange]) \(line[timeRange])"),
                encrypted: false,
                attributes: perms
            ))
            index += 1
        }
        return entries
    }

    static func extract(archiveURL: URL, entries: [ArchiveEntry], to dest: URL, password: String?) throws {
        // 注：只读格式由 7zz/bsdtar 负责；其归档内成员名常带 "./" 前缀，逐条指定易匹配失败，
        // 故统一整包解压到目标目录（多余文件无害），再按条目路径取回。
        if shouldUseBsdtar(archiveURL), let bsdtar = ToolRegistry.bsdtarTool() {
            let args = ["-xf", archiveURL.path, "-C", dest.path]
            let (_, status) = try ZipExtractor.runTool(bsdtar, args)
            if status == 0 { return }
            // bsdtar 失败回落 7zz
        }
        guard let seven = ToolRegistry.sevenZipTool() else {
            throw ArcError.engineMissing(.iso, hint: ToolRegistry.capability(for: .iso).hint)
        }
        var args = ["x", "-y", "-o\(dest.path)"]
        if let pw = password, !pw.isEmpty { args.append("-p\(pw)") }
        args.append(archiveURL.path)
        let (output, status) = try ZipExtractor.runTool(seven, args)
        if status != 0 {
            if SevenZipEngine.isPasswordError(output) { throw ArcError.wrongPassword }
            throw ArcError.operationFailed("解压", detail: output.isEmpty ? "引擎返回码 \(status)" : output)
        }
    }

    static func test(archiveURL: URL) throws -> String {
        if let seven = ToolRegistry.sevenZipTool() {
            let (output, status) = try ZipExtractor.runTool(seven, ["t", "-y", archiveURL.path])
            if status != 0 { throw ArcError.corrupted(archiveURL.lastPathComponent, detail: output) }
            return output
        }
        throw ArcError.engineMissing(.iso, hint: ToolRegistry.capability(for: .iso).hint)
    }
}

// MARK: - 日期解析

enum DateParsers {
    static func parse(_ s: String) -> Date? {
        let formats = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"]
        for f in formats {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = f
            if let d = df.date(from: s) { return d }
        }
        return nil
    }
}

extension ToolRegistry.Capability {
    var hint: String {
        switch self {
        case .available(let t): return "引擎：\(t)"
        case .missing(let h): return h
        }
    }
}
