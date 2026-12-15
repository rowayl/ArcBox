import Foundation
import Compression

// MARK: - 小端读取工具

enum LE {
    static func u16(_ d: Data, _ o: Int) -> UInt16 {
        guard o + 2 <= d.count else { return 0 }
        return UInt16(d[o]) | (UInt16(d[o + 1]) << 8)
    }
    static func u32(_ d: Data, _ o: Int) -> UInt32 {
        guard o + 4 <= d.count else { return 0 }
        return UInt32(d[o]) | (UInt32(d[o + 1]) << 8) | (UInt32(d[o + 2]) << 16) | (UInt32(d[o + 3]) << 24)
    }
    static func u64(_ d: Data, _ o: Int) -> UInt64 {
        guard o + 8 <= d.count else { return 0 }
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(d[o + i]) << (8 * i) }
        return v
    }
}

// MARK: - ZIP 中央目录解析器（纯 Swift，不依赖任何外部命令）

enum ZipCatalog {

    static let eocdSig: UInt32 = 0x0605_4B50
    static let zip64EocdSig: UInt32 = 0x0606_4B50
    static let zip64LocatorSig: UInt32 = 0x0706_4B50
    static let centralSig: UInt32 = 0x0201_4B50
    static let localSig: UInt32 = 0x0403_4B50

