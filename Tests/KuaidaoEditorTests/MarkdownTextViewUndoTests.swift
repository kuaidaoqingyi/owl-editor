import AppKit
import KuaidaoCore
import SwiftUI
import Testing
@testable import KuaidaoEditor

@Suite("Markdown 编辑器撤销隔离", .serialized)
@MainActor
struct MarkdownTextViewUndoTests {
    @Test("恢复写作位置前已定好缩进和空行，首屏不再重排")
    func firstFrameIncludesReadingLayout() async throws {
        let source = "# 稿件\n\n" + String(repeating: "这是一段用来检查打开和切换稿件时正文位置的文字。\n\n", count: 180)
        for width in [CGFloat(540), 960] {
            let state = EditorHarnessState(documentID: UUID(), text: source)
            state.selection = NSRange(location: 412, length: 0)
            let mounted = try await mountEditor(state: state, width: width, waitForLayout: false)
            let view = mounted.textView
            let storage = try #require(view.textStorage)
            let body = storage.attribute(.paragraphStyle, at: 6, effectiveRange: nil) as? NSParagraphStyle
            let blank = storage.attribute(.paragraphStyle, at: 5, effectiveRange: nil) as? NSParagraphStyle
            #expect(body?.headIndent == MarkdownReadingMetrics.syntaxGutterWidth)
            #expect(blank?.minimumLineHeight == MarkdownReadingMetrics.bodyLineHeight)
            let edits = ThreadSafeCounter()
            let observer = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: .main
            ) { _ in edits.increment() }
            defer { NotificationCenter.default.removeObserver(observer) }
            await settleUI()
            #expect(edits.value == 0)
            #expect(view.selectedRange() == NSRange(location: 412, length: 0))
            #expect(view.string == source)
        }
    }

    @Test("换段只改变前后语法标记，改正文保留其他段落的属性")
    func selectionAndTypingDoNotRestyleUnchangedParagraphs() async throws {
        let source = "# 第一段\n\n第二段 **重点**\n\n第三段"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        let mounted = try await mountEditor(state: state)
        let view = mounted.textView
        let storage = try #require(view.textStorage)
        let key = NSAttributedString.Key("unrelatedParagraph")
        storage.addAttribute(key, value: "保留", range: (source as NSString).range(of: "第三段"))
        let marker = (source as NSString).range(of: "**").location
        view.setSelectedRange(NSRange(location: marker + 2, length: 0))
        await settleUI()
        #expect(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .clear)
        #expect(storage.attribute(.foregroundColor, at: marker, effectiveRange: nil) as? NSColor == .tertiaryLabelColor)
        #expect(storage.attribute(key, at: storage.length - 1, effectiveRange: nil) as? String == "保留")
        view.insertText("新", replacementRange: view.selectedRange())
        await settleUI()
        #expect(view.string.contains("**新重点**"))
        #expect(storage.attribute(key, at: storage.length - 1, effectiveRange: nil) as? String == "保留")
    }

    @Test("长稿从末尾恢复不重刷前文，切稿后的光标与标题不受上一稿的后台解析影响")
    func longDocumentStartsNearCaretAndDiscardsObsoleteProjection() async throws {
        let source = "# 开头\n\n" + String(repeating: "中文段落。\n\n", count: 4_000) + "## 恢复位置"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        state.selection = NSRange(location: source.utf16.count, length: 0)
        let mounted = try await mountEditor(state: state, waitForLayout: false)
        let view = mounted.textView
        let storage = try #require(view.textStorage)
        let endFont = storage.attribute(.font, at: storage.length - 1, effectiveRange: nil) as? NSFont
        let startFont = storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont
        #expect(endFont?.pointSize == MarkdownReadingMetrics.headingSizes[1])
        #expect(startFont?.pointSize != MarkdownReadingMetrics.headingSizes[0])

        let next = "第一段\n\n### 新标题"
        let caret = NSRange(location: next.utf16.count, length: 0)
        state.documentID = UUID()
        state.text = next
        state.selection = caret
        await settleUI(milliseconds: 250)
        #expect(view.string == next)
        #expect(view.selectedRange() == caret)
        let newFont = storage.attribute(.font, at: storage.length - 1, effectiveRange: nil) as? NSFont
        #expect(newFont?.pointSize == MarkdownReadingMetrics.headingSizes[2])
    }

    @Test("正文已继承正确样式时，停笔后不再写入文字属性")
    func plainTypingAvoidsRedundantAttributeEdits() async throws {
        let state = EditorHarnessState(documentID: UUID(), text: "今天聊件小事。")
        let mounted = try await mountEditor(state: state)
        let view = mounted.textView
        let storage = try #require(view.textStorage)
        view.insertText("咱们", replacementRange: NSRange(location: 2, length: 0))
        let edits = ThreadSafeCounter()
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: .main
        ) { _ in edits.increment() }
        defer { NotificationCenter.default.removeObserver(observer) }
        await settleUI()
        #expect(state.text == "今天咱们聊件小事。")
        #expect(edits.value == 0)
    }

    @Test("删掉标题标记后清除整段残留样式")
    func plainTextAfterRemovingHeading() async throws {
        let state = EditorHarnessState(documentID: UUID(), text: "# 刚才的标题")
        let mounted = try await mountEditor(state: state)
        let view = mounted.textView
        let storage = try #require(view.textStorage)
        view.insertText("", replacementRange: NSRange(location: 0, length: 2))
        await settleUI()
        #expect(state.text == "刚才的标题")
        #expect(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == KuaidaoEditorAppearance.bodyFont())
        #expect(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == KuaidaoEditorAppearance.ink)
    }

    @Test("连续编辑中即使一处替换回相同文本，也要恢复该处样式")
    func identicalReplacementStillRefreshesItsAttributes() async throws {
        let source = "# 旧标题\n\n中间一段\n\n结尾"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        let mounted = try await mountEditor(state: state)
        let view = mounted.textView
        let storage = try #require(view.textStorage)
        storage.replaceCharacters(
            in: (source as NSString).range(of: "旧标题"),
            with: NSAttributedString(string: "旧标题")
        )
        view.didChangeText()
        view.insertText("。", replacementRange: NSRange(location: storage.length, length: 0))
        await settleUI()
        let heading = storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont
        #expect(heading?.pointSize == MarkdownReadingMetrics.headingSizes[0])
        #expect(view.string == source + "。")
    }

    @Test("长稿跳转到未看过的段落后，不再修改正文属性或挪动阅读位置")
    func longJumpDoesNotReflowAfterScrolling() async throws {
        let source = String(repeating: "这是一段用来检查打开和切换稿件时正文位置的文字。\n\n", count: 1_000)
        let state = EditorHarnessState(documentID: UUID(), text: source)
        let mounted = try await mountEditor(state: state, width: 540)
        let view = mounted.textView
        let storage = try #require(view.textStorage)
        let edits = ThreadSafeCounter()
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: .main
        ) { _ in edits.increment() }
        defer { NotificationCenter.default.removeObserver(observer) }
        let target = NSRange(location: storage.length / 2, length: 0)
        view.scrollRangeToVisible(target)
        await settleUI(milliseconds: 15)
        let initial = view.firstRect(forCharacterRange: target, actualRange: nil)
        await settleUI(milliseconds: 160)
        let settled = view.firstRect(forCharacterRange: target, actualRange: nil)
        #expect(edits.value == 0)
        #expect(abs(initial.minX - settled.minX) < 1)
        #expect(abs(initial.minY - settled.minY) < 2)
        #expect(view.string == source)
    }

    @Test("宽窗口中的实际正文保持约 50 个中文字并居中")
    func wideEditorAppliesPreferredReadingMeasure() async throws {
        let state = EditorHarnessState(documentID: UUID(), text: "一段用于检查阅读宽度的正文")
        let mounted = try await mountEditor(state: state, width: 1_400)
        let scrollView = try #require(mounted.textView.enclosingScrollView)
        let viewportWidth = scrollView.contentView.bounds.width
        let storage = try #require(mounted.textView.textStorage)
        let paragraphStyle = try #require(
            storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        )
        let inset = mounted.textView.textContainerInset.width + paragraphStyle.headIndent
        let textWidth = viewportWidth - inset * 2

        #expect(abs(inset - MarkdownReadingMetrics.horizontalInset(for: viewportWidth)) < 1)
        #expect(abs(textWidth - MarkdownReadingMetrics.preferredTextWidth) < 2)
        #expect(paragraphStyle.tailIndent == -paragraphStyle.headIndent)
        #expect(mounted.textView.textContainerInset.height == MarkdownReadingMetrics.verticalInset)
    }

    @Test("写作区实测每行 50 个全角字，折行及段间空行都按 34.5 点排版")
    func measuredWritingRhythm() async throws {
        let source = "# 稿件标题\n\n" + String(repeating: "字", count: 51) + "\n\n第二段 AI 2026\n第三段"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        let text = source as NSString
        let start = text.range(of: "字").location
        state.selection = NSRange(location: start, length: 0)
        let mounted = try await mountEditor(state: state, width: 1_400)
        let view = mounted.textView
        let storage = try #require(view.textStorage)
        func position(_ offset: Int) -> NSRect {
            view.firstRect(forCharacterRange: NSRange(location: offset, length: 1), actualRange: nil)
        }
        let first = position(start)
        let wrapped = position(start + 50)
        let next = position(text.range(of: "第二段").location)
        let last = position(text.range(of: "第三段").location)
        #expect(abs(first.minY - position(start + 49).minY) < 1)
        #expect(abs(first.minX - wrapped.minX) < 1)
        #expect(abs(first.minY - wrapped.minY - 34.5) < 1)
        #expect(abs(wrapped.minY - next.minY - 69) < 1)
        #expect(abs(next.minY - last.minY - 34.5) < 1)
        #expect(view.textLayoutManager != nil)
        #expect(view.backgroundColor == KuaidaoEditorAppearance.paper)
        #expect(storage.attribute(.foregroundColor, at: 2, effectiveRange: nil) as? NSColor == KuaidaoEditorAppearance.heading)
        #expect(storage.attribute(.foregroundColor, at: start, effectiveRange: nil) as? NSColor == KuaidaoEditorAppearance.ink)

        // 首次恢复选区，不挪光标，第二个折行的留白也应已有底色。
        let rect = view.convert(mounted.window.convertFromScreen(wrapped), from: nil)
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let y = Int(rect.midY * CGFloat(image.pixelsHigh) / view.bounds.height)
        let pixel = try #require(image.colorAt(x: image.pixelsWide / 2, y: y)?.usingColorSpace(.sRGB))
        let margin = try #require(image.colorAt(x: 4, y: y)?.usingColorSpace(.sRGB))
        #expect((0.03...0.10).contains(pixel.redComponent - margin.redComponent))
        #expect(view.string.utf8.elementsEqual(source.utf8))
    }

    @Test("源空行完整保留一行，不压缩也不改原文")
    func blankMarkdownLineKeepsFullHeight() async throws {
        let source = "甲段\n\n乙段"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        let mounted = try await mountEditor(state: state)
        let storage = try #require(mounted.textView.textStorage)
        let separator = (source as NSString).range(of: "\n\n")
        let blankLineLocation = separator.location + 1
        let normalStyle = try #require(
            storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
                as? NSParagraphStyle
        )
        let blankStyle = try #require(
            storage.attribute(.paragraphStyle, at: blankLineLocation, effectiveRange: nil)
                as? NSParagraphStyle
        )

        #expect(mounted.textView.string == source)
        #expect(state.text == source)
        #expect(normalStyle.paragraphSpacing == 0)
        #expect(blankStyle.minimumLineHeight == MarkdownReadingMetrics.bodyLineHeight)
        #expect(blankStyle.maximumLineHeight == 0)
        // 段间留白由源空行提供，正文和空行均不另加段后距。
        #expect(blankStyle.paragraphSpacing == 0)
    }

    @Test("标题上下保留源空行但不叠加标题段距")
    func headingUsesOnlySourceBlankLineSpacing() async throws {
        let source = "正文甲\n\n## 二级标题\n\n正文乙"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        let mounted = try await mountEditor(state: state)
        let storage = try #require(mounted.textView.textStorage)
        let headingLocation = (source as NSString).range(of: "## 二级标题").location
        let headingStyle = try #require(
            storage.attribute(.paragraphStyle, at: headingLocation, effectiveRange: nil)
                as? NSParagraphStyle
        )

        #expect(headingStyle.paragraphSpacingBefore == 0)
        #expect(headingStyle.paragraphSpacing == 0)
        #expect(mounted.textView.string == source)
        #expect(state.text == source)
    }

    @Test("光标停在文末空行时上一个标题不会被当成活动段落")
    func trailingNewlineDoesNotActivatePrecedingHeading() async throws {
        let source = "## 二级标题\n"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        state.selection = NSRange(location: (source as NSString).length, length: 0)
        let mounted = try await mountEditor(state: state)
        let storage = try #require(mounted.textView.textStorage)
        let headingFont = try #require(
            storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        )
        let headingStyle = try #require(
            storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
                as? NSParagraphStyle
        )
        let markerWidth = ("## " as NSString).size(withAttributes: [.font: headingFont]).width

        // 改动前 activeParagraphRange 里的 length - 1 会把活动段落退回标题那一行，
        // 于是标题的悬挂缩进被撤掉、# 冒出来——在标题下面敲个回车，标题自己横向跳。
        #expect(abs(headingStyle.firstLineHeadIndent + markerWidth - MarkdownReadingMetrics.syntaxGutterWidth) < 1)
        #expect(mounted.textView.string == source)
        #expect(state.text == source)
    }

    @Test("围栏代码内的空行保持正常行高")
    func fencedCodeBlankLineKeepsNormalHeight() async throws {
        let source = "```text\n甲\n\n乙\n```"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        let mounted = try await mountEditor(state: state)
        let storage = try #require(mounted.textView.textStorage)
        let blankLineLocation = (source as NSString).range(of: "\n\n").location + 1
        let blankStyle = try #require(
            storage.attribute(.paragraphStyle, at: blankLineLocation, effectiveRange: nil)
                as? NSParagraphStyle
        )

        #expect(blankStyle.maximumLineHeight == 0)
        #expect(mounted.textView.string == source)
        #expect(state.text == source)
    }

    @Test("隐藏的标题 marker 悬挂在正文左侧")
    func hiddenHeadingMarkerUsesHangingIndent() async throws {
        let source = "## 二级标题\n\n正文"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        state.selection = NSRange(location: (source as NSString).length, length: 0)
        let mounted = try await mountEditor(state: state)
        let storage = try #require(mounted.textView.textStorage)
        let headingFont = try #require(
            storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        )
        let headingStyle = try #require(
            storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
                as? NSParagraphStyle
        )
        let markerWidth = ("## " as NSString).size(withAttributes: [.font: headingFont]).width

        #expect(abs(headingStyle.firstLineHeadIndent + markerWidth - MarkdownReadingMetrics.syntaxGutterWidth) < 1)
        #expect(mounted.textView.string == source)
        #expect(state.text == source)
    }

    @Test("当前标题的 marker 在窄窗口内保持完整可见")
    func activeHeadingMarkerDoesNotHangOutsideInset() async throws {
        let source = "###### 六级标题"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        let mounted = try await mountEditor(state: state, width: 640)
        let storage = try #require(mounted.textView.textStorage)
        let headingStyle = try #require(
            storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
                as? NSParagraphStyle
        )
        let markerFont = try #require(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let prefixWidth = ("###### " as NSString).size(withAttributes: [.font: markerFont]).width

        #expect(markerFont.pointSize == 11)
        #expect(abs(headingStyle.firstLineHeadIndent + prefixWidth - MarkdownReadingMetrics.syntaxGutterWidth) < 1)
        #expect(mounted.textView.textContainerInset.width + headingStyle.firstLineHeadIndent >= 0)
        #expect(mounted.textView.textContainerInset.width + headingStyle.headIndent == 48)
        #expect(mounted.textView.string == source)
        #expect(state.text == source)
    }

    @Test("苹方正文与标题采用明确字号和字重，标题聚焦不改变布局")
    func explicitFontFacesAndStableHeadingLayout() async throws {
        let source = "正文\n\n" + (1...6)
            .map { "\(String(repeating: "#", count: $0)) 标题\($0)" }
            .joined(separator: "\n\n") + "\n\n结尾"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        state.selection = NSRange(location: (source as NSString).length, length: 0)
        // firstRect 只返回视口内的位置，六级标题及其间的空行要同时可见。
        let mounted = try await mountEditor(state: state, width: 640, height: 660)
        let textView = mounted.textView
        let storage = try #require(textView.textStorage)
        let bodyFont = try #require(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(bodyFont.fontName == "PingFangSC-Regular")
        #expect(bodyFont.pointSize == 23)
        let bodyRect = textView.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
        let documentRect = mounted.window.convertToScreen(textView.convert(textView.bounds, to: nil))

        for level in 1...6 {
            let prefix = String(repeating: "#", count: level) + " "
            let headingRange = (source as NSString).range(of: "\(prefix)标题\(level)")
            let contentLocation = headingRange.location + (prefix as NSString).length
            let prefixRange = NSRange(location: headingRange.location, length: (prefix as NSString).length)
            let contentRange = NSRange(location: contentLocation, length: 1)
            let markerFont = try #require(
                storage.attribute(.font, at: headingRange.location, effectiveRange: nil) as? NSFont
            )
            let headingFont = try #require(
                storage.attribute(.font, at: contentLocation, effectiveRange: nil) as? NSFont
            )
            let headingStyle = try #require(
                storage.attribute(.paragraphStyle, at: headingRange.location, effectiveRange: nil)
                    as? NSParagraphStyle
            )
            let prefixWidth = (prefix as NSString).size(withAttributes: [.font: markerFont]).width
            #expect(markerFont.pointSize == 11)
            #expect(!markerFont.fontDescriptor.symbolicTraits.contains(.bold))
            #expect(headingFont.fontName == (level <= 2 ? "PingFangSC-Semibold" : "PingFangSC-Medium"))
            #expect(headingFont.pointSize == MarkdownReadingMetrics.headingSizes[level - 1])
            #expect(abs(headingStyle.firstLineHeadIndent + prefixWidth - MarkdownReadingMetrics.syntaxGutterWidth) < 1)

            let inactivePrefixRect = textView.firstRect(forCharacterRange: prefixRange, actualRange: nil)
            let inactiveContentRect = textView.firstRect(forCharacterRange: contentRange, actualRange: nil)
            #expect(inactivePrefixRect.width > 0)
            #expect(inactivePrefixRect.minX >= documentRect.minX)
            #expect(abs(inactiveContentRect.minX - bodyRect.minX) < 1)

            textView.setSelectedRange(NSRange(location: contentLocation, length: 0))
            await settleUI()

            let activeStyle = try #require(
                storage.attribute(.paragraphStyle, at: headingRange.location, effectiveRange: nil)
                    as? NSParagraphStyle
            )
            let activeFont = try #require(
                storage.attribute(.font, at: contentLocation, effectiveRange: nil) as? NSFont
            )
            let activePrefixRect = textView.firstRect(forCharacterRange: prefixRange, actualRange: nil)
            let activeContentRect = textView.firstRect(forCharacterRange: contentRange, actualRange: nil)
            #expect(activeStyle.firstLineHeadIndent == headingStyle.firstLineHeadIndent)
            #expect(activeFont == headingFont)
            #expect(activePrefixRect == inactivePrefixRect)
            #expect(activeContentRect == inactiveContentRect)
            #expect(textView.selectedRange() == NSRange(location: contentLocation, length: 0))
            #expect(textView.string == source)
            #expect(state.text == source)
        }
    }

    @Test("正文、代码和长标题续行保持相同的有效左右边距")
    func paragraphsAndWrappedHeadingShareReadingMargins() async throws {
        let longHeading = String(repeating: "长标题", count: 40)
        let source = "正文\n\n## \(longHeading)\n\n```swift\nlet value = 1\n```"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        let mounted = try await mountEditor(state: state, width: 640)
        let textView = mounted.textView
        let storage = try #require(textView.textStorage)
        let sourceText = source as NSString
        let headingRange = sourceText.range(of: longHeading)
        let codeRange = sourceText.range(of: "let value = 1")
        let bodyRect = textView.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
        let codeRect = textView.firstRect(
            forCharacterRange: NSRange(location: codeRange.location, length: 1), actualRange: nil
        )
        var firstLineRange = NSRange(location: NSNotFound, length: 0)
        let headingRect = textView.firstRect(forCharacterRange: headingRange, actualRange: &firstLineRange)
        #expect(firstLineRange.length > 0)
        #expect(firstLineRange.length < headingRange.length)
        let continuationRect = textView.firstRect(
            forCharacterRange: NSRange(location: NSMaxRange(firstLineRange), length: 1), actualRange: nil
        )

        for location in [0, headingRange.location, codeRange.location] {
            let style = try #require(
                storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
            )
            #expect(style.headIndent == MarkdownReadingMetrics.syntaxGutterWidth)
            #expect(style.tailIndent == -MarkdownReadingMetrics.syntaxGutterWidth)
            #expect(textView.textContainerInset.width + style.headIndent == 48)
        }
        #expect(abs(headingRect.minX - bodyRect.minX) < 1)
        #expect(abs(continuationRect.minX - bodyRect.minX) < 1)
        #expect(abs(codeRect.minX - bodyRect.minX) < 1)
        #expect(textView.string == source)
        #expect(state.text == source)
    }

    @Test("连续缩放更新阅读宽度且不改正文、选区或撤销")
    func resizingEditorPreservesEditingState() async throws {
        let originalText = Array(repeating: "一段用于检查缩放稳定性的正文", count: 80)
            .joined(separator: "\n")
        let state = EditorHarnessState(documentID: UUID(), text: originalText)
        let mounted = try await mountEditor(state: state, width: 640)
        let textView = mounted.textView
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        textView.insertText("修改", replacementRange: textView.selectedRange())
        await settleUI()

        let editedText = textView.string
        let editedSelection = textView.selectedRange()
        #expect(textView.undoManager?.canUndo == true)

        state.width = 1_400
        mounted.window.setContentSize(NSSize(width: 1_400, height: 420))
        await settleUI()
        let wideScrollView = try #require(textView.enclosingScrollView)
        #expect(abs(
            textView.textContainerInset.width + MarkdownReadingMetrics.syntaxGutterWidth
                - MarkdownReadingMetrics.horizontalInset(
                    for: wideScrollView.contentView.bounds.width
                )
        ) < 1)

        state.width = 640
        mounted.window.setContentSize(NSSize(width: 640, height: 420))
        await settleUI()

        #expect(textView.textContainerInset.width + MarkdownReadingMetrics.syntaxGutterWidth
            == MarkdownReadingMetrics.minimumHorizontalInset)
        #expect(textView.string == editedText)
        #expect(state.text == editedText)
        #expect(textView.selectedRange() == editedSelection)
        #expect(textView.undoManager?.canUndo == true)

        textView.undoManager?.undo()
        textView.didChangeText()
        await settleUI()
        #expect(textView.string == originalText)
        #expect(state.text == originalText)
    }

    @Test("长文滚到底部后保持稳定且可以返回上文")
    func scrollingLongDocumentKeepsItsPosition() async throws {
        let paragraph = "这是用于验证长文滚动稳定性的普通段落。猫头鹰编辑器需要让阅读位置在排版更新后保持不动，并且能够顺畅返回上文。"
        let source = (1...72)
            .map { "第\($0)段：\(paragraph)" }
            .joined(separator: "\n\n")
        #expect((source as NSString).length >= 3_500)
        #expect((source as NSString).length <= 5_000)

        let state = EditorHarnessState(documentID: UUID(), text: source)
        let mounted = try await mountEditor(state: state)
        let scrollView = try #require(mounted.textView.enclosingScrollView)
        let clipView = scrollView.contentView
        let textStorage = try #require(mounted.textView.textStorage)

        await settleUI(milliseconds: 300)
        var previousMaximumY: CGFloat?
        for _ in 0..<8 {
            let maximumY = max(
                0,
                mounted.textView.frame.height - clipView.bounds.height
            )
            #expect(maximumY > 500)
            clipView.scroll(to: NSPoint(x: 0, y: maximumY))
            scrollView.reflectScrolledClipView(clipView)
            await settleUI(milliseconds: 200)

            let updatedMaximumY = max(
                0,
                mounted.textView.frame.height - clipView.bounds.height
            )
            if let previousMaximumY,
               abs(updatedMaximumY - previousMaximumY) <= 2,
               abs(clipView.bounds.origin.y - updatedMaximumY) <= 2 {
                break
            }
            previousMaximumY = updatedMaximumY
        }

        let warmedMaximumY = max(
            0,
            mounted.textView.frame.height - clipView.bounds.height
        )
        let attributeEditCount = ThreadSafeCounter()
        let editingObserver = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification,
            object: textStorage,
            queue: .main
        ) { _ in
            attributeEditCount.increment()
        }
        defer { NotificationCenter.default.removeObserver(editingObserver) }

        clipView.scroll(to: NSPoint(x: 0, y: warmedMaximumY))
        scrollView.reflectScrolledClipView(clipView)

        await settleUI(milliseconds: 300)
        let settledMaximumY = max(
            0,
            mounted.textView.frame.height - clipView.bounds.height
        )
        let settledBottomY = clipView.bounds.origin.y
        #expect(attributeEditCount.value == 0)
        #expect(abs(settledBottomY - settledMaximumY) <= 2)

        let requestedUpperY = max(0, settledMaximumY - 500)
        clipView.scroll(to: NSPoint(x: 0, y: requestedUpperY))
        scrollView.reflectScrolledClipView(clipView)
        await settleUI(milliseconds: 300)

        let settledUpperY = clipView.bounds.origin.y
        #expect(attributeEditCount.value == 0)
        #expect(settledBottomY - settledUpperY >= 300)
        #expect(abs(settledUpperY - requestedUpperY) <= 2)
        #expect(mounted.textView.string == source)
        #expect(state.text == source)
    }

    @Test("非活动窗口的首次点击直接交给编辑区")
    func editorAcceptsTheFirstMouseClick() async throws {
        let state = EditorHarnessState(documentID: UUID(), text: "第一段\n\n第二段")
        let mounted = try await mountEditor(state: state)
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: mounted.window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))

        #expect(mounted.textView.acceptsFirstMouse(for: event))
    }

    @Test("同一文档可撤销，切换文档后旧撤销不会污染新文档")
    func undoIsScopedToDocumentID() async throws {
        let documentA = UUID()
        let documentB = UUID()
        let state = EditorHarnessState(documentID: documentA, text: "A 文档")
        let mounted = try await mountEditor(state: state)

        let textView = mounted.textView
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        textView.insertText("的修改", replacementRange: textView.selectedRange())
        await settleUI()

        #expect(textView.string == "A 文档的修改")
        #expect(textView.undoManager?.canUndo == true)

        textView.breakUndoCoalescing()
        textView.undoManager?.undo()
        textView.didChangeText()
        await settleUI()

        #expect(textView.string == "A 文档")
        #expect(state.text == "A 文档")

        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        textView.insertText("待隔离的修改", replacementRange: textView.selectedRange())
        await settleUI()
        #expect(textView.undoManager?.canUndo == true)

        state.documentID = documentB
        state.text = "B 文档"
        state.selection = NSRange(location: 0, length: 0)
        await settleUI()

        #expect(textView.string == "B 文档")
        #expect(textView.undoManager?.canUndo == false)
        textView.breakUndoCoalescing()
        textView.undoManager?.undo()
        textView.didChangeText()
        await settleUI()

        #expect(textView.string == "B 文档")
        #expect(state.text == "B 文档")
    }

    @Test("同一文档被外部模型刷新后旧撤销不会恢复旧内容")
    func externalModelRefreshClearsUndoHistory() async throws {
        let state = EditorHarnessState(documentID: UUID(), text: "甲稿")
        let mounted = try await mountEditor(state: state)
        let textView = mounted.textView

        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        textView.insertText("本地修改", replacementRange: textView.selectedRange())
        await settleUI()

        #expect(textView.string == "甲稿本地修改")
        #expect(textView.undoManager?.canUndo == true)

        state.text = "外部刷新后的甲稿"
        await settleUI()

        #expect(textView.string == "外部刷新后的甲稿")
        #expect(textView.undoManager?.canUndo == false)

        textView.undoManager?.undo()
        textView.didChangeText()
        await settleUI()

        #expect(textView.string == "外部刷新后的甲稿")
        #expect(state.text == "外部刷新后的甲稿")
    }

    @Test("候选拼音的临时光标只留在编辑区，提交后才更新文稿选区")
    func markedCaretStaysLocalUntilCommit() async throws {
        let state = EditorHarnessState(documentID: UUID(), text: "🌙 写中文。")
        let original = (state.text as NSString).range(of: "中文")
        state.selection = original
        let mounted = try await mountEditor(state: state)
        let view = mounted.textView
        _ = mounted.window.makeFirstResponder(view)
        view.setSelectedRange(original)
        for spelling in ["h", "ha", "han", "hanz", "hanzi"] {
            view.setMarkedText(
                spelling, selectedRange: NSRange(location: spelling.utf16.count, length: 0),
                replacementRange: view.hasMarkedText() ? view.markedRange() : original
            )
            #expect(view.hasMarkedText())
            #expect(state.text == "🌙 写中文。")
            #expect(state.selection == original)
        }
        view.insertText("汉字", replacementRange: view.markedRange())
        #expect(state.text == "🌙 写汉字。")
        #expect(state.selection == NSRange(location: NSMaxRange(original), length: 0))
        #expect(state.selection == view.selectedRange())
    }

    @Test("取消拼音或直接确定组字后，文稿光标与编辑区一致")
    func markedCaretAfterCancellationAndUnmark() async throws {
        let state = EditorHarnessState(documentID: UUID(), text: "稿件")
        state.selection = NSRange(location: 2, length: 0)
        let mounted = try await mountEditor(state: state)
        let view = mounted.textView
        _ = mounted.window.makeFirstResponder(view)
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: view.selectedRange())
        view.setMarkedText("", selectedRange: NSRange(), replacementRange: view.markedRange())
        view.unmarkText()
        #expect(state.text == "稿件")
        #expect(state.selection == view.selectedRange())
        view.setMarkedText("AI", selectedRange: NSRange(location: 2, length: 0), replacementRange: view.selectedRange())
        view.unmarkText()
        #expect(!view.hasMarkedText())
        #expect(state.text == view.string)
        #expect(state.selection == view.selectedRange())
    }

    @Test("中文输入组合态切换文档不会把提交内容写进新文档")
    func switchingDocumentsDuringMarkedTextDoesNotContaminateDestination() async throws {
        let documentA = UUID()
        let documentB = UUID()
        let state = IMEEditorHarnessState(
            selectedDocumentID: documentA,
            documents: [documentA: "甲稿", documentB: "乙稿"]
        )
        let mounted = try await mountIMEEditor(state: state)
        let textView = mounted.textView

        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        textView.setMarkedText(
            "zhongwen",
            selectedRange: NSRange(location: 8, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(textView.hasMarkedText())
        #expect(textView.string == "甲稿zhongwen")
        textView.didChangeText()
        await settleUI()

        #expect(textView.hasMarkedText())
        #expect(textView.string == "甲稿zhongwen")

        state.selectedDocumentID = documentB
        await settleUI()

        // 切换请求要等输入法组合结束，不能在组合字符串中途替换 NSTextView。
        #expect(textView.hasMarkedText())
        #expect(textView.string == "甲稿zhongwen")
        #expect(state.text(for: documentB) == "乙稿")

        textView.insertText("中文", replacementRange: textView.markedRange())
        await settleUI(milliseconds: 240)

        #expect(!textView.hasMarkedText())
        #expect(state.text(for: documentB) == "乙稿")
        #expect(textView.string == "乙稿")
    }

    @Test("输入法预编辑不落盘，候选提交后只保存最终中文")
    func imePreeditDoesNotReachModelRecoveryOrDisk() async throws {
        let environment = try IMEAppModelTestEnvironment()
        defer { environment.cleanUp() }

        let fileURL = try environment.createMarkdownFile(text: "甲稿")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))

        let tabID = try #require(model.selectedTabID)
        let mounted = try await mountAppModelEditor(model: model, tabID: tabID)
        let textView = mounted.textView
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        textView.setMarkedText(
            "zhongwen",
            selectedRange: NSRange(location: 8, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        // AppKit 可以在组合态期间发出变更通知，但这不是已提交的正文。
        textView.didChangeText()
        await settleUI(milliseconds: 900)

        #expect(textView.hasMarkedText())
        #expect(textView.string == "甲稿zhongwen")
        #expect(model.text(for: tabID) == "甲稿")
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "甲稿")
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path) == nil)

        textView.insertText("中文", replacementRange: textView.markedRange())
        await settleUI(milliseconds: 900)

        #expect(!textView.hasMarkedText())
        #expect(textView.string == "甲稿中文")
        #expect(model.text(for: tabID) == "甲稿中文")
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "甲稿中文")
        let recovery = try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path)
        #expect(recovery?.text == "甲稿中文")
        #expect(recovery?.text.contains("zhongwen") != true)
    }

    // Regression: ISSUE-010 — IME 组合期间自动载入外部版本会让候选提交静默覆盖它。
    // Found by /qa on 2026-08-13.
    // Report: .gstack/qa-reports/qa-report-kuaidao-ime-external-update-2026-08-13.md
    @Test("输入法组合期间的外部更新不会被候选提交静默覆盖")
    func imeCompositionPreservesExternalUpdateAsConflict() async throws {
        let environment = try IMEAppModelTestEnvironment()
        defer { environment.cleanUp() }

        let originalText = "甲稿"
        let externalText = "外部版本 B"
        let committedText = "甲稿中文"
        let fileURL = try environment.createMarkdownFile(text: originalText)
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))

        let tabID = try #require(model.selectedTabID)
        let mounted = try await mountAppModelEditor(model: model, tabID: tabID)
        let textView = mounted.textView
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        textView.setMarkedText(
            "zhongwen",
            selectedRange: NSRange(location: 8, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        await settleUI()

        #expect(textView.hasMarkedText())
        #expect(textView.string == "甲稿zhongwen")
        #expect(model.text(for: tabID) == originalText)

        try Data(externalText.utf8).write(to: fileURL, options: .atomic)
        model.pollExternalChanges()
        await settleUI()

        #expect(textView.hasMarkedText())
        #expect(textView.string == "甲稿zhongwen")
        textView.insertText("中文", replacementRange: textView.markedRange())
        await settleUI(milliseconds: 900)

        #expect(!textView.hasMarkedText())
        #expect(model.text(for: tabID) == committedText)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == externalText)
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path)?.text == committedText)
        #expect(model.conflict?.tabID == tabID)
        #expect(model.conflict?.externalText == externalText)
        #expect(model.conflict?.myText == committedText)
    }

    // Regression: ISSUE-010 — 中文候选态期间手动载入磁盘版本会丢掉未提交的输入。
    // Found by /qa on 2026-08-13.
    // Report: .gstack/qa-reports/qa-report-kuaidao-ime-external-update-2026-08-13.md
    @Test("输入法组合期间不能手动载入冲突的磁盘版本")
    func imeCompositionBlocksManualExternalReload() async throws {
        let environment = try IMEAppModelTestEnvironment()
        defer { environment.cleanUp() }

        let diskOriginal = "磁盘原稿"
        let myText = "我的版本"
        let externalText = "磁盘外部版本"
        let fileURL = try environment.createMarkdownFile(text: diskOriginal)
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))

        let tabID = try #require(model.selectedTabID)
        model.updateText(myText, for: tabID)
        try Data(externalText.utf8).write(to: fileURL, options: .atomic)
        model.pollExternalChanges()
        let conflict = try #require(model.conflict)

        let mounted = try await mountAppModelEditor(model: model, tabID: tabID)
        let textView = mounted.textView
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        textView.setMarkedText(
            "zhongwen",
            selectedRange: NSRange(location: 8, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        await settleUI()

        #expect(textView.hasMarkedText())
        #expect(textView.string == "\(myText)zhongwen")
        let historicalVersion = DocumentVersion(
            sourcePath: fileURL.path,
            createdAt: Date(),
            reason: .manual,
            text: "历史版本",
            revision: 1
        )
        model.restoreVersion(historicalVersion, tabID: tabID)
        await settleUI()

        #expect(textView.hasMarkedText())
        #expect(textView.string == "\(myText)zhongwen")
        #expect(model.text(for: tabID) == myText)
        #expect(model.conflict?.id == conflict.id)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == externalText)
        #expect(model.alertMessage == "请先完成或取消当前中文输入，再恢复历史版本。")

        model.reloadExternalVersion(conflictID: conflict.id)
        await settleUI()

        #expect(textView.hasMarkedText())
        #expect(textView.string == "\(myText)zhongwen")
        #expect(model.text(for: tabID) == myText)
        #expect(model.conflict?.id == conflict.id)
        #expect(model.conflict?.myText == myText)
        #expect(model.conflict?.externalText == externalText)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == externalText)
        #expect(model.alertMessage == "请先完成或取消当前中文输入，再载入磁盘版本。")
    }

    // Regression: ISSUE-010 — 中文候选态期间不能丢弃承载预编辑的编辑器。
    // Found by /qa on 2026-08-13.
    // Report: .gstack/qa-reports/qa-report-kuaidao-ime-external-update-2026-08-13.md
    @Test("输入法组合期间禁止关闭、切换、移动和退出")
    func imeCompositionBlocksEditorDisposalPaths() async throws {
        let environment = try IMEAppModelTestEnvironment()
        defer { environment.cleanUp() }

        let originalText = "必须保留的正文"
        let fileURL = try environment.createMarkdownFile(text: originalText)
        let otherWorkspaceURL = environment.rootURL
            .appendingPathComponent("OtherWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(
            at: otherWorkspaceURL,
            withIntermediateDirectories: true
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))

        let tabID = try #require(model.selectedTabID)
        let mounted = try await mountAppModelEditor(model: model, tabID: tabID)
        let textView = mounted.textView
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        textView.setMarkedText(
            "zhongwen",
            selectedRange: NSRange(location: 8, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        textView.didChangeText()
        await settleUI()

        #expect(textView.hasMarkedText())
        #expect(textView.string == "\(originalText)zhongwen")
        #expect(model.text(for: tabID) == originalText)

        model.closeTab(tabID)
        #expect(model.tabs.contains { $0.id == tabID })
        #expect(model.selectedTabID == tabID)
        #expect(model.alertMessage == "请先完成或取消当前中文输入，再关闭稿件。")

        #expect(!model.openWorkspace(otherWorkspaceURL))
        #expect(model.workspaceURL?.standardizedFileURL
            == environment.workspaceURL.standardizedFileURL)
        #expect(model.tabs.contains { $0.id == tabID })
        #expect(model.alertMessage == "请先完成或取消当前中文输入，再切换文件夹。")

        #expect(!model.prepareTabsForRelocation(root: environment.workspaceURL))
        #expect(model.tabs.contains { $0.id == tabID })
        #expect(model.alertMessage == "请先完成或取消当前中文输入，再移动或删除。")

        #expect(!model.prepareForTermination())
        #expect(model.tabs.contains { $0.id == tabID })
        #expect(model.selectedTabID == tabID)
        #expect(model.alertMessage == "请先完成或取消当前中文输入，再退出猫头鹰编辑器。")
        #expect(textView.hasMarkedText())
        #expect(textView.string == "\(originalText)zhongwen")
        #expect(model.text(for: tabID) == originalText)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == originalText)
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path) == nil)
    }

    // Regression: M5 Tab 焦点陷阱会把 Tab 写进正文，Shift-Tab 也无法离开编辑器。
    // Found by /qa on 2026-08-13.
    // Report: docs/evidence/build7-keyboard-ax-fail/REPORT.md
    @Test("Tab 和 Shift-Tab 移出编辑器且不修改正文")
    func tabTraversalLeavesEditorWithoutEditingDocument() async throws {
        let environment = try IMEAppModelTestEnvironment()
        defer { environment.cleanUp() }

        let originalText = "Tab 只切换焦点，不应进入正文"
        let fileURL = try environment.createMarkdownFile(text: originalText)
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))

        let tabID = try #require(model.selectedTabID)
        let originalRevision = try #require(
            model.tabs.first(where: { $0.id == tabID })?.buffer.revision
        )
        let originalData = try Data(contentsOf: fileURL)
        let mounted = try await mountAppModelEditor(model: model, tabID: tabID)
        let hostingView = try #require(mounted.window.contentView)
        let container = NSView(frame: hostingView.frame)
        mounted.window.contentView = container
        hostingView.frame = container.bounds
        container.addSubview(hostingView)
        let previousFocusView = FocusProbeView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        let nextFocusView = FocusProbeView(frame: NSRect(x: 1, y: 0, width: 1, height: 1))
        container.addSubview(previousFocusView)
        container.addSubview(nextFocusView)
        mounted.window.autorecalculatesKeyViewLoop = false
        previousFocusView.nextKeyView = mounted.textView
        mounted.textView.nextKeyView = nextFocusView
        nextFocusView.nextKeyView = previousFocusView
        #expect(mounted.window.makeFirstResponder(mounted.textView))

        #expect(mounted.window.firstResponder === mounted.textView)
        mounted.textView.keyDown(with: try tabKeyEvent(in: mounted.window))
        await settleUI()

        #expect(mounted.window.firstResponder === nextFocusView)

        #expect(mounted.window.makeFirstResponder(mounted.textView))
        mounted.textView.keyDown(with: try tabKeyEvent(in: mounted.window, shift: true))
        await settleUI(milliseconds: 900)

        #expect(mounted.window.firstResponder === previousFocusView)
        #expect(mounted.textView.string == originalText)
        #expect(model.text(for: tabID) == originalText)
        #expect(model.tabs.first(where: { $0.id == tabID })?.buffer.revision == originalRevision)
        #expect(try Data(contentsOf: fileURL) == originalData)
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path) == nil)
    }
}

