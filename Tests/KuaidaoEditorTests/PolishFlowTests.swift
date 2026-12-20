import AppKit
import SwiftUI
import Testing
@testable import KuaidaoEditor

@MainActor
@Suite("顺一下 · 选区到写作档案", .serialized)
struct PolishFlowTests {
    private static let original = "这件事值得进一步思考。"
    private static let suggestion = "这事儿值得琢磨。"
    private static let source = "# 测试稿\n\n🦉 这段不发送。\n\n" + original + "\n\n结尾也不发送。"
    private static let range = (source as NSString).range(of: original)

    @MainActor
    private final class Fixture {
        let name = "OwlPolishFlow." + UUID().uuidString
        let root: URL
        let file: URL
        let defaults: UserDefaults
        let model: AppModel
        let editor: MarkdownNSTextView
        let window: NSWindow
        var requests: [String] = []

        init() throws {
            _ = NSApplication.shared
            root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            let workspace = root.appendingPathComponent("稿件")
            file = workspace.appendingPathComponent("示例.md")
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            try Data(source.utf8).write(to: file)
            defaults = try #require(UserDefaults(suiteName: name))
            model = AppModel(applicationSupport: root.appendingPathComponent("Support"), userDefaults: defaults,
                             restorePreviousWorkspace: false, monitorExternalChanges: false)
            model.polisher = { _, _ in
                Issue.record("挂载时不应调用改稿")
                return original
            }
            try #require(model.openWorkspace(workspace))
            model.openFile(WorkspaceFile(url: file))
            try #require(model.tabs.count == 1)
            let host = NSHostingView(rootView: ContentView().environmentObject(model).frame(width: 900, height: 600))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            var stack: [NSView] = [host]
            var found: MarkdownNSTextView?
            while let item = stack.popLast() {
                if let textView = item as? MarkdownNSTextView {
                    found = textView
                    break
                }
                stack.append(contentsOf: item.subviews)
            }
            editor = try #require(found)
            try #require(window.makeFirstResponder(editor))
            model.polisher = { [weak self] text, rules in
                self?.requests.append(text)
                #expect(rules.isEmpty)
                return suggestion
            }
        }

        func close() {
            _ = model.prepareForTermination()
            window.close()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }

        var samples: [VoiceSample] { model.writingStyle.samples(for: model.tabs[0]) }

        func request() async throws {
            editor.setSelectedRange(range)
            model.startPolish(in: editor)
            let task = try #require(model.polishTask)
            #expect(model.polishPresentation?.phase == .loading)
            await task.value
            window.contentView?.layoutSubtreeIfNeeded()
            try #require(model.polishPresentation?.phase == .suggestion(suggestion))
            #expect(window.firstResponder === editor)
        }
    }

