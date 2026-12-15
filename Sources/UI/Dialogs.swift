import AppKit
import UniformTypeIdentifiers

/// 统一封装原生面板与告警，保证所有异常都有明确、可操作的提示
enum Dialogs {

    // MARK: - 文件 / 目录选择

    static func openArchive() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "选择一个压缩包"
        panel.prompt = "打开"
        if let zip = UTType(filenameExtension: "zip") {
            panel.allowedContentTypes = [zip, .data]
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func pickFiles(message: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = message
        panel.prompt = "选择"
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func pickFolder(message: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = message
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func saveArchive(defaultName: String, format: ArchiveFormat) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = defaultName
        panel.prompt = "保存"
        panel.message = "保存为 \(format.displayName) 压缩包"
        if let t = UTType(filenameExtension: format.fileExtension) {
            panel.allowedContentTypes = [t]
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: - 输入

    static func password(reason: String, previousFailed: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = previousFailed ? "密码错误，请重新输入" : "该压缩包已加密"
        alert.informativeText = reason
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .informational

        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "解压密码…"
        alert.accessoryView = field
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue
        return value.isEmpty ? nil : value
    }

    static func rename(current: String) -> String? {
        let alert = NSAlert()
        alert.messageText = "重命名"
        alert.informativeText = "请输入新的名称（保留扩展名以避免影响关联打开方式）："
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .informational

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = current
        alert.accessoryView = field
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// 设置 / 移除压缩包密码：返回 (当前密码, 新密码)；新密码为空表示移除加密；取消返回 nil
    static func setPassword(current: String?) -> (current: String?, newPassword: String)? {
        let alert = NSAlert()
        alert.messageText = "设置压缩包密码"
        alert.informativeText = "输入新密码以加密该压缩包；留空则移除现有密码。\n（重新打包整个压缩包，仅 ZIP、7z 支持）"
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .informational

        let view = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 72))
        let cur = NSSecureTextField(frame: NSRect(x: 0, y: 44, width: 300, height: 24))
        cur.placeholderString = "当前密码（若有）"
        if let c = current, !c.isEmpty { cur.stringValue = c }
        let neu = NSSecureTextField(frame: NSRect(x: 0, y: 4, width: 300, height: 24))
        neu.placeholderString = "新密码（留空 = 移除加密）"
        view.addSubview(cur)
        view.addSubview(neu)
        alert.accessoryView = view
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = neu

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let curVal = cur.stringValue.isEmpty ? nil : cur.stringValue
        return (current: curVal, newPassword: neu.stringValue)
    }

    static func confirm(title: String, text: String, confirmTitle: String = "确定") -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - 提示

    static func message(title: String, text: String, style: NSAlert.Style = .informational) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.alertStyle = style
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    static func showError(_ error: Error, context: String = "") {
        let e = error as NSError
        var text = e.localizedDescription
        if let suggestion = (error as? LocalizedError)?.recoverySuggestion, !suggestion.isEmpty {
            text += "\n\n" + suggestion
        }
        if !context.isEmpty { text = context + "\n\n" + text }
        message(title: "操作未完成", text: text, style: .warning)
    }

    /// 带可复制详情的长文本提示（用于损坏/不支持等需要细节的场景）
    static func detail(title: String, subtitle: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = subtitle
        alert.alertStyle = .warning
        alert.addButton(withTitle: "关闭")
        alert.addButton(withTitle: "复制详情")

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 160))
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 160))
        text.string = detail
        text.isEditable = false
        text.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        alert.accessoryView = scroll

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(detail, forType: .string)
        }
    }
}
