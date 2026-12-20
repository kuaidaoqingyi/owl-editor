import AppKit
import SwiftUI

@MainActor
final class KuaidaoApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var appModel: AppModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let appModel else { return .terminateNow }
        guard appModel.prepareForTermination() else { return .terminateCancel }
        let unsaved = appModel.tabs.filter(\.isDirty)
        guard !unsaved.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "还有 \(unsaved.count) 篇稿件只保存在恢复稿里"
        alert.informativeText = unsaved.map { $0.url.lastPathComponent }.joined(separator: "、")
            + " 尚未写回 Markdown 原文件。退出后可从恢复稿找回修改。"
        alert.addButton(withTitle: "返回编辑器")
        alert.addButton(withTitle: "保留恢复稿并退出")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

@main
struct KuaidaoEditorApp: App {
    @StateObject private var appModel = AppModel()
    @NSApplicationDelegateAdaptor(KuaidaoApplicationDelegate.self) private var appDelegate

    init() {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    var body: some Scene {
        Window("猫头鹰编辑器", id: "main") {
            ContentView(columnVisibility: .all)
                .environmentObject(appModel)
                .frame(minWidth: 820, minHeight: 560)
                .task {
                    appDelegate.appModel = appModel
                }
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultLaunchBehavior(.presented)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建稿件…") {
                    appModel.createMarkdownFile()
                }
                .keyboardShortcut("n", modifiers: [.command])
                .disabled(appModel.workspaceURL == nil)

                Button("打开文件…") {
                    appModel.openMarkdownFile()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("打开文件夹…") {
                    appModel.chooseWorkspace()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .saveItem) {
                Button("保存") {
                    appModel.saveSelectedNow()
                }
                .keyboardShortcut("s", modifiers: [.command])

                Button("全部保存") {
                    appModel.saveAllNow()
                }
                .keyboardShortcut("s", modifiers: [.command, .option])

                Button("另存为…") {
                    appModel.saveSelectedAs()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(appModel.selectedTabID == nil)

                Divider()

                Button("创建版本快照") {
                    appModel.createManualVersion()
                }
                .disabled(appModel.selectedTabIndex == nil)
            }

            CommandMenu("标签页") {
                Button("关闭当前标签") {
                    guard let selectedTabID = appModel.selectedTabID else { return }
                    appModel.closeTab(selectedTabID)
                }
                .keyboardShortcut("w", modifiers: [.command])
                .disabled(appModel.selectedTabID == nil)

                Divider()

                Button("上一个标签") {
                    selectAdjacentTab(offset: -1)
                }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(appModel.tabs.count < 2)

                Button("下一个标签") {
                    selectAdjacentTab(offset: 1)
                }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(appModel.tabs.count < 2)
            }

            CommandMenu("稿件") {
                Button(appModel.theme == .writing ? "切换到阅读模式" : "切换到写作模式") {
                    appModel.theme = appModel.theme == .writing ? .reading : .writing
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Button("顺一下") { appModel.requestPolish() }
                    .keyboardShortcut("j", modifiers: [.command, .shift])
                    .disabled(!appModel.hasPolishSelection)

                Button("我的文风…") {
                    appModel.showsWritingStyle = true
                }

                Divider()

                Button("插入图片…") {
                    appModel.chooseAndInsertImage()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!appModel.selectedFileIsInWorkspace)

                Button("复制富文本到飞书") {
                    appModel.copyRichTextToClipboard()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(appModel.selectedTabIndex == nil)

                Divider()

                Button("查看版本记录") {
                    appModel.showVersionHistory()
                }
                .disabled(appModel.selectedTabIndex == nil)

                Button("恢复中心…") {
                    appModel.showRecoveryCenter()
                }
            }
        }
    }

    private func selectAdjacentTab(offset: Int) {
        guard let currentIndex = appModel.selectedTabIndex, !appModel.tabs.isEmpty else { return }
        let count = appModel.tabs.count
        let nextIndex = (currentIndex + offset + count) % count
        appModel.selectedTabID = appModel.tabs[nextIndex].id
    }
}
