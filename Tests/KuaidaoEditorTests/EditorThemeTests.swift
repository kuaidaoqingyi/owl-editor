import AppKit
import SwiftUI
import Testing
@testable import KuaidaoEditor

@MainActor
@Suite("写作与阅读切换", .serialized)
struct EditorThemeTests {
    @MainActor
    private struct Fixture {
        let name = "OwlTheme." + UUID().uuidString
        let defaults: UserDefaults
        let file: URL
        let model: AppModel
        let window: NSWindow
        let editor: MarkdownNSTextView

        init(_ source: String, width: CGFloat = 1100, initialTheme: EditorTheme? = nil) throws {
            _ = NSApplication.shared
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            file = root.appendingPathComponent("试读.md")
            try Data(source.utf8).write(to: file)
            let suite = UserDefaults(suiteName: name)
            defaults = try #require(suite)
            model = AppModel(applicationSupport: root.appendingPathComponent("Support"), userDefaults: defaults,
                             restorePreviousWorkspace: false, monitorExternalChanges: false)
            if let initialTheme { model.theme = initialTheme }
            model.openFile(WorkspaceFile(url: file))
            let host = NSHostingView(rootView: ContentView().environmentObject(model).frame(width: width, height: 640))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 640),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            var views: [NSView] = [host]
            var found: MarkdownNSTextView?
            while let view = views.popLast() {
                if let text = view as? MarkdownNSTextView { found = text; break }
                views.append(contentsOf: view.subviews)
            }
            editor = try #require(found)
            try #require(window.makeFirstResponder(editor))
        }

        func settle() async throws {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(editor.window === window)
        }

        func close() {
            _ = model.prepareForTermination()
            window.close()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
    }

    @Test("默认写作，记住选择，切换只改变排版并保留原稿和选区")
    func switchAndRestore() async throws {
        let source = "# 广播站\n\n🦉 先看这句话。"
        let f = try Fixture(source)
        defer { f.close() }
        #expect(f.model.theme == .writing)
        let selection = (source as NSString).range(of: "这句话")
        f.editor.setSelectedRange(selection)
        let storage = try #require(f.editor.textStorage)
        for theme in [EditorTheme.reading, .writing] {
            f.model.theme = theme
            try await f.settle()
            let reopened = AppModel(applicationSupport: f.file.deletingLastPathComponent().appendingPathComponent("Support"),
                                    userDefaults: f.defaults, restorePreviousWorkspace: false, monitorExternalChanges: false)
            #expect(reopened.theme == theme)
            #expect(f.editor.backgroundColor == theme.paper)
            #expect(storage.attribute(.font, at: selection.location, effectiveRange: nil) as? NSFont == theme.bodyFont)
            #expect(storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont == theme.headingFont(level: 1))
            #expect(storage.attribute(.foregroundColor, at: 2, effectiveRange: nil) as? NSColor == theme.heading)
            let style = storage.attribute(.paragraphStyle, at: selection.location, effectiveRange: nil) as? NSParagraphStyle
            #expect(style?.headIndent == theme.gutter && style?.minimumLineHeight == theme.bodyLineHeight)
            #expect(f.editor.selectedRange() == selection && f.model.tabs[0].selection == selection)
            #expect(f.editor.string == source && !f.model.tabs[0].isDirty && f.model.tabs[0].buffer.revision == 0)
            #expect(try Data(contentsOf: f.file) == Data(source.utf8))
        }
    }