@MainActor
private final class EditorHarnessState: ObservableObject {
    @Published var documentID: UUID
    @Published var text: String
    @Published var selection = NSRange(location: 0, length: 0)
    @Published var width: CGFloat = 640

    init(documentID: UUID, text: String) {
        self.documentID = documentID
        self.text = text
    }
}

private struct EditorHarnessView: View {
    @ObservedObject var state: EditorHarnessState
    let height: CGFloat

    var body: some View {
        MarkdownTextView(
            documentID: state.documentID,
            text: Binding(
                get: { state.text },
                set: { state.text = $0 }
            ),
            selection: Binding(
                get: { state.selection },
                set: { state.selection = $0 }
            ),
            onImportImage: { _ in nil }
        )
        .frame(width: state.width, height: height)
    }
}

@MainActor
private final class IMEEditorHarnessState: ObservableObject {
    @Published var selectedDocumentID: UUID
    @Published private var documents: [UUID: String]
    @Published var selection = NSRange(location: 0, length: 0)

    init(selectedDocumentID: UUID, documents: [UUID: String]) {
        self.selectedDocumentID = selectedDocumentID
        self.documents = documents
    }

    func text(for documentID: UUID) -> String {
        documents[documentID, default: ""]
    }

    func setText(_ text: String, for documentID: UUID) {
        documents[documentID] = text
    }
}