    @Test("只有主动调用才发送选区，预览不落笔，采纳可用原生撤销")
    func explicitSelectionOnly() async throws {
        let f = try Fixture()
        defer { f.close() }
        f.editor.setSelectedRange(NSRange())
        f.model.startPolish(in: f.editor)
        #expect(f.model.polishTask == nil)
        f.editor.setSelectedRange(Self.range)
        await Task.yield()
        #expect(f.requests.isEmpty && f.model.polishPresentation == nil)
        try await f.request()
        #expect(f.requests == [Self.original])
        #expect(f.editor.string == Self.source)
        #expect(!f.model.tabs[0].isDirty && f.samples.isEmpty)
        #expect(try Data(contentsOf: f.file) == Data(Self.source.utf8))
        f.model.acceptPolish()
        #expect(f.editor.string == Self.source.replacingOccurrences(of: Self.original, with: Self.suggestion))
        #expect(f.model.tabs[0].buffer.text == f.editor.string)
        #expect(f.model.polishPresentation == nil)
        #expect(f.samples == [VoiceSample(original: Self.original, suggestion: Self.suggestion,
                                          final: Self.suggestion, edited: false)])
        let undo = try #require(f.editor.undoManager)
        undo.undo()
        f.editor.didChangeText()
        #expect(f.editor.string == Self.source && f.model.tabs[0].buffer.text == Self.source)
        #expect(f.samples.isEmpty)
        #expect(f.requests.count == 1)
    }

    @Test("采纳后亲手修改，原句、建议和保留的文字可分辨")
    func manualChangeAfterAccept() async throws {
        let f = try Fixture()
        defer { f.close() }
        try await f.request()
        f.model.acceptPolish()
        let position = (f.editor.string as NSString).range(of: "琢磨").location
        let caret = NSRange(location: position, length: 0)
        f.editor.setSelectedRange(caret)
        f.editor.insertText("咱们", replacementRange: caret)
        let manual = "这事儿值得咱们琢磨。"
        #expect(f.samples == [VoiceSample(original: Self.original, suggestion: Self.suggestion,
                                          final: manual, edited: true)])
        f.model.saveSelectedNow()
        let saved = try String(contentsOf: f.file, encoding: .utf8)
        #expect(saved == Self.source.replacingOccurrences(of: Self.original, with: manual))
        #expect(f.requests == [Self.original])
    }

    @Test("晚到的结果不能覆盖已移动的选区，即使又选回同一句")
    func lateResult() async throws {
        let f = try Fixture()
        defer { f.close() }
        f.model.polisher = { [editor = f.editor] _, _ in
            editor.setSelectedRange(NSRange())
            editor.setSelectedRange(Self.range)
            return Self.suggestion
        }
        f.editor.setSelectedRange(Self.range)
        f.model.startPolish(in: f.editor)
        let task = try #require(f.model.polishTask)
        await task.value
        #expect(f.model.polishPresentation == nil)
        f.model.acceptPolish()
        #expect(f.editor.string == Self.source && f.samples.isEmpty)
    }

    @Test("保留原句或切换同文稿件后，不能误采纳旧建议")
    func dismissAndSwitchDocuments() async throws {
        let f = try Fixture()
        defer { f.close() }
        try await f.request()
        f.model.cancelPolish()
        f.model.acceptPolish()
        #expect(f.editor.string == Self.source && f.samples.isEmpty)
        try await f.request()
        let other = f.file.deletingLastPathComponent().appendingPathComponent("同文.md")
        try Data(Self.source.utf8).write(to: other)
        f.model.openFile(WorkspaceFile(url: other))
        try #require(f.model.tabs.count == 2)
        #expect(f.model.polishPresentation == nil)
        f.model.acceptPolish()
        #expect(f.model.tabs.allSatisfy { $0.buffer.text == Self.source && !$0.isDirty })
        #expect(f.requests == [Self.original, Self.original])
    }

    @Test("用户继续写字后，之前的建议不能覆盖新字")
    func typedAfterPreview() async throws {
        let f = try Fixture()
        defer { f.close() }
        try await f.request()
        f.editor.insertText("我的改法。", replacementRange: Self.range)
        f.model.acceptPolish()
        #expect(f.model.polishPresentation == nil)
        #expect(f.editor.string == Self.source.replacingOccurrences(of: Self.original, with: "我的改法。"))
        #expect(f.model.tabs[0].buffer.text == f.editor.string)
        #expect(f.requests.count == 1)
    }

    @Test("磁盘已有其他版本时保留外部改动，编辑器也不应用旧建议")
    func changedOnDisk() async throws {
        let f = try Fixture()
        defer { f.close() }
        try await f.request()
        let external = Data("另一编辑器写入的内容。".utf8)
        try external.write(to: f.file, options: .atomic)
        f.model.acceptPolish()
        #expect(f.editor.string == Self.source && !f.model.tabs[0].isDirty)
        #expect(f.model.polishPresentation == nil && f.samples.isEmpty)
        #expect(try Data(contentsOf: f.file) == external)
    }
}
