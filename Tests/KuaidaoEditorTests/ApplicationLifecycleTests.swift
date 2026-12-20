import AppKit
import Testing
@testable import KuaidaoEditor

@Suite("应用窗口生命周期")
@MainActor
struct ApplicationLifecycleTests {
    @Test("关闭最后一个窗口后退出应用")
    func terminatesAfterLastWindowCloses() {
        let delegate = KuaidaoApplicationDelegate()

        #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }

    @Test("主窗口每次启动都应呈现")
    func mainWindowUsesPresentedLaunchBehavior() throws {
        let sourceURL = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Sources/KuaidaoEditor/KuaidaoEditorApp.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        #expect(source.contains(".defaultLaunchBehavior(.presented)"))
    }

    @Test("主窗口工具栏使用单行标签和紧凑图片按钮")
    func mainWindowUsesStandardToolbarHeight() throws {
        let sourceURL = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Sources/KuaidaoEditor/KuaidaoEditorApp.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        #expect(source.contains(".windowToolbarStyle(.unified(showsTitle: false))"))
        #expect(!source.contains(".windowToolbarStyle(.unifiedCompact"))

        let contentViewURL = sourceURL
            .deletingLastPathComponent()
            .appending(path: "ContentView.swift")
        let contentView = try String(contentsOf: contentViewURL, encoding: .utf8)
        #expect(contentView.contains(".labelStyle(.titleAndIcon)"))
        #expect(contentView.contains(".frame(width: 24, height: 24)"))
        #expect(!contentView.contains("EditorialToolbarLabel"))
    }

    @Test("安装包只向 Finder 声明 Markdown 文档")
    func bundleDeclaresOnlyMarkdownDocuments() throws {
        let infoURL = packageRoot.appending(path: "Resources/Info.plist")
        let data = try Data(contentsOf: infoURL)
        let plist = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        let documentTypes = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        let contentTypes = documentTypes.flatMap {
            $0["LSItemContentTypes"] as? [String] ?? []
        }

        #expect(contentTypes.contains("net.daringfireball.markdown"))
        #expect(!contentTypes.contains("public.plain-text"))
    }

    @Test("安装包和界面使用猫头鹰编辑器品牌名")
    func productBrandIsConsistent() throws {
        let infoURL = packageRoot.appending(path: "Resources/Info.plist")
        let data = try Data(contentsOf: infoURL)
        let plist = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        let contentView = try String(
            contentsOf: packageRoot.appending(path: "Sources/KuaidaoEditor/ContentView.swift"),
            encoding: .utf8
        )
        let appSource = try String(
            contentsOf: packageRoot.appending(path: "Sources/KuaidaoEditor/KuaidaoEditorApp.swift"),
            encoding: .utf8
        )
        let appModelSource = try String(
            contentsOf: packageRoot.appending(path: "Sources/KuaidaoEditor/AppModel.swift"),
            encoding: .utf8
        )
        let buildScript = try String(
            contentsOf: packageRoot.appending(path: "Scripts/build-local-app.sh"),
            encoding: .utf8
        )

        #expect(plist["CFBundleDisplayName"] as? String == "猫头鹰编辑器")
        #expect(plist["CFBundleName"] as? String == "猫头鹰编辑器")
        #expect(plist["CFBundleIdentifier"] as? String == "com.luojilab.KuaidaoEditor")
        #expect(plist["CFBundleExecutable"] as? String == "KuaidaoEditor")
        #expect(contentView.contains("猫头鹰编辑器"))
        #expect(!contentView.contains("OWL WRITER"))
        #expect(appSource.contains("Window(\"猫头鹰编辑器\", id: \"main\")"))
        #expect(appModelSource.contains("appendingPathComponent(\"KuaidaoEditor\""))
        #expect(buildScript.contains("APP_DIR=\"$DIST_DIR/猫头鹰编辑器.app\""))
        #expect(!buildScript.contains("APP_DIR=\"$DIST_DIR/快刀编辑器.app\""))
    }

    @Test("主要图标控件和标签页有明确的读屏语义")
    func primaryControlsHaveAccessibilitySemantics() throws {
        let source = try String(
            contentsOf: packageRoot.appending(path: "Sources/KuaidaoEditor/ContentView.swift"),
            encoding: .utf8
        )

        let sidebar = try String(
            contentsOf: packageRoot.appending(path: "Sources/KuaidaoEditor/ManuscriptSidebar.swift"),
            encoding: .utf8
        )
        #expect(sidebar.contains(".accessibilityLabel(\"刷新文件树\")"))
        #expect(sidebar.contains(".accessibilityLabel(\"搜索稿件\")"))
        #expect(sidebar.contains(".accessibilityLabel(\"退出搜索\")"))
        #expect(source.contains(".accessibilityValue(tabAccessibilityValue(for: tab))"))
        #expect(source.contains("有未保存修改"))
        #expect(source.contains("已选择"))
    }

    @Test("资源管理器入口文案和快捷键存在")
    func resourceExplorerEntryCopyAndShortcutExist() throws {
        let contentView = try String(
            contentsOf: packageRoot.appending(path: "Sources/KuaidaoEditor/ContentView.swift"),
            encoding: .utf8
        )
        let appModel = try String(
            contentsOf: packageRoot.appending(path: "Sources/KuaidaoEditor/AppModel.swift"),
            encoding: .utf8
        )
        let appSource = try String(
            contentsOf: packageRoot.appending(path: "Sources/KuaidaoEditor/KuaidaoEditorApp.swift"),
            encoding: .utf8
        )

        #expect(contentView.contains("打开文件夹…"))
        #expect(appModel.contains("panel.canChooseDirectories = true"))
        #expect(appModel.contains("panel.canChooseFiles = false"))
        #expect(appSource.contains("Button(\"打开文件夹…\")"))
        #expect(appSource.contains(".keyboardShortcut(\"o\", modifiers: [.command, .shift])"))
        #expect(appSource.contains("Button(\"打开文件…\")"))
        #expect(appSource.contains("appModel.openMarkdownFile()"))
        #expect(appSource.contains(".keyboardShortcut(\"o\", modifiers: [.command])"))
        #expect(contentView.contains("appModel.authorizeSelectedFileFolder()"))
    }

    @Test("标签页可以全程用键盘新建、关闭和切换")
    func tabCommandsHaveKeyboardShortcuts() throws {
        let source = try String(
            contentsOf: packageRoot.appending(path: "Sources/KuaidaoEditor/KuaidaoEditorApp.swift"),
            encoding: .utf8
        )

        #expect(source.contains(".keyboardShortcut(\"n\", modifiers: [.command])"))
        #expect(source.contains(".keyboardShortcut(\"w\", modifiers: [.command])"))
        #expect(source.contains(".keyboardShortcut(\"[\", modifiers: [.command, .shift])"))
        #expect(source.contains(".keyboardShortcut(\"]\", modifiers: [.command, .shift])"))
        #expect(source.contains("appModel.closeTab(selectedTabID)"))
        #expect(source.contains("selectAdjacentTab(offset: -1)"))
        #expect(source.contains("selectAdjacentTab(offset: 1)"))
    }

    private var packageRoot: URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
