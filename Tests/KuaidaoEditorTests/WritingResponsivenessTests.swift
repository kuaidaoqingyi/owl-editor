import AppKit
import Combine
import KuaidaoCore
import SwiftUI
import Testing
@testable import KuaidaoEditor

@MainActor
@Suite(.serialized)
struct WritingResponsivenessTests {
    private func makeEditor(_ model: AppModel) throws -> (NSWindow, NSView, MarkdownNSTextView) {
        let host = NSHostingView(rootView: ContentView(columnVisibility: .all)
            .environmentObject(model).frame(width: 1200, height: 800))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        var views: [NSView] = [host]
        var editor: MarkdownNSTextView?
        while let view = views.popLast() {
            if let text = view as? MarkdownNSTextView { editor = text; break }
            views.append(contentsOf: view.subviews)
        }
        let view = try #require(editor)
        #expect(window.makeFirstResponder(view))
        return (window, host, view)
    }

    @Test(
        "已启动编辑器的开稿、切稿与模拟中文输入（离屏）",
        .enabled(if: ProcessInfo.processInfo.environment["OWL_PERF"] == "1")
    )
    func editingLatency() async throws {
        _ = NSApplication.shared
        let name = "OwlPerf-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let workspace = root.appendingPathComponent("日更")
        let support = root.appendingPathComponent("ApplicationSupport")
        let defaults = try #require(UserDefaults(suiteName: name))
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let paragraph = "今天我想和你聊一件小事。写到一半，有位朋友提醒我，**原来的数字**还需要核对。我翻出当时的笔记，又看了一遍原文。\n\n"
        let body = String(String(repeating: paragraph, count: 100).prefix(4_994))
        let a = "# 甲稿\n\n" + body
        let b = "# 乙稿\n\n" + body
        let first = workspace.appendingPathComponent("甲.md")
        let second = workspace.appendingPathComponent("乙.md")
        try Data(a.utf8).write(to: first)
        try Data(b.utf8).write(to: second)
        let model = AppModel(
            applicationSupport: support, userDefaults: defaults,
            restorePreviousWorkspace: false, monitorExternalChanges: false
        )
        #expect(model.openWorkspace(workspace))
        model.openFile(WorkspaceFile(url: first))
        let firstID = try #require(model.selectedTabID)
        let (window, host, view) = try makeEditor(model)
        defer { window.close() }
        let clock = ContinuousClock()
        func caret() -> NSRect {
            host.layoutSubtreeIfNeeded()
            return view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
        }
        func ready(_ source: String) async throws -> NSRect {
            let deadline = clock.now + .seconds(3)
            repeat {
                host.layoutSubtreeIfNeeded()
                if view.string == source, view.isEditable, view.window === window {
                    // 把定位光标的下一轮主队列任务也纳入开稿、切稿的耗时。
                    await withCheckedContinuation { resume in
                        DispatchQueue.main.async { resume.resume() }
                    }
                    return caret()
                }
                try await Task.sleep(for: .milliseconds(1))
            } while clock.now < deadline
            Issue.record("切换后三秒内未载入目标正文或编辑器无法接受输入")
            throw CancellationError()
        }

        let cursor = NSRange(location: 412, length: 0)
        _ = try await ready(a)
        view.setSelectedRange(cursor)
        var opened: [Duration] = []
        var switched: [Duration] = []
        for i in 0..<21 {
            let start = clock.now
            model.openFile(WorkspaceFile(url: second))
            let rect = try await ready(b)
            opened.append(clock.now - start)
            #expect(rect.height > 0)
            if i < 20 {
                model.closeTab(try #require(model.selectedTabID))
                _ = try await ready(a)
            }
        }
        let secondID = try #require(model.selectedTabID)
        view.setSelectedRange(cursor)
        var restored = NSRect.zero
        for i in 0..<21 {
            let toFirst = i.isMultiple(of: 2)
            let start = clock.now
            model.selectedTabID = toFirst ? firstID : secondID
            restored = try await ready(toFirst ? a : b)
            switched.append(clock.now - start)
            #expect(view.selectedRange() == cursor)
            #expect(restored.height > 0)
        }
        report("open", opened)
        report("switch", switched)
        let storage = try #require(view.textStorage)
        let bodyStyle = storage.attribute(.paragraphStyle, at: 6, effectiveRange: nil) as? NSParagraphStyle
        let blankStyle = storage.attribute(.paragraphStyle, at: 5, effectiveRange: nil) as? NSParagraphStyle
        #expect(bodyStyle?.headIndent == MarkdownReadingMetrics.syntaxGutterWidth)
        #expect(blankStyle?.minimumLineHeight == MarkdownReadingMetrics.bodyLineHeight)
        var drift: CGFloat = 0
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(10))
            let rect = caret()
            drift = max(drift, abs(rect.minX - restored.minX), abs(rect.minY - restored.minY))
        }
        print("OWL_PERF caret_drift_pt=\(drift) utf16=\(a.utf16.count)")
        #expect(drift < 1)

