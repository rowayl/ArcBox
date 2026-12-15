import Foundation

// MARK: - 归档格式

enum ArchiveFormat: String, CaseIterable, Identifiable {
    case zip
    case sevenZip
    case rar
    case tar
    case tarGz       // .tgz / .tar.gz
    case tarBz2      // .tbz2 / .tar.bz2
    case tarXz       // .txz / .tar.xz
    case tarZstd     // .tzst / .tar.zst
    case gzip        // .gz
    case bzip2       // .bz2
    case xz          // .xz
    case zstd        // .zst
    case iso         // .iso

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .sevenZip: return "7-Zip"
        case .rar: return "RAR"
        case .tar: return "TAR"
        case .tarGz: return "TAR.GZ"
        case .tarBz2: return "TAR.BZ2"
        case .tarXz: return "TAR.XZ"
        case .tarZstd: return "TAR.ZST"
        case .gzip: return "GZIP"
        case .bzip2: return "BZIP2"
        case .xz: return "XZ"
        case .zstd: return "ZSTD"
        case .iso: return "ISO"
        }
    }

    var fileExtension: String {
        switch self {
        case .zip: return "zip"
        case .sevenZip: return "7z"
        case .rar: return "rar"
        case .tar: return "tar"
        case .tarGz: return "tgz"
        case .tarBz2: return "tbz2"
        case .tarXz: return "txz"
        case .tarZstd: return "tzst"
        case .gzip: return "gz"
        case .bzip2: return "bz2"
        case .xz: return "xz"
        case .zstd: return "zst"
        case .iso: return "iso"
        }
    }

    /// ZIP、7z 可写；其余格式只读（仅浏览与解压）
    var supportsWriting: Bool {
        switch self {
        case .zip, .sevenZip: return true
        default: return false
        }
    }

    var readOnlyReason: String? {
        supportsWriting ? nil : "该格式为只读，本程序仅提供浏览与解压。"
    }

    /// 该格式依赖哪个外部引擎（用于能力检测与提示）
    var engine: ToolRegistry.ExternalEngine {
        switch self {
        case .zip: return .zip
        default: return .sevenZip   // 7z 负责 7z 及所有只读格式；bsdtar 作为兜底
        }
    }
}

// MARK: - 归档条目

struct ArchiveEntry: Identifiable, Hashable {
    let id: Int
    var path: String
    var isDirectory: Bool
    var size: UInt64
    var packedSize: UInt64
    var crc: UInt32
    var method: String
    var methodCode: UInt16
    var localOffset: UInt64
    var modified: Date?
    var encrypted: Bool
    var attributes: String

    init(id: Int,
         path: String,
         isDirectory: Bool,
         size: UInt64,
         packedSize: UInt64,
         crc: UInt32 = 0,
         method: String = "",
         methodCode: UInt16 = 0,
         localOffset: UInt64 = 0,
         modified: Date? = nil,
         encrypted: Bool = false,
         attributes: String = "-") {
        self.id = id
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.packedSize = packedSize
        self.crc = crc
        self.method = method
        self.methodCode = methodCode
        self.localOffset = localOffset
        self.modified = modified
        self.encrypted = encrypted
        self.attributes = attributes
    }

    var name: String { (path as NSString).lastPathComponent }

    var parentPath: String {
        let p = (path as NSString).deletingLastPathComponent
        return p == "." ? "" : p
    }

    var compressionRatio: Double {
        guard size > 0, packedSize > 0 else { return 0 }
        return 1.0 - Double(packedSize) / Double(size)
    }
}

// MARK: - 列表行模型（目录为合成项，文件为归档条目）

struct RowItem: Identifiable, Hashable {
    let id: String
    let name: String
    let path: String
    let isDirectory: Bool
    let entry: ArchiveEntry?
    /// 返回上级目录的虚拟行
    let isUp: Bool

    init(id: String, name: String, path: String, isDirectory: Bool, entry: ArchiveEntry?, isUp: Bool = false) {
        self.id = id
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.entry = entry
        self.isUp = isUp
    }

    static func folder(_ path: String) -> RowItem {
        RowItem(id: "d:" + path, name: (path as NSString).lastPathComponent, path: path, isDirectory: true, entry: nil)
    }

