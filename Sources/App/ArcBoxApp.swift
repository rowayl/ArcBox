import SwiftUI
import AppKit

public extension Notification.Name {
    static let arcBoxOpenFile = Notification.Name("com.arcbox.openFile")
}

final class AppDelegate: NSObject, NSApplicationDelegate {

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        purgeTempViews()
    }

    func applicationWillTerminate(_ notification: Notification) {
        purgeTempViews()
    }

    /// 双击归档文件 / 「打开方式」送入应用
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            NotificationCenter.default.post(name: .arcBoxOpenFile, object: url)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// 清理「打开」操作产生的临时释放目录
    private func purgeTempViews() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: fm.temporaryDirectory,
                                                      includingPropertiesForKeys: nil,
                                                      options: .skipsHiddenFiles) else { return }
        for item in items where item.lastPathComponent.hasPrefix("ArcBox_view_") || item.lastPathComponent.hasPrefix("ArcBox_drag_") {
            try? fm.removeItem(at: item)
        }
    }
}

@main
struct ArcBoxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1040, height: 680)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建压缩包…") {
                    NotificationCenter.default.post(name: .arcBoxNewArchive, object: nil)
                }
                .keyboardShortcut("N", modifiers: .command)
            }
            CommandGroup(after: .newItem) {
                Button("打开压缩包…") {
                    NotificationCenter.default.post(name: .arcBoxPromptOpen, object: nil)
                }
                .keyboardShortcut("O", modifiers: .command)
            }
        }
    }
}

public extension Notification.Name {
    static let arcBoxNewArchive = Notification.Name("com.arcbox.newArchive")
    static let arcBoxPromptOpen = Notification.Name("com.arcbox.promptOpen")
}