private struct IMEEditorHarnessView: View {
    @ObservedObject var state: IMEEditorHarnessState

    var body: some View {
        let documentID = state.selectedDocumentID
        MarkdownTextView(
            documentID: documentID,
            text: Binding(
                get: { state.text(for: documentID) },
                set: { state.setText($0, for: documentID) }
            ),
            selection: Binding(
                get: { state.selection },
                set: { state.selection = $0 }
            ),
            onImportImage: { _ in nil }
        )
        .frame(width: 640, height: 420)
    }
}

private struct AppModelEditorHarnessView: View {
    @ObservedObject var model: AppModel
    let tabID: UUID

    var body: some View {
        MarkdownTextView(
            documentID: tabID,
            text: Binding(
                get: { model.text(for: tabID) },
                set: { model.updateText($0, for: tabID) }
            ),
            selection: Binding(
                get: { model.selection(for: tabID) },
                set: { model.updateSelection($0, for: tabID) }
            ),
            onImportImage: { _ in nil },
            onCompositionChanged: { documentID, isComposing in
                model.setComposition(isComposing, for: documentID)
            }
        )
        .frame(width: 640, height: 420)
    }
}

@MainActor
private func mountEditor(
    state: EditorHarnessState,
    width: CGFloat = 640,
    height: CGFloat = 420,
    waitForLayout: Bool = true
) async throws -> (window: NSWindow, textView: NSTextView) {
    _ = NSApplication.shared
    state.width = width
    let hostingView = NSHostingView(rootView: EditorHarnessView(state: state, height: height))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: width, height: height),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.contentView = hostingView
    hostingView.layoutSubtreeIfNeeded()
    if waitForLayout { await settleUI() }

    guard let textView = findTextView(in: hostingView) else {
        window.close()
        throw EditorHarnessError.textViewNotFound
    }
    EditorWindowRetainer.shared.windows.append(window)
    return (window, textView)
}

