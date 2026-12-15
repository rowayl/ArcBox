import Foundation
import AppKit
import UniformTypeIdentifiers

/// 文件承诺代理：fileNameForType 决定落盘文件名（修复拖出后变成 "data" 的关键）
final class ArcPromiseDelegate: NSObject, NSFilePromiseProviderDelegate {

    private let promisedName: String
    private let writer: (URL, @escaping (Error?) -> Void) -> Void

    init(fileName: String, writer: @escaping (URL, @escaping (Error?) -> Void) -> Void) {
        self.promisedName = fileName
        self.writer = writer
        super.init()
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        promisedName
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider,
                             writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        writer(url, completionHandler)
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        DragExportQueue.queue
    }
}

enum DragExportQueue {
    static let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.arcbox.dragexport"
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()
}

// MARK: - 拖拽项工厂

enum DragItemFactory {

    /// 强引用池：NSFilePromiseProvider.delegate 是 weak，必须额外持有，否则代理会被立即释放
    private static let lock = NSLock()
    private static var retained: [ArcPromiseDelegate] = []

    private static func retain(_ delegate: ArcPromiseDelegate) {
        lock.lock()
        retained.append(delegate)
        if retained.count > 64 { retained.removeFirst(retained.count - 64) }
        lock.unlock()
    }

    /// 为一行生成 NSPasteboardWriting；文件名与扩展名完整保留
    static func pasteboardWriter(for item: RowItem, context: DragContext) -> NSPasteboardWriting? {
        guard !item.isUp else { return nil }

        let fileType = utTypeIdentifier(for: item)
        let delegate = ArcPromiseDelegate(fileName: item.name) { dest, completion in
            DragItemFactory.write(item: item, to: dest, context: context, completion: completion)
        }

        let provider = NSFilePromiseProvider(fileType: fileType, delegate: delegate)
        // userInfo 是 strong，用它把代理钉住；同时放进强引用池双保险
        provider.userInfo = delegate
        retain(delegate)
        return provider
    }

    private static func utTypeIdentifier(for item: RowItem) -> String {
        if item.isDirectory { return UTType.folder.identifier }
        let ext = (item.name as NSString).pathExtension
        if !ext.isEmpty, let t = UTType(filenameExtension: ext), t.conforms(to: .data) || t.conforms(to: .directory) {
            return t.identifier
        }
        return UTType.data.identifier
    }

    /// 真正落盘：仅在拖拽落点被确认后调用
    private static func write(item: RowItem,
                              to dest: URL,
                              context: DragContext,
                              completion: @escaping (Error?) -> Void) {
        let fm = FileManager.default
        do {
            if item.isDirectory {
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                let entries = ArchiveService.expand([item], in: context.document)
                _ = try ArchiveService.extract(doc: context.document, entries: entries, to: dest)
                try? cleanEmptyIntermediates(at: dest)
            } else {
                // 单文件：先落到隔离暂存区，再原子移动到落点，保证文件名与扩展名完全还原
                let tmp = fm.temporaryDirectory.appendingPathComponent("ArcBox_drag_\(UUID().uuidString)", isDirectory: true)
                defer { try? fm.removeItem(at: tmp) }
                let entries = ArchiveService.expand([item], in: context.document)
                _ = try ArchiveService.extract(doc: context.document, entries: entries, to: tmp)

                let produced = tmp.appendingPathComponent(item.path)
                guard fm.fileExists(atPath: produced.path) else {
                    throw ArcError.operationFailed("拖出", detail: "未能从归档中还原「\(item.name)」。")
                }
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                try fm.moveItem(at: produced, to: dest)
            }
            DispatchQueue.main.async {
                context.notify?("已拖出：\(item.name)")
                completion(nil)
            }
        } catch {
            DispatchQueue.main.async {
                context.onError?(error)
                completion(error)
            }
        }
    }

    /// 拖出目录时，去掉因归档内部层级产生的多余空壳目录
    private static func cleanEmptyIntermediates(at dir: URL) throws {
        let fm = FileManager.default
        let top = dir.lastPathComponent
        if let inner = try? fm.contentsOfDirectory(atPath: dir.path),
           inner.count == 1,
           let only = inner.first,
           only == top {
            let nested = dir.appendingPathComponent(only)
            let staging = dir.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            try fm.moveItem(at: nested, to: staging)
            for item in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                try? fm.moveItem(at: dir.appendingPathComponent(item), to: staging.appendingPathComponent(item))
            }
            try fm.removeItem(at: dir)
            try fm.moveItem(at: staging, to: dir)
        }
    }
}

/// 拖拽上下文：提供归档文档与回调
final class DragContext {
    let document: ArchiveDocument
    let notify: ((String) -> Void)?
    let onError: ((Error) -> Void)?

    init(document: ArchiveDocument, notify: ((String) -> Void)? = nil, onError: ((Error) -> Void)? = nil) {
        self.document = document
        self.notify = notify
        self.onError = onError
    }
}
