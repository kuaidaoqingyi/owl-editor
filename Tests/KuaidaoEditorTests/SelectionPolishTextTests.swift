import AppKit
import SwiftUI
import Testing
@testable import KuaidaoEditor

@MainActor
@Suite("选区轻改与原生编辑", .serialized)
struct SelectionPolishTextTests {
    private static let source = "🌙 开头\n\n这句话我琢磨了一路。\n\n末段"
    private static let original = "我琢磨了一路"
    private static let replacement = "特别值得我们琢磨"

    @MainActor
    private final class Editor {
        let id = UUID()
        let range = (source as NSString).range(of: original)
        var text = source
        var selection = NSRange()
        var changes: [(UUID, NSRange, Int, EditorChangeOrigin)] = []
        var requests = 0
        let window: NSWindow
        let view: MarkdownNSTextView
        let coordinator: MarkdownTextView.Coordinator

        init() {
            _ = NSApplication.shared
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
            view = MarkdownNSTextView(usingTextLayoutManager: true)
            coordinator = MarkdownTextView.Coordinator(
                documentID: id, text: .constant(source), selection: .constant(range),
                onCompositionChanged: { _, _ in }
            )
            window.contentView = view
            view.string = text
            view.isRichText = false
            view.allowsUndo = true
            view.delegate = coordinator
            coordinator.textView = view
            coordinator.text = Binding(get: { [unowned self] in text }, set: { [unowned self] in text = $0 })
            coordinator.selection = Binding(get: { [unowned self] in selection }, set: { [unowned self] in selection = $0 })
            coordinator.onEditorChange = { [weak self] in self?.changes.append(($0, $1, $2, $3)) }
            view.onPolish = { [weak self] in self?.requests += 1 }
            NotificationCenter.default.addObserver(
                coordinator, selector: #selector(MarkdownTextView.Coordinator.storageDidChange),
                name: NSTextStorage.didProcessEditingNotification, object: view.textStorage
            )
            coordinator.adoptUndoManager(for: view, leaving: nil, entering: text)
            _ = window.makeFirstResponder(view)
            view.setSelectedRange(range)
            view.layoutSubtreeIfNeeded()
            view.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }

        func apply() -> Bool {
            view.applyPolish(documentID: id, range: range, original: original, replacement: replacement)
        }
    }

    @Test("替换只改所选文字，原生撤销和重做不会算成亲手改写")
    func nativeUndo() throws {
        let editor = Editor()
        let view = editor.view
        let manager = try #require(view.undoManager)
        let newText = Self.source.replacingOccurrences(of: Self.original, with: Self.replacement)
        #expect(editor.apply())
        #expect(editor.text == newText)
        #expect(editor.selection == NSRange(location: editor.range.location + Self.replacement.utf16.count, length: 0))
        #expect(!editor.apply())
        manager.undo()
        view.didChangeText()
        #expect(editor.text == Self.source)
        manager.redo()
        view.didChangeText()
        #expect(editor.text == newText)
        #expect(editor.changes.map(\.3) == [.polish, .undoRedo, .undoRedo])
        let first = try #require(editor.changes.first)
        #expect(first.0 == editor.id && first.1 == editor.range && first.2 == Self.replacement.utf16.count)
    }

    @Test("错稿、原文已变、选区变动、焦点转移或正在切换标签时拒绝替换")
    func staleTarget() {
        let editor = Editor()
        let view = editor.view
        #expect(!view.canPolish(documentID: UUID(), range: editor.range, original: Self.original))
        #expect(!view.canPolish(documentID: editor.id, range: editor.range, original: "我琢磨了很久"))
        view.setSelectedRange(NSRange())
        #expect(!editor.apply())
        view.setSelectedRange(editor.range)
        editor.coordinator.pendingDocumentID = UUID()
        #expect(!editor.apply())
        editor.coordinator.cancelDocumentTransition()
        _ = editor.window.makeFirstResponder(nil)
        #expect(!editor.apply())
        #expect(editor.text == Self.source && editor.changes.isEmpty && editor.requests == 0)
    }

    @Test("右键只为已有选区提供操作，显示菜单和更改选区不会擅自请求")
    func contextMenu() throws {
        let editor = Editor()
        let view = editor.view
        let rect = view.firstRect(forCharacterRange: editor.range, actualRange: nil)
        let point = editor.window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: editor.window.windowNumber, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 1
        ))
        let menu = try #require(view.menu(for: event))
        menu.update()
        let item = try #require(menu.item(withTitle: "顺一下"))
        #expect(item.isEnabled)
        let action = try #require(item.action)
        #expect(view.menu(for: event)?.items.filter { $0.title == "顺一下" }.count == 1)
        #expect(editor.requests == 0)
        NSApp.sendAction(action, to: item.target, from: item)
        #expect(editor.requests == 1)
        editor.coordinator.documentID = UUID()
        NSApp.sendAction(action, to: item.target, from: item)
        #expect(editor.requests == 1)
        editor.coordinator.documentID = editor.id
        view.setSelectedRange(NSRange())
        NSApp.sendAction(action, to: item.target, from: item)
        #expect(editor.requests == 1)
        #expect(view.menu(for: event)?.item(withTitle: "顺一下") == nil)
    }

    @Test("中文组字阶段无建议、无手改，提交只汇报一次真实选区")
    func committedChanges() throws {
        let editor = Editor()
        let view = editor.view
        view.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: editor.range)
        view.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0), replacementRange: view.markedRange())
        view.didChangeText()
        #expect(view.hasMarkedText() && !editor.apply())
        #expect(editor.changes.isEmpty)
        view.insertText("中文", replacementRange: view.markedRange())
        #expect(editor.changes.count == 1)
        let edit = try #require(editor.changes.first)
        #expect(edit.1 == editor.range && edit.2 == 2 && edit.3 == .typing)
        #expect(editor.requests == 0)
    }

    @Test("采纳后继续手改，两个来源分开，普通输入不会触发建议")
    func editAfterAccept() throws {
        let editor = Editor()
        #expect(editor.apply())
        let view = editor.view
        let insertion = view.selectedRange()
        view.insertText("一下", replacementRange: insertion)
        #expect(editor.changes.map(\.3) == [.polish, .typing])
        let last = try #require(editor.changes.last)
        #expect(last.1 == insertion && last.2 == 2)
        #expect(editor.text.contains("我们琢磨一下。"))
        #expect(editor.requests == 0)
    }

    @Test("粘贴文字不归作独立手改")
    func pasteIsNotTyping() {
        let editor = Editor()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("粘贴一段", forType: .string)
        #expect(editor.view.readSelection(from: pasteboard, type: .string))
        #expect(editor.changes.map(\.3) == [.other])
        #expect(editor.text.contains("粘贴一段"))
    }
}