    @Test("长稿阅读使用 26 点霞鹜文楷和 1150 点正文栏，切换后保留阅读位置")
    func wideReadingLayout() async throws {
        let paragraph = "半路上，朋友打来电话，说之前有个数字得再核对一遍。我翻开了上周的笔记。"
        let source = String(repeating: "读", count: 100) + "\n\n"
            + String(repeating: paragraph + "\n\n" + String(repeating: paragraph, count: 4) + "\n\n", count: 140)
        let f = try Fixture(source, width: 1337, initialTheme: .reading)
        defer { f.close() }
        try await f.settle()
        let view = f.editor
        let scroll = try #require(view.enclosingScrollView)
        let container = try #require(view.textContainer)
        let storage = try #require(view.textStorage)
        let font = try #require(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let style = try #require(storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(font.pointSize == 26)
        #expect(EditorTheme.writing.bodyFont.pointSize == 23)
        #expect((1...6).map { EditorTheme.reading.headingFont(level: $0).pointSize } == [32, 30, 28, 27, 26, 26])
        if NSFont(name: "LXGWWenKai-Regular", size: 26) != nil {
            #expect(font.fontName == "LXGWWenKai-Regular")
        } else if NSFont(name: "STKaitiSC-Regular", size: 26) != nil {
            #expect(font.fontName == "STKaitiSC-Regular")
        }
        if NSFont(name: "LXGWWenKai-Medium", size: 32) != nil {
            #expect(EditorTheme.reading.headingFont(level: 1).fontName == "LXGWWenKai-Medium")
        }
        #expect(style.minimumLineHeight == 40)
        let viewport = scroll.contentView.bounds.width
        let available = min(container.containerSize.width, viewport - 2 * view.textContainerInset.width)
        let measure = available - 2 * container.lineFragmentPadding - style.headIndent + style.tailIndent
        #expect(abs(measure - 1150) < 2)
        var firstRange = NSRange()
        let firstLine = view.firstRect(forCharacterRange: NSRange(location: 0, length: 100), actualRange: &firstRange)
        #expect(firstRange == NSRange(location: 0, length: 44))
        #expect(abs(firstLine.width - 44 * 26) < 1)
        let next = view.firstRect(forCharacterRange: NSRange(location: 102, length: 1), actualRange: nil)
        #expect(abs(firstLine.minY - next.minY - (3 * 40 + 18)) < 2)

        view.scrollRangeToVisible(NSRange(location: source.utf16.count / 2, length: 0))
        try await f.settle()
        let visible = view.visibleRect
        let point = NSPoint(x: visible.midX, y: visible.minY + visible.height * 0.25)
        let anchor = view.characterIndexForInsertion(at: point)
        try #require(anchor > 0)
        for theme in [EditorTheme.writing, .reading] {
            f.model.theme = theme
            try await f.settle()
            let rect = view.firstRect(forCharacterRange: NSRange(location: anchor, length: 0), actualRange: nil)
            let line = view.convert(f.window.convertFromScreen(rect), from: nil)
            let target = view.visibleRect.minY + view.visibleRect.height * 0.25
            #expect(abs(line.midY - target) <= theme.bodyLineHeight)
        }
    }

    @Test("阅读只收紧正文段间的空行，在空行输入时恢复正常行高")
    func readingParagraphSpacing() async throws {
        let source = "甲\n\n乙\n```\n丙\n\n丁\n```"
        let f = try Fixture(source)
        defer { f.close() }
        let view = f.editor
        func distance(_ from: String, _ to: String) -> CGFloat {
            let first = (view.string as NSString).range(of: from)
            let last = (view.string as NSString).range(of: to)
            return view.firstRect(forCharacterRange: first, actualRange: nil).minY
                - view.firstRect(forCharacterRange: last, actualRange: nil).minY
        }
        f.model.theme = .reading
        try await f.settle()
        #expect(abs(distance("甲", "乙") - 58) < 2)
        #expect(abs(distance("丙", "丁") - 80) < 2)
        view.insertText("中", replacementRange: NSRange(location: 2, length: 0))
        try await f.settle()
        #expect(abs(distance("甲", "乙") - 80) < 2)
        view.undoManager?.undo()
        view.didChangeText()
        try await f.settle()
        #expect(view.string == source)
        #expect(abs(distance("甲", "乙") - 58) < 2)
        f.model.theme = .writing
        try await f.settle()
        #expect(abs(distance("甲", "乙") - 69) < 2)
        #expect(try Data(contentsOf: f.file) == Data(source.utf8))
    }