@MainActor
private func mountIMEEditor(
    state: IMEEditorHarnessState
) async throws -> (window: NSWindow, textView: NSTextView) {
    _ = NSApplication.shared
    let hostingView = NSHostingView(rootView: IMEEditorHarnessView(state: state))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.contentView = hostingView
    hostingView.layoutSubtreeIfNeeded()
    await settleUI()

    guard let textView = findTextView(in: hostingView) else {
        window.close()
        throw EditorHarnessError.textViewNotFound
    }
    _ = window.makeFirstResponder(textView)
    EditorWindowRetainer.shared.windows.append(window)
    return (window, textView)
}

@MainActor
private func mountAppModelEditor(
    model: AppModel,
    tabID: UUID
) async throws -> (window: NSWindow, textView: NSTextView) {
    _ = NSApplication.shared
    let hostingView = NSHostingView(
        rootView: AppModelEditorHarnessView(model: model, tabID: tabID)
    )
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.contentView = hostingView
    hostingView.layoutSubtreeIfNeeded()
    await settleUI()

    guard let textView = findTextView(in: hostingView) else {
        window.close()
        throw EditorHarnessError.textViewNotFound
    }
    _ = window.makeFirstResponder(textView)
    EditorWindowRetainer.shared.windows.append(window)
    return (window, textView)
}

