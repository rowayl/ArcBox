import Foundation
import Compression
import zlib

// MARK: - ZIP 原生提取器（libcompression 流式 inflate + CRC32 校验）

enum ZipExtractor {

    struct Progress {
        let completed: Int
        let total: Int
        let currentName: String
    }

    // MARK: - 提取

    /// 把指定条目解压到目标目录，完整保留内部相对路径与文件名
    static func extract(archiveURL: URL,
                        entries: [ArchiveEntry],
                        to destDir: URL,
                        password: String? = nil,
                        overwrite: Bool = true,
                        shouldCancel: () -> Bool = { false },
                        onProgress: (Progress) -> Void = { _ in }) throws -> [URL] {
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        // 需要外部工具兜底的条目（加密 / 非 Deflate-Store 算法）
        let fallback = entries.filter { $0.needsExternalTool }
        let native = entries.filter { !$0.needsExternalTool }

        var produced: [URL] = []

        if !native.isEmpty {
            guard let handle = FileHandle(forReadingAtPath: archiveURL.path) else {
                throw ArcError.unreadable(archiveURL.lastPathComponent)
            }
            defer { try? handle.close() }

            for (i, entry) in native.enumerated() {
                if shouldCancel() { throw ArcError.cancelled }
                onProgress(Progress(completed: i, total: native.count, currentName: entry.name))
                produced.append(try extractOne(handle: handle, entry: entry, to: destDir, overwrite: overwrite))
            }
        }

        if !fallback.isEmpty {
            try extractViaUnzip(archiveURL: archiveURL, entries: fallback, to: destDir, password: password)
            produced.append(contentsOf: fallback.map { destDir.appendingPathComponent($0.path) })
        }

        return produced
    }

    private static func extractOne(handle: FileHandle,
                                   entry: ArchiveEntry,
                                   to destDir: URL,
                                   overwrite: Bool) throws -> URL {
        let target = destDir.appendingPathComponent(entry.path)

        // Zip-Slip 防御：确保落点仍在目标目录内
        let destRoot = destDir.standardizedFileURL.path
        let resolved = target.standardizedFileURL.path
        guard resolved == destRoot || resolved.hasPrefix(destRoot + "/") else {
            throw ArcError.operationFailed("解压", detail: "条目「\(entry.name)」包含非法路径，已被安全拦截。")
        }

        let fm = FileManager.default
        if entry.isDirectory {
            // 目标位置若已存在同名文件，先移除再建目录
            var isDirFlag: ObjCBool = false
            if fm.fileExists(atPath: target.path, isDirectory: &isDirFlag), !isDirFlag.boolValue {
                try? fm.removeItem(at: target)
            }
            try? fm.createDirectory(at: target, withIntermediateDirectories: true)
            return target
        }

        var isDirFlag2: ObjCBool = false
        if fm.fileExists(atPath: target.path, isDirectory: &isDirFlag2), isDirFlag2.boolValue {
            try? fm.removeItem(at: target)
        }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: target.path) {
            if !overwrite { return target }
            try? fm.removeItem(at: target)
        }
        fm.createFile(atPath: target.path, contents: nil)

        guard let out = FileHandle(forWritingAtPath: target.path) else {
            throw ArcError.operationFailed("写入", detail: "无法创建文件：\(target.path)")
        }
        defer { try? out.close() }

        // 定位本地文件头
        try handle.seek(toOffset: entry.localOffset)
        guard let header = try? handle.read(upToCount: 30), header.count == 30 else {
            throw ArcError.corrupted(entry.name, detail: "读取本地文件头失败，条目数据区可能已被截断。")
        }
        guard LE.u32(header, 0) == ZipCatalog.localSig else {
            throw ArcError.corrupted(entry.name, detail: "本地文件头签名错误（期望 PK\\003\\004），归档结构损坏。")
        }
        let nameLen = Int(LE.u16(header, 26))
        let extraLen = Int(LE.u16(header, 28))
        let dataStart = entry.localOffset + UInt64(30 + nameLen + extraLen)