    static func file(_ e: ArchiveEntry) -> RowItem {
        RowItem(id: "f:" + String(e.id), name: e.name, path: e.path, isDirectory: false, entry: e)
    }

    static func up(_ path: String) -> RowItem {
        RowItem(id: "up:", name: "..", path: path, isDirectory: true, entry: nil, isUp: true)
    }
}

// MARK: - 已打开的归档文档

final class ArchiveDocument {
    let url: URL
    let format: ArchiveFormat
    var entries: [ArchiveEntry]
    var fileSize: UInt64
    var comment: String
    var password: String?
    var modified: Date?

    init(url: URL, format: ArchiveFormat, entries: [ArchiveEntry], fileSize: UInt64, comment: String = "") {
        self.url = url
        self.format = format
        self.entries = entries
        self.fileSize = fileSize
        self.comment = comment
    }

    var isEncrypted: Bool { entries.contains { $0.encrypted } }

    var totalUncompressed: UInt64 { entries.reduce(0) { $0 + $1.size } }
    var totalPacked: UInt64 { entries.reduce(0) { $0 + $1.packedSize } }

    /// 由全部条目路径推导出的目录集合
    var folderPaths: Set<String> {
        var set: Set<String> = []
        for e in entries {
            let parent = e.isDirectory ? e.path : e.parentPath
            var cur = parent
            while !cur.isEmpty {
                set.insert(cur)
                cur = (cur as NSString).deletingLastPathComponent
                if cur == "." { break }
            }
        }
        return set
    }

    /// 列出某个目录下的子项（WinRAR 风格：逐层浏览，不递归展开）
    func items(in folder: String) -> [RowItem] {
        var dirs: Set<String> = []
        var files: [ArchiveEntry] = []
        let prefix = folder.isEmpty ? "" : folder + "/"

        for e in entries {
            let parent = e.parentPath
            if parent == folder {
                if e.isDirectory {
                    dirs.insert(e.path)
                } else {
                    files.append(e)
                }
            } else if folder.isEmpty || parent.hasPrefix(prefix) {
                // 由深层路径推导出未在条目中显式出现的中间目录
                let rest = String(parent.dropFirst(prefix.count))
                if let first = rest.split(separator: "/").first, !first.isEmpty {
                    dirs.insert(prefix + String(first))
                }
            }
        }

        var rows = dirs.sorted().map { RowItem.folder($0) }
        rows.append(contentsOf: files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { RowItem.file($0) })
        return rows
    }

    /// 全库名称模糊搜索
    func search(_ keyword: String) -> [RowItem] {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        let hits = entries.filter { $0.name.lowercased().contains(q) }
        return hits.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            .map { $0.isDirectory ? RowItem.folder($0.path) : RowItem.file($0) }
    }
}

// MARK: - 错误定义

enum ArcError: LocalizedError, Equatable {
    case fileNotFound(String)
    case unreadable(String)
    case unsupportedFormat(String, detail: String)
    case engineMissing(ArchiveFormat, hint: String)
    case notWritable(ArchiveFormat)
    case corrupted(String, detail: String)
    case passwordRequired
    case wrongPassword
    case operationFailed(String, detail: String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let p): return "文件不存在：\(p)"
        case .unreadable(let p): return "无法读取文件（可能没有权限或已被移动）：\(p)"
        case .unsupportedFormat(let n, _): return "暂不支持的格式：\(n)"
        case .engineMissing(let f, _): return "缺少 \(f.displayName) 解压引擎"
        case .notWritable(let f): return "\(f.displayName) 为只读格式，无法修改"
        case .corrupted(_, _): return "压缩包已损坏"
        case .passwordRequired: return "该压缩包已加密，需要密码"
        case .wrongPassword: return "密码错误"
        case .operationFailed(let op, _): return "\(op)失败"
        case .cancelled: return "操作已取消"
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .unsupportedFormat(_, let d): return d
        case .engineMissing(_, let hint): return hint
        case .notWritable(let f): return f.readOnlyReason
        case .corrupted(_, let detail): return detail
        case .operationFailed(_, let detail): return detail
        case .passwordRequired: return "请输入正确的解压密码后重试。"
        case .wrongPassword: return "请确认密码是否包含大小写或特殊字符。"
        default: return nil
        }
    }
}