@MainActor
private func tabKeyEvent(in window: NSWindow, shift: Bool = false) throws -> NSEvent {
    let event = NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: shift ? [.shift] : [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber,
        context: nil,
        characters: shift ? "\u{19}" : "\t",
        charactersIgnoringModifiers: shift ? "\u{19}" : "\t",
        isARepeat: false,
        keyCode: 48
    )
    return try #require(event)
}

@MainActor
private func findTextView(in view: NSView) -> NSTextView? {
    if let scrollView = view as? NSScrollView,
       let textView = scrollView.documentView as? NSTextView {
        return textView
    }
    for subview in view.subviews {
        if let textView = findTextView(in: subview) {
            return textView
        }
    }
    return nil
}

@MainActor
private func settleUI(milliseconds: Int = 120) async {
    await Task.yield()
    try? await Task.sleep(for: .milliseconds(milliseconds))
}

@MainActor
private final class EditorWindowRetainer {
    static let shared = EditorWindowRetainer()
    // SwiftPM 的无界面测试宿主在 SwiftUI 任务收尾前销毁 AppKit 窗口会崩溃。
    var windows: [NSWindow] = []
}

private final class ThreadSafeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.withLock { count += 1 }
    }

    var value: Int {
        lock.withLock { count }
    }
}