        try handle.seek(toOffset: dataStart)
        let raw = readExactly(handle: handle, count: Int(entry.packedSize))

        var crcValue: uLong = crc32(0, nil, 0)
        var written: UInt64 = 0

        if entry.methodCode == 0 {
            // 存储：直接写出
            if !raw.isEmpty {
                try out.write(contentsOf: raw)
                crcValue = raw.withUnsafeBytes { crc32(crcValue, $0.baseAddress!.assumingMemoryBound(to: Bytef.self), uInt(raw.count)) }
                written = UInt64(raw.count)
            }
        } else {
            written = try inflate(raw: raw, expected: entry.size, entry: entry) { chunk in
                try out.write(contentsOf: chunk)
                crcValue = chunk.withUnsafeBytes { crc32(crcValue, $0.baseAddress!.assumingMemoryBound(to: Bytef.self), uInt(chunk.count)) }
            }
        }

        try out.synchronize()

        // CRC 校验：不匹配即判定损坏
        if entry.crc != 0, UInt32(crcValue) != entry.crc {
            try? fm.removeItem(at: target)
            throw ArcError.corrupted(entry.name,
                detail: "CRC32 校验失败（期望 \(String(format: "%08X", entry.crc))，实际 \(String(format: "%08X", UInt32(crcValue)))），该文件数据已损坏。")
        }
        _ = written