        var marked: [Duration] = []
        var committed: [Duration] = []
        for _ in 0..<50 {
            let before = model.text(for: firstID)
            let start = clock.now
            view.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            let composing = caret()
            marked.append(clock.now - start)
            #expect(composing.height > 0 && view.hasMarkedText())
            #expect(model.text(for: firstID) == before)
            try await Task.sleep(for: .milliseconds(8))
            let submit = clock.now
            view.insertText("中文", replacementRange: view.markedRange())
            let inserted = caret()
            committed.append(clock.now - submit)
            #expect(inserted.height > 0 && !view.hasMarkedText())
            try await Task.sleep(for: .milliseconds(12))
        }
        report("preedit", marked)
        report("commit", committed)
        let expected = (a as NSString).replacingCharacters(in: cursor, with: String(repeating: "中文", count: 50))
        #expect(view.string == expected)
        #expect(model.text(for: firstID) == expected)
        let recovery = RecoveryStore(rootURL: support.appendingPathComponent("Recovery"))
        #expect(try recovery.load(sourcePath: first.path)?.text == expected)
        model.saveSelectedNow()
        #expect(try Data(contentsOf: first) == Data(expected.utf8))
        #expect(try Data(contentsOf: second) == Data(b.utf8))
        #expect(model.conflict == nil)
        #expect(model.prepareForTermination())
        let reopened = AppModel(
            applicationSupport: support, userDefaults: defaults,
            restorePreviousWorkspace: false, monitorExternalChanges: false
        )
        #expect(reopened.openWorkspace(workspace))
        await reopened.waitForSessionRestoration()
        let selected = try #require(reopened.selectedTabID)
        #expect(reopened.text(for: selected) == expected)
        #expect(reopened.selection(for: selected) == view.selectedRange())
        #expect(reopened.conflict == nil)
    }

    @Test(
        "320 份文件、6 个标签下连续快打与逐键拼音（离屏）",
        .enabled(if: ProcessInfo.processInfo.environment["OWL_PERF"] == "1")
    )
    func largeWorkspaceTypingLatency() async throws {
        _ = NSApplication.shared
        let name = "OwlTyping-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let workspace = root.appendingPathComponent("日更")
        let support = root.appendingPathComponent("ApplicationSupport")
        let defaults = try #require(UserDefaults(suiteName: name))
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let paragraph = "今天我想和你聊一件小事。写到一半，有位朋友提醒我，原来的数字还需要核对。我翻出当时的笔记，又看了一遍原文。"
        let source = String(("# 测试中的一份稿子\n\n" + String(repeating: paragraph + paragraph + "\n\n", count: 50)).prefix(5_000))
        let files = (0..<320).map { WorkspaceFile(url: workspace.appendingPathComponent("广播站一篇稿子的标题-\($0).md")) }
        let model = AppModel(
            applicationSupport: support, userDefaults: defaults,
            restorePreviousWorkspace: false, monitorExternalChanges: false,
            workspaceTreeLoader: WorkspaceTreeLoader { _ in
                let nodes = files.map { WorkspaceNode(url: $0.url, kind: .markdown, children: nil) }
                return WorkspaceTreeSnapshot(nodes: nodes, files: files)
            }
        )
        try #require(model.openWorkspace(workspace))
        for file in files.prefix(6) {
            try Data(source.utf8).write(to: file.url)
            model.openFile(file)
        }
        let tabID = try #require(model.selectedTabID)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while model.fileTree.isEmpty && clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(model.fileTree.count == 320 && model.tabs.count == 6)
        let (window, host, view) = try makeEditor(model)
        defer { window.close() }
        var cursor = NSRange(location: source.utf16.count - 72, length: 0)
        var expected = source
        view.setSelectedRange(cursor)
        view.scrollRangeToVisible(cursor)
        var notifications = 0
        let subscription = model.objectWillChange.sink { _ in notifications += 1 }
        defer { subscription.cancel() }
        let recovery = RecoveryStore(rootURL: support.appendingPathComponent("Recovery"))
        let keyCount = 48
        for gap in [16, 52] {
            for mode in ["ascii", "ime"] {
                try await Task.sleep(for: .milliseconds(250))
                host.layoutSubtreeIfNeeded()
                notifications = 0
                var frames: [Duration] = []
                var delivery: [Duration] = []
                // 固定到达时间，上一键占用主线程的时间也会计入下一键排队。
                let first = clock.now
                for key in 0..<keyCount {
                    let due = first + .milliseconds(key * gap)
                    if clock.now < due { try await clock.sleep(until: due) }
                    let composing = mode == "ime" && key % 6 != 5
                    let committed = mode == "ascii" ? "a" : "中文"
                    let start = clock.now
                    if composing {
                        let pinyin = String("zhong".prefix(key % 6 + 1))
                        let replacement = view.hasMarkedText() ? view.markedRange() : NSRange(location: NSNotFound, length: 0)
                        view.setMarkedText(pinyin, selectedRange: NSRange(location: pinyin.utf16.count, length: 0),
                                           replacementRange: replacement)
                    } else {
                        view.insertText(committed, replacementRange: mode == "ascii" ? view.selectedRange() : view.markedRange())
                    }
                    host.layoutSubtreeIfNeeded()
                    let rect = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
                    view.displayIfNeeded()
                    CATransaction.flush()
                    let end = clock.now
                    frames.append(end - start)
                    delivery.append(end - due)
                    #expect(rect.height > 0 && view.hasMarkedText() == composing)
                    if !composing {
                        expected = (expected as NSString).replacingCharacters(in: cursor, with: committed)
                        cursor.location += committed.utf16.count
                        #expect(view.selectedRange() == cursor)
                    }
                    #expect(model.text(for: tabID) == expected)
                    #expect(model.selection(for: tabID) == cursor)
                    await Task.yield()
                }
                let tag = "large_\(mode)_\(gap)ms"
                report("\(tag)_frame", frames)
                report("\(tag)_queued_frame", delivery)
                print("OWL_PERF \(tag) notifications=\(notifications)")
                #expect(notifications < keyCount)
                #expect(view.string == expected)
                #expect(try recovery.load(sourcePath: files[5].url.path)?.text == expected)
            }
        }
        #expect(model.prepareForTermination())
        #expect(try String(contentsOf: files[5].url, encoding: .utf8) == expected)
    }

    private func report(_ operation: String, _ samples: [Duration]) {
        let times = samples.sorted().map {
            Double($0.components.seconds) * 1_000 + Double($0.components.attoseconds) / 1e15
        }
        let p95 = Int(ceil(Double(times.count) * 0.95)) - 1
        let median = (times[(times.count - 1) / 2] + times[times.count / 2]) / 2
        print("OWL_PERF \(operation) n=\(times.count) " + String(format: "median_ms=%.3f p95_ms=%.3f", median, times[p95]))
    }
}