@MainActor
private final class FocusProbeView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

private enum EditorHarnessError: Error {
    case textViewNotFound
}

private struct IMEAppModelTestEnvironment {
    let rootURL: URL
    let workspaceURL: URL
    let applicationSupportURL: URL
    let recoveryURL: URL
    let defaultsSuiteName: String
    let userDefaults: UserDefaults

    init() throws {
        let identifier = UUID().uuidString
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("KuaidaoIMEPreeditTests-\(identifier)", isDirectory: true)
        workspaceURL = rootURL.appendingPathComponent("Workspace", isDirectory: true)
        applicationSupportURL = rootURL
            .appendingPathComponent("ApplicationSupport", isDirectory: true)
        recoveryURL = applicationSupportURL.appendingPathComponent("Recovery", isDirectory: true)
        defaultsSuiteName = "KuaidaoIMEPreeditTests.\(identifier)"
        userDefaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
        try FileManager.default.createDirectory(
            at: workspaceURL,
            withIntermediateDirectories: true
        )
    }

    @MainActor
    func makeModel() -> AppModel {
        AppModel(
            applicationSupport: applicationSupportURL,
            userDefaults: userDefaults,
            restorePreviousWorkspace: false,
            monitorExternalChanges: false
        )
    }

    func createMarkdownFile(text: String) throws -> URL {
        let url = workspaceURL.appendingPathComponent("预编辑.md")
        try Data(text.utf8).write(to: url)
        return url
    }

