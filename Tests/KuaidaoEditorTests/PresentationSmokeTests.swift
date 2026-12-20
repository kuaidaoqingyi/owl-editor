import AppKit
import KuaidaoCore
import SwiftUI
import Testing
@testable import KuaidaoEditor

@Suite("阅读界面布局", .serialized)
@MainActor
struct PresentationSmokeTests {
    private func markdownEditor(in host: NSView) -> MarkdownNSTextView? {
        var views = [host]
        while let view = views.popLast() {
            if let editor = view as? MarkdownNSTextView { return editor }
            views.append(contentsOf: view.subviews)
        }
        return nil
    }

    @Test(
        "单稿写作与选区建议保持焦点和原稿，长建议限制高度",
        .enabled(if: ProcessInfo.processInfo.environment["OWL_PRESENTATION_SNAPSHOT_DIR"] != nil)
    )
    func selectedPassagePreview() async throws {
        _ = NSApplication.shared
        let name = "OwlSelection-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try #require(UserDefaults(suiteName: name))
        let workspace = root.appendingPathComponent("稿件")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let outputPath = try #require(ProcessInfo.processInfo.environment["OWL_PRESENTATION_SNAPSHOT_DIR"])
        let directory = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = "由此引出了一个值得进一步思考的问题，AI 帮我们节省下来的这两个小时，最终被用在了什么地方？"
        let suggestion = "咱们算算，AI 帮你省下来的这两个小时，你拿去干什么了？"
        let source = """
        # 用 AI 省下两小时，这笔账怎么算？

        平时整理这些资料得花一下午。今天借助 AI，两个小时就弄完了。

        \(original)

        有人用它读了半本书，有人刷了两小时短剧。你看，省下来的时间一样，花法大不相同。
        """
        let file = workspace.appendingPathComponent("这笔账怎么算.md")
        try Data(source.utf8).write(to: file)
        let model = AppModel(
            applicationSupport: root.appendingPathComponent("ApplicationSupport"),
            userDefaults: defaults, restorePreviousWorkspace: false, monitorExternalChanges: false
        )
        #expect(model.openWorkspace(workspace))
        model.openFile(WorkspaceFile(url: file))
        let tabID = try #require(model.selectedTabID)
        let host = NSHostingView(rootView: ContentView().environmentObject(model).frame(width: 820, height: 560))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let editor = try #require(markdownEditor(in: host))
        let scrollView = try #require(editor.enclosingScrollView)
        #expect(window.makeFirstResponder(editor))
        let selection = (source as NSString).range(of: original)
        let states: [(String, PolishPresentation.Phase?)] = [
            ("writing", nil), ("selected", nil), ("loading", .loading),
            ("suggestion", .suggestion(suggestion)),
            ("long-suggestion", .suggestion(String(repeating: suggestion, count: 16)))
        ]
        for (stage, phase) in states {
            if stage == "selected" { editor.setSelectedRange(selection) }
            if let phase {
                model.polishPresentation = PolishPresentation(tabID: tabID, original: original, phase: phase)
            }
            try await Task.sleep(for: .milliseconds(220))
            host.layoutSubtreeIfNeeded()
            #expect(scrollView.bounds.width >= 810)
            #expect(scrollView.bounds.height >= 300)
            if phase == nil {
                #expect(model.polishPresentation == nil)
                #expect(scrollView.bounds.height >= 520)
            } else {
                #expect(scrollView.bounds.height < 520)
            }
            if stage != "writing" { #expect(editor.selectedRange() == selection) }
            #expect(window.firstResponder === editor)
            #expect(editor.string == source)
            #expect(model.text(for: tabID) == source)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: directory.appendingPathComponent(stage + ".png"))
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == source)
    }

    @Test(
        "阅读收起侧栏和多稿标签，点右上角写作按钮恢复布局并保留选区",
        .enabled(if: ProcessInfo.processInfo.environment["OWL_PRESENTATION_SNAPSHOT_DIR"] != nil)
    )
    func paperAndSidebar() async throws {
        _ = NSApplication.shared
        let name = "OwlPaper-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let workspace = root.appendingPathComponent("广播站")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let output = try #require(ProcessInfo.processInfo.environment["OWL_PRESENTATION_SNAPSHOT_DIR"])
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = """
        上周末，我爸给我打了个电话，说家里那台旧收音机又响了。我问他，您上哪儿找人修的？他说，没修。我把它从柜子顶上抱下来，擦了擦灰，换了两节电池。

        我小时候，每天早晨六点半，厨房里准时传来一声“各位听众，早上好”。那时候我连眼睛都没睁开，就知道我爸已经在煎鸡蛋了。

        我问他，您现在还听哪个台？他把手机凑到收音机跟前，让我自己听。
        """
        let file = workspace.appendingPathComponent(
            "广播站 1004-我爸的旧收音机又响了，他把手机凑到收音机跟前，让我听听那声音，跟小时候记忆里的一样吗？.md"
        )
        try Data(source.utf8).write(to: file)
        let model = AppModel(applicationSupport: root.appendingPathComponent("Support"), userDefaults: defaults,
                             restorePreviousWorkspace: false, monitorExternalChanges: false)
        try #require(model.openWorkspace(workspace))
        model.openFile(WorkspaceFile(url: file))
        for (suffix, width, expanded) in [
            ("single", CGFloat(820), false), ("wide", CGFloat(1337), false), ("sidebar", CGFloat(1140), true)
        ] {
            if expanded { model.theme = .reading }
            let host = NSHostingView(rootView: ContentView(columnVisibility: expanded ? .all : .detailOnly)
                .environmentObject(model).frame(minWidth: 820, minHeight: 560))
            host.sceneBridgingOptions = [.toolbars]
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 560),
                                  styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.toolbarStyle = .unified
            window.titleVisibility = .hidden
            window.alphaValue = 0
            window.contentView = host
            window.orderBack(nil)
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            let editor = try #require(markdownEditor(in: host))
            let scroll = try #require(editor.enclosingScrollView)
            var writingButton: NSView? {
                window.toolbar?.visibleItems?.first { $0.itemIdentifier.rawValue == "return-to-writing" }?.view
            }
            func clickWritingButton() throws {
                let button = try #require(writingButton)
                let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                #expect(point.x > window.frame.width * 0.75 && point.y > window.frame.height - 60)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try #require(NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                        pressure: type == .leftMouseDown ? 1 : 0
                    ))
                    window.sendEvent(event)
                }
            }
            var readingHeight: CGFloat = 0
            let selection = (source as NSString).range(of: "收音机")
            for theme in [EditorTheme.reading, .writing] {
                if expanded { window.setContentSize(NSSize(width: width, height: 560)) }
                if theme == .reading {
                    model.theme = .reading
                } else {
                    try #require(window.makeFirstResponder(editor))
                    editor.setSelectedRange(selection)
                    try clickWritingButton()
                }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(400))
                host.layoutSubtreeIfNeeded()
                #expect(markdownEditor(in: host) === editor)
                #expect(model.theme == theme && editor.theme == theme)
                #expect((writingButton != nil) == (theme == .reading))
                if theme == .writing {
                    #expect(editor.selectedRange() == selection)
                    #expect(window.firstResponder === editor)
                }
                if theme == .reading {
                    readingHeight = scroll.bounds.height
                    #expect(scroll.bounds.width >= width - 10)
                } else if expanded {
                    #expect(scroll.bounds.width <= width - 220)
                } else {
                    #expect(scroll.bounds.width >= width - 10)
                }
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: directory.appendingPathComponent("\(theme.rawValue)-\(suffix).png"))
                #expect(model.tabs.first?.isDirty == false)
                #expect(try Data(contentsOf: file) == Data(source.utf8))
                let toolbar = try #require(window.toolbar)
                var title: NSView? {
                    toolbar.visibleItems?.first { toolbar.centeredItemIdentifiers.contains($0.itemIdentifier) }?.view
                }
                let originalWidth = try #require(title?.bounds.width)
                #expect(originalWidth > 0)
                if expanded {
                    window.setContentSize(NSSize(width: 820, height: 560))
                    try await Task.sleep(for: .milliseconds(250))
                    let compactWidth = try #require(title?.bounds.width)
                    #expect(compactWidth > 0 && compactWidth < originalWidth)
                }
            }

            if expanded {
                let originalID = try #require(model.selectedTabID)
                let second = workspace.appendingPathComponent("广播站 1005-第二篇.md")
                try Data("第二篇正文".utf8).write(to: second)
                model.openFile(WorkspaceFile(url: second))
                let secondID = try #require(model.selectedTabID)
                let toolbar = try #require(window.toolbar)
                for theme in [EditorTheme.writing, .reading, .writing, .reading, .writing] {
                    if theme == .writing && model.theme == .reading {
                        try clickWritingButton()
                    } else {
                        model.theme = theme
                    }
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(450))
                    host.layoutSubtreeIfNeeded()
                    #expect(model.theme == theme)
                    #expect((writingButton != nil) == (theme == .reading))
                    #expect(markdownEditor(in: host) === editor)
                    #expect(model.tabs.count == 2 && model.selectedTabID == secondID)
                    #expect(editor.string == "第二篇正文" && model.text(for: originalID) == source)
                    let centered = toolbar.visibleItems?.contains { toolbar.centeredItemIdentifiers.contains($0.itemIdentifier) }
                    // AppKit 可以在展开侧栏时加宽整个窗口，按实时可见宽度检查两栏的占位。
                    let sidebarWidth = window.contentLayoutRect.width - scroll.bounds.width
                    if theme == .reading {
                        #expect(centered == true)
                        #expect(abs(sidebarWidth) < 10)
                        #expect(abs(scroll.bounds.height - readingHeight) < 2)
                    } else {
                        #expect(centered == false)
                        #expect((220...340).contains(sidebarWidth))
                        #expect(scroll.bounds.height < readingHeight)
                    }
                }
            }
        }
    }

    @Test(
        "系统浅色或深色下，宽窄窗口都保持深灰写作区和原文",
        .enabled(if: ProcessInfo.processInfo.environment["OWL_PRESENTATION_SNAPSHOT_DIR"] != nil)
    )
    func readingLayoutPreservesContentAcrossWindowSizes() async throws {
        _ = NSApplication.shared
        let identifier = UUID().uuidString
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OwlPresentation-" + identifier, isDirectory: true)
        let workspace = root.appendingPathComponent("稿件", isDirectory: true)
        let defaultsName = "OwlPresentation." + identifier
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: defaultsName)
            try? FileManager.default.removeItem(at: root)
        }
        let source = """
        # 个人共生智能体：产品判断与首版路径

        ## 一句话定义

        个人共生智能体，是一个由用户拥有、长期站在用户立场、带着记忆和边界持续成长的智能伙伴。

        它可以替人观察、整理、提醒、起草和调用工具，但关键判断与最终责任仍归人。

        ### 从真实使用开始

        先把一篇文章打开、读完、修改、保存，再根据实际使用发现的问题继续改造。

        正文 **强调内容**，以及 English、2026 年和中文标点应保持清楚。

        - 一篇真实的长文
        - 日常编辑与保存
        """
        let file = workspace.appendingPathComponent("产品判断与首版路径-阅读测试.md")
        try Data(source.utf8).write(to: file)
        let otherFile = workspace.appendingPathComponent("另一篇文件名较长的稿件-用于检查标签布局.md")
        try Data("# 另一篇稿件\n\n保持两篇稿件同时打开。".utf8).write(to: otherFile)
        let model = AppModel(
            applicationSupport: root.appendingPathComponent("ApplicationSupport", isDirectory: true),
            userDefaults: defaults,
            restorePreviousWorkspace: false,
            monitorExternalChanges: false
        )
        #expect(model.openWorkspace(workspace))
        model.openFile(WorkspaceFile(url: otherFile))
        model.openFile(WorkspaceFile(url: file))
        let selectedID = try #require(model.selectedTabID)

        for (name, width, height, scheme) in [
            ("wide-light", CGFloat(1200), CGFloat(800), ColorScheme.light),
            ("narrow-light", CGFloat(820), CGFloat(560), ColorScheme.light),
            ("wide-dark", CGFloat(1200), CGFloat(800), ColorScheme.dark),
            ("narrow-dark", CGFloat(820), CGFloat(560), ColorScheme.dark)
        ] {
            let hosting = NSHostingView(rootView: ContentView()
                .environmentObject(model)
                .frame(width: width, height: height))
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.titled, .resizable], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosting
            defer { window.close() }
            hosting.layoutSubtreeIfNeeded()
            await Task.yield()
            try await Task.sleep(for: .milliseconds(250))
            hosting.layoutSubtreeIfNeeded()

            let textView = try #require(markdownEditor(in: hosting))
            let scrollView = try #require(textView.enclosingScrollView)
            #expect(textView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
            #expect(textView.backgroundColor == KuaidaoEditorAppearance.paper)
            #expect(textView.insertionPointColor == KuaidaoEditorAppearance.ink)
            #expect(textView.string == source)
            #expect(model.text(for: selectedID) == source)
            #expect(scrollView.bounds.width >= 400)
            #expect(scrollView.bounds.height >= 400)
            #expect(try String(contentsOf: file, encoding: .utf8) == source)

            if let destination = ProcessInfo.processInfo.environment["OWL_PRESENTATION_SNAPSHOT_DIR"] {
                let directory = URL(fileURLWithPath: destination, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let bitmap = try #require(scrollView.bitmapImageRepForCachingDisplay(in: scrollView.bounds))
                scrollView.cacheDisplay(in: scrollView.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(png.count > 1_000)
                try png.write(to: directory.appendingPathComponent(name + ".png"))
            }
        }
    }
}