    /// 读取中央目录，得到全部条目（不解压任何数据，秒开大包）
    static func parse(url: URL) throws -> [ArchiveEntry] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ArcError.fileNotFound(url.lastPathComponent)
        }
        guard let handle = FileHandle(forReadingAtPath: url.path) else {
            throw ArcError.unreadable(url.lastPathComponent)
        }
        defer { try? handle.close() }

        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        guard fileSize >= 22 else { throw ArcError.corrupted(url.lastPathComponent, detail: "文件过小，不是有效的 ZIP 归档。") }

        // 1) 定位 EOCD（末尾 64KB + 22 字节内搜索）
        let tailLen = Int(min(UInt64(65_557), fileSize))
        try handle.seek(toOffset: fileSize - UInt64(tailLen))
        let tail = handle.readData(ofLength: tailLen)

        guard let eocdOffsetInTail = findEOCD(in: tail) else {
            throw ArcError.corrupted(url.lastPathComponent,
                detail: "找不到 ZIP 结尾记录（End of Central Directory），文件可能被截断或不是 ZIP 格式。")
        }
        let eocd = eocdOffsetInTail

        var totalEntries = Int(LE.u16(tail, eocd + 10))
        var cdSize = UInt64(LE.u32(tail, eocd + 12))
        var cdOffset = UInt64(LE.u32(tail, eocd + 16))
        let comment = decodeName(Array(tail[(eocd + 22)...]), utf8: true)

        // 2) ZIP64 扩展
        if totalEntries == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            if let loc = findSig(tail, sig: zip64LocatorSig, from: eocd - 20) {
                let z64Off = LE.u64(tail, loc + 8)
                if z64Off + 56 <= fileSize {
                    try handle.seek(toOffset: z64Off)
                    let z64 = handle.readData(ofLength: 56)
                    if LE.u32(z64, 0) == zip64EocdSig {
                        totalEntries = Int(LE.u64(z64, 32))
                        cdSize = LE.u64(z64, 40)
                        cdOffset = LE.u64(z64, 48)
                    }
                }
            }
        }

        guard cdOffset + cdSize <= fileSize else {
            throw ArcError.corrupted(url.lastPathComponent,
                detail: "中央目录偏移越界（声明 \(cdOffset)，文件仅 \(fileSize) 字节），归档结构已损坏。")
        }

        // 3) 遍历中央目录
        try handle.seek(toOffset: cdOffset)
        let cdData = handle.readData(ofLength: Int(cdSize))

        var entries: [ArchiveEntry] = []
        var pos = 0
        var index = 0

        while pos + 46 <= cdData.count {
            guard LE.u32(cdData, pos) == centralSig else { break }

            let flags = LE.u16(cdData, pos + 8)
            let method = LE.u16(cdData, pos + 10)
            let modTime = LE.u16(cdData, pos + 12)
            let modDate = LE.u16(cdData, pos + 14)
            let crc = LE.u32(cdData, pos + 16)
            var packed = UInt64(LE.u32(cdData, pos + 20))
            var size = UInt64(LE.u32(cdData, pos + 24))
            let nameLen = Int(LE.u16(cdData, pos + 28))
            let extraLen = Int(LE.u16(cdData, pos + 30))
            let commentLen = Int(LE.u16(cdData, pos + 32))
            var localOffset = UInt64(LE.u32(cdData, pos + 42))
            let extAttrs = LE.u32(cdData, pos + 38)

            let nameStart = pos + 46
            guard nameStart + nameLen <= cdData.count else { break }
            let nameBytes = Array(cdData[nameStart..<(nameStart + nameLen)])

            // ZIP64 扩展字段
            let extraStart = nameStart + nameLen
            if extraStart + extraLen <= cdData.count {
                var ep = extraStart
                let extraEnd = extraStart + extraLen
                while ep + 4 <= extraEnd {
                    let hid = LE.u16(cdData, ep)
                    let hsize = Int(LE.u16(cdData, ep + 2))
                    let body = ep + 4
                    if hid == 0x0001, body + 8 <= extraEnd {
                        var p = body
                        if size == 0xFFFF_FFFF { size = LE.u64(cdData, p); p += 8 }
                        if packed == 0xFFFF_FFFF { packed = LE.u64(cdData, p); p += 8 }
                        if localOffset == 0xFFFF_FFFF { localOffset = LE.u64(cdData, p) }
                    }
                    ep += 4 + hsize
                }
            }

            let utf8 = (flags & 0x800) != 0
            let rawPath = decodeName(nameBytes, utf8: utf8)

            // 目录判定必须在归一化之前：normalize 会吃掉结尾的 "/"
            // 依据：名称结尾 "/"、MS-DOS 目录属性位、Unix S_IFDIR
            let unixMode = (extAttrs >> 16) & 0xFFFF
            let isDir = rawPath.hasSuffix("/")
                || (extAttrs & 0x10) != 0
                || (unixMode & 0xF000) == 0x4000

            // 绝对路径 / 盘符 → 归一化，防止 Zip-Slip
            let cleanPath = normalize(rawPath)

            let entry = ArchiveEntry(
                id: index,
                path: cleanPath,
                isDirectory: isDir,
                size: isDir ? 0 : size,
                packedSize: packed,
                crc: crc,
                method: ZipCatalog.methodName(method),
                methodCode: method,
                localOffset: localOffset,
                modified: dosDate(date: modDate, time: modTime),
                encrypted: (flags & 0x1) != 0,
                attributes: attributesString(extAttrs, flags: flags)
            )
            entries.append(entry)
            index += 1
            pos += 46 + nameLen + extraLen + commentLen
        }

        if entries.isEmpty && totalEntries > 0 {
            throw ArcError.corrupted(url.lastPathComponent,
                detail: "中央目录声明 \(totalEntries) 个条目，但解析出 0 个，归档已损坏。")
        }
        _ = comment
        return entries
    }

    // MARK: - 辅助

    private static func findEOCD(in data: Data) -> Int? {
        var i = data.count - 22
        while i >= 0 {
            if LE.u32(data, i) == eocdSig { return i }
            i -= 1
        }
        return nil
    }

    private static func findSig(_ data: Data, sig: UInt32, from: Int) -> Int? {
        let start = max(0, from)
        var i = start
        while i + 4 <= data.count {
            if LE.u32(data, i) == sig { return i }
            i += 1
        }
        return nil
    }

    static func decodeName(_ bytes: [UInt8], utf8: Bool) -> String {
        let data = Data(bytes)
        if utf8, let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .utf8) { return s }
        // 回退 CP437 / DOS Latin US
        let cf = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue))
        if let s = String(data: data, encoding: String.Encoding(rawValue: cf)) { return s }
        return String(data: data, encoding: .isoLatin1) ?? "未知名称"
    }

    static func normalize(_ path: String) -> String {
        var p = path.replacingOccurrences(of: "\\", with: "/")
        if p.count >= 2, p[p.index(p.startIndex, offsetBy: 1)] == ":" { p = String(p.dropFirst(2)) }
        while p.hasPrefix("/") { p = String(p.dropFirst()) }
        let parts = p.split(separator: "/").map(String.init).filter { $0 != "." && $0 != ".." && !$0.isEmpty }
        return parts.joined(separator: "/")
    }

    static func methodName(_ m: UInt16) -> String {
        switch m {
        case 0: return "存储"
        case 1: return "Shrink"
        case 6: return "Implode"
        case 8: return "Deflate"
        case 9: return "Deflate64"
        case 12: return "BZip2"
        case 14: return "LZMA"
        case 93: return "Zstandard"
        case 95: return "XZ"
        case 96: return "JPEG"
        case 97: return "WavPack"
        case 98: return "PPMd"
        case 99: return "AES"
        default: return "未知(\(m))"
        }
    }

    static func dosDate(date: UInt16, time: UInt16) -> Date? {
        guard date != 0 else { return nil }
        var comps = DateComponents()
        comps.year = Int((date >> 9) & 0x7F) + 1980
        comps.month = Int((date >> 5) & 0x0F)
        comps.day = Int(date & 0x1F)
        comps.hour = Int((time >> 11) & 0x1F)
        comps.minute = Int((time >> 5) & 0x3F)
        comps.second = Int((time & 0x1F) * 2)
        comps.timeZone = TimeZone.current
        return Calendar(identifier: .gregorian).date(from: comps)
    }

    static func attributesString(_ ext: UInt32, flags: UInt16) -> String {
        var out: [String] = []
        let unixMode = (ext >> 16) & 0xFFFF
        if unixMode != 0 { out.append(String(format: "%o", unixMode)) }
        if (flags & 0x1) != 0 { out.append("加密") }
        return out.isEmpty ? "-" : out.joined(separator: " ")
    }
}