    func cleanUp() {
        userDefaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: rootURL)
    }
}

extension MarkdownTextViewUndoTests {
    @Test("当前段底色跨折行，切段后不残留，空行与文末独立")
    func currentParagraphBackground() async throws {
        let source = "开头\n\n" + String(repeating: "字", count: 28) + "\n末段\n"
        let state = EditorHarnessState(documentID: UUID(), text: source)
        let mounted = try await mountEditor(state: state)
        let view = mounted.textView
        let storage = try #require(view.textStorage)
        let original = NSAttributedString(attributedString: storage)
        let length = storage.length

        // 从每行末尾留白处取样，避免把字形和光标的像素算作底色。
        func paintedLines(at location: Int, selecting count: Int = 0) throws -> [Int] {
            view.setSelectedRange(NSRange(location: location, length: count))
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
            let x = Int((view.bounds.width - MarkdownReadingMetrics.syntaxGutterWidth - 2) * scale)
            return try (0..<6).filter { row in
                let y = MarkdownReadingMetrics.verticalInset + (CGFloat(row) + 0.5) * MarkdownReadingMetrics.bodyLineHeight
                let pixel = try #require(bitmap.colorAt(x: x, y: Int(y * scale))?.usingColorSpace(.sRGB))
                let margin = try #require(bitmap.colorAt(x: Int(4 * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
                return (0.03...0.10).contains(pixel.redComponent - margin.redComponent)
            }
        }

        #expect(try paintedLines(at: 4) == [2, 3])
        #expect(try paintedLines(at: 30) == [2, 3])
        #expect(try paintedLines(at: 3) == [1])
        #expect(try paintedLines(at: length - 1) == [4])
        #expect(try paintedLines(at: length) == [5])
        #expect(try paintedLines(at: 0, selecting: 2).isEmpty)
        #expect(storage.isEqual(to: original))
        #expect(view.textLayoutManager != nil)
        #expect(state.text == source)
    }
}