    @Test("阅读时折叠 Markdown 保留原稿位置，链接后改字、Esc、撤销都不改变链接")
    func readingInlineEdit() async throws {
        let source = "今天🦉看了**两份**[周报](https://example.org/weekly/01)半小时。"
        let f = try Fixture(source, initialTheme: .reading)
        defer { f.close() }
        try await f.settle()
        let view = f.editor
        let content = try #require(view.textLayoutManager?.textContentManager as? NSTextContentStorage)
        let coordinator = try #require(view.delegate as? MarkdownTextView.Coordinator)
        let range = NSRange(location: 0, length: source.utf16.count)
        let display = try #require(coordinator.textContentStorage(content, textParagraphWith: range)?.attributedString)
        #expect(display.length == range.length)
        #expect(display.string.replacingOccurrences(of: "\u{200B}", with: "") == "今天🦉看了两份周报半小时。")
        #expect(view.string == source)
        let start = (source as NSString).range(of: "半小时").location
        view.setSelectedRange(NSRange(location: start, length: 0))
        func press(_ key: UInt16, _ characters: String) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: f.window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key))
            view.keyDown(with: event)
        }
        try press(124, "\u{F703}")
        #expect(view.editingReadingParagraph)
        view.setSelectedRange(NSRange(location: start, length: 0))
        view.insertText("差不多", replacementRange: view.selectedRange())
        try press(53, "\u{1b}")
        try await f.settle()
        #expect(!view.editingReadingParagraph)
        #expect(view.string == source.replacingOccurrences(of: "半小时", with: "差不多半小时"))
        let undo = try #require(view.undoManager)
        undo.undo()
        view.didChangeText()
        #expect(view.string == source && f.model.tabs[0].buffer.text == source)
    }

    @Test("写作时插入的文字切到阅读后仍可原生撤销")
    func undoSurvivesSwitch() async throws {
        let f = try Fixture("原稿")
        defer { f.close() }
        f.editor.insertText("修改", replacementRange: NSRange(location: 2, length: 0))
        f.editor.breakUndoCoalescing()
        f.model.theme = .reading
        try await f.settle()
        #expect(f.editor.string == "原稿修改")
        let undo = try #require(f.editor.undoManager)
        #expect(undo.canUndo)
        undo.undo()
        f.editor.didChangeText()
        #expect(f.editor.string == "原稿" && f.model.tabs[0].buffer.text == "原稿")
    }

    @Test("组字期间切换保留候选，提交后按新主题显示")
    func switchingDuringComposition() async throws {
        let f = try Fixture("写稿")
        defer { f.close() }
        f.editor.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0),
                               replacementRange: NSRange(location: 1, length: 0))
        f.model.theme = .reading
        try await f.settle()
        try #require(f.editor.hasMarkedText())
        #expect(f.editor.string == "写zhongwen稿" && f.model.tabs[0].buffer.text == "写稿")
        f.editor.insertText("中文", replacementRange: f.editor.markedRange())
        try await f.settle()
        #expect(f.editor.string == "写中文稿" && f.model.tabs[0].buffer.text == f.editor.string)
        #expect(f.model.tabs[0].selection == NSRange(location: 3, length: 0))
        #expect(f.editor.backgroundColor == EditorTheme.reading.paper)
    }

    @Test("滚至中段后切换主题，继续读原来的段落")
    func readingPositionSurvivesSwitch() async throws {
        let source = String(repeating: "半路上，朋友打来电话，说之前有个数字得再核对一遍。我翻开了上周的笔记。\n\n", count: 120)
        let f = try Fixture(source)
        defer { f.close() }
        try await f.settle()
        let view = f.editor
        view.scrollRangeToVisible(NSRange(location: source.utf16.count / 2, length: 0))
        try await f.settle()
        let visible = view.visibleRect
        let anchor = view.characterIndexForInsertion(at: NSPoint(x: visible.midX, y: visible.midY))
        try #require(anchor > 0 && view.selectedRange().location == 0)
        f.model.theme = .reading
        try await f.settle()
        let rect = view.firstRect(forCharacterRange: NSRange(location: anchor, length: 0), actualRange: nil)
        let viewport = f.window.convertToScreen(view.convert(view.visibleRect, to: nil))
        #expect((viewport.minY...viewport.maxY).contains(rect.midY))
        #expect(view.selectedRange().location == 0)
    }
}