        if let date = entry.modified {
            try? fm.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
        }
        return target
    }

    // MARK: - 流式 Inflate

    private static func inflate(raw: Data,
                                expected: UInt64,
                                entry: ArchiveEntry,
                                write: (Data) throws -> Void) throws -> UInt64 {
        let dstScratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        let srcScratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        var stream = compression_stream(dst_ptr: dstScratch, dst_size: 0, src_ptr: UnsafePointer<UInt8>(srcScratch), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) != COMPRESSION_STATUS_ERROR else {
            dstScratch.deallocate()
            srcScratch.deallocate()
            throw ArcError.operationFailed("解压", detail: "无法初始化压缩流。")
        }
        defer {
            compression_stream_destroy(&stream)
            dstScratch.deallocate()
            srcScratch.deallocate()
        }

        let chunkSize = 1 << 20
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var total: UInt64 = 0

        try raw.withUnsafeBytes { src in
            guard let base = src.baseAddress else { return }
            var srcPtr = base.assumingMemoryBound(to: UInt8.self)
            var srcLeft = src.count

            while true {
                stream.src_ptr = srcPtr
                stream.src_size = srcLeft

                let produced = try buffer.withUnsafeMutableBytes { dst -> Int in
                    stream.dst_ptr = dst.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    stream.dst_size = dst.count
                    let status = compression_stream_process(&stream, 0)
                    let n = dst.count - stream.dst_size
                    if status == COMPRESSION_STATUS_ERROR {
                        throw ArcError.corrupted(entry.name, detail: "数据解压失败，Deflate 流已损坏。")
                    }
                    if n > 0 {
                        try write(Data(bytes: dst.baseAddress!, count: n))
                        total += UInt64(n)
                    }
                    if status == COMPRESSION_STATUS_END { return -1 }
                    return n
                }

                srcPtr = stream.src_ptr
                srcLeft = stream.src_size
                if produced < 0 { break }
                if srcLeft <= 0 { break }
            }
        }

        if expected > 0 && total != expected {
            throw ArcError.corrupted(entry.name,
                detail: "解压后大小不匹配（期望 \(expected) 字节，实际 \(total) 字节），归档数据不完整。")
        }
        return total
    }

    // MARK: - 完整性测试（不落盘）

    static func test(archiveURL: URL,
                     entries: [ArchiveEntry],
                     shouldCancel: () -> Bool = { false },
                     onProgress: (Progress) -> Void = { _ in }) throws -> [String] {
        var damaged: [String] = []
        guard let handle = FileHandle(forReadingAtPath: archiveURL.path) else {
            throw ArcError.unreadable(archiveURL.lastPathComponent)
        }
        defer { try? handle.close() }

        let testable = entries.filter { !$0.isDirectory && !$0.needsExternalTool }
        for (i, entry) in testable.enumerated() {
            if shouldCancel() { throw ArcError.cancelled }
            onProgress(Progress(completed: i, total: testable.count, currentName: entry.name))
            do {
                try handle.seek(toOffset: entry.localOffset)
                guard let header = try? handle.read(upToCount: 30), header.count == 30,
                      LE.u32(header, 0) == ZipCatalog.localSig else {
                    damaged.append(entry.path); continue
                }
                let nameLen = Int(LE.u16(header, 26))
                let extraLen = Int(LE.u16(header, 28))
                try handle.seek(toOffset: entry.localOffset + UInt64(30 + nameLen + extraLen))
                let raw = readExactly(handle: handle, count: Int(entry.packedSize))

                var crcValue: uLong = crc32(0, nil, 0)
                if entry.methodCode == 0 {
                    crcValue = raw.withUnsafeBytes { crc32(crcValue, $0.baseAddress!.assumingMemoryBound(to: Bytef.self), uInt(raw.count)) }
                } else {
                    _ = try inflate(raw: raw, expected: entry.size, entry: entry) { chunk in
                        crcValue = chunk.withUnsafeBytes { crc32(crcValue, $0.baseAddress!.assumingMemoryBound(to: Bytef.self), uInt(chunk.count)) }
                    }
                }
                if entry.crc != 0, UInt32(crcValue) != entry.crc { damaged.append(entry.path) }
            } catch {
                damaged.append(entry.path)
            }
        }
        return damaged
    }

    // MARK: - 外部兜底

    private static func extractViaUnzip(archiveURL: URL,
                                        entries: [ArchiveEntry],
                                        to destDir: URL,
                                        password: String?) throws {
        var args = ["-o", "-q"]
        if let pw = password, !pw.isEmpty { args += ["-P", pw] }
        args += [archiveURL.path]
        args += entries.map { $0.path }
        args += ["-d", destDir.path]

        let (output, status) = try runTool("/usr/bin/unzip", args)
        if status != 0 {
            if output.lowercased().contains("password") || output.lowercased().contains("incorrect") {
                throw ArcError.wrongPassword
            }
            throw ArcError.operationFailed("解压", detail: output.isEmpty ? "unzip 返回码 \(status)" : output)
        }
    }

    // MARK: - 工具

    private static func readExactly(handle: FileHandle, count: Int) -> Data {
        guard count > 0 else { return Data() }
        var data = Data(capacity: count)
        var remaining = count
        while remaining > 0 {
            let piece = (try? handle.read(upToCount: min(remaining, 1 << 20))) ?? Data()
            if piece.isEmpty { break }
            data.append(piece)
            remaining -= piece.count
        }
        return data
    }

    @discardableResult
    static func runTool(_ tool: String, _ args: [String], cwd: URL? = nil) throws -> (String, Int32) {
        let process = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        if let cwd { process.currentDirectoryURL = cwd }
        process.standardOutput = outPipe
        process.standardError = errPipe
        // 空管道 → 任何要求交互输入的工具立即读到 EOF，避免进程挂死
        let stdinPipe = Pipe()
        process.standardInput = stdinPipe
        try process.run()
        // 必须关闭写端，否则需要密码的工具（如 7zz 列表加密归档）会一直阻塞等待输入
        try? stdinPipe.fileHandleForWriting.close()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let out = String(data: outData, encoding: .utf8) ?? ""
        let err = String(data: errData, encoding: .utf8) ?? ""
        return (out + err, process.terminationStatus)
    }
}

extension ArchiveEntry {
    /// 加密条目、或非 Store/Deflate 算法 → 交由外部 unzip/7z 处理
    var needsExternalTool: Bool {
        if isDirectory { return false }
        if encrypted { return true }
        return methodCode != 0 && methodCode != 8
    }
}
