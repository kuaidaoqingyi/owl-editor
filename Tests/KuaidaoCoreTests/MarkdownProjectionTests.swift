import Foundation
import Testing
@testable import KuaidaoCore

@Test("识别基础块级 Markdown 且 marker 不吞分隔空格")
func parsesBlockSyntax() {
    let source = "# 标题\n- 项目\n12. 排名\n> 引用\n---"
    let spans = MarkdownProjection.parse(source)

    #expect(spans.contains(span(.heading(level: 1), "# 标题", markers: ["#"], in: source)))
    #expect(spans.contains(span(.unorderedList, "- 项目", markers: ["-"], in: source)))
    #expect(spans.contains(span(.orderedList, "12. 排名", markers: ["12."], in: source)))
    #expect(spans.contains(span(.blockquote, "> 引用", markers: [">"], in: source)))

    let divider = spans.first { $0.type == .thematicBreak }
    #expect(divider?.range == nsRange(of: "---", in: source))
    #expect(divider?.markerRanges == [
        NSRange(location: 22, length: 1),
        NSRange(location: 23, length: 1),
        NSRange(location: 24, length: 1)
    ])
}

@Test("识别中文 emoji 前后的行内语法并返回 UTF-16 范围")
func parsesInlineSyntaxUsingUTF16Ranges() {
    let source = "你🚀**好** *斜体* `code` [链接](a.md) ![图](img.png)"
    let spans = MarkdownProjection.parse(source)

    #expect(spans.contains(span(.bold, "**好**", markers: ["**", "**"], in: source)))
    #expect(spans.contains(span(.italic, "*斜体*", markers: ["*", "*"], in: source)))
    #expect(spans.contains(span(.inlineCode, "`code`", markers: ["`", "`"], in: source)))
    #expect(spans.contains(span(.link, "[链接](a.md)", markers: ["[", "](", ")"], in: source)))
    #expect(spans.contains(span(.image, "![图](img.png)", markers: ["!", "[", "](", ")"], in: source)))

    let bold = spans.first { $0.type == .bold }
    #expect(bold?.range.location == 3)
    #expect(substring(source, in: bold!.range) == "**好**")
}

@Test("围栏代码保持内部 Markdown 为原文")
func fencedCodeShadowsInnerSyntax() {
    let source = "```swift\n# **不是标题**\n```\n# 是标题"
    let spans = MarkdownProjection.parse(source)

    let fence = spans.first { $0.type == .fencedCode }
    #expect(fence?.range == nsRange(of: "```swift\n# **不是标题**\n```", in: source))
    #expect(fence?.markerRanges.map { substring(source, in: $0) } == ["```", "```"])
    #expect(spans.filter { $0.type == .bold }.isEmpty)
    #expect(spans.filter { $0.type == .heading(level: 1) }.count == 1)
    #expect(substring(source, in: spans.first { $0.type == .heading(level: 1) }!.range) == "# 是标题")
}

@Test("嵌套语法各自保留完整原文范围")
func parsesNestedSyntax() {
    let source = "# **粗体中有 *斜体***"
    let spans = MarkdownProjection.parse(source)

    #expect(spans.contains(span(.heading(level: 1), source, markers: ["#"], in: source)))
    let bold = spans.first { $0.type == .bold }
    #expect(bold?.range == NSRange(location: 2, length: 13))
    #expect(bold?.markerRanges == [
        NSRange(location: 2, length: 2),
        NSRange(location: 13, length: 2)
    ])
    #expect(spans.contains(span(.italic, "*斜体*", markers: ["*", "*"], in: source)))
}

@Test("不完整和未知语法不报错也不产生越界范围")
func incompleteAndUnknownSyntaxRemainUntouched() {
    let source = "**未闭合\n[链接](\n~~未支持~~\n```swift\n🚀 **代码"
    let spans = MarkdownProjection.parse(source)
    let utf16Length = (source as NSString).length

    #expect(spans.count == 1)
    #expect(spans.first?.type == .fencedCode)
    #expect(spans.allSatisfy { span in
        span.range.location >= 0
            && NSMaxRange(span.range) <= utf16Length
            && span.markerRanges.allSatisfy {
                $0.location >= 0 && NSMaxRange($0) <= utf16Length
            }
    })
    #expect(substring(source, in: spans[0].range) == "```swift\n🚀 **代码")
}

@Test("转义标记和行内代码内容不会误识别")
func ignoresEscapedAndCodeContainedMarkers() {
    let source = #"\*不是斜体\* `**不是粗体**`"#
    let spans = MarkdownProjection.parse(source)

    #expect(spans.count == 1)
    #expect(spans.first?.type == .inlineCode)
}

@Test("1 MB Markdown 投影在交互预算内完成")
func oneMegabyteProjectionPerformance() {
    let paragraph = "## 小标题\n中文正文 **重点**、*强调*、[链接](https://example.com) 与 `代码`。\n\n"
    let repetitions = 1_048_576 / paragraph.utf8.count + 1
    let source = String(repeating: paragraph, count: repetitions)
    let clock = ContinuousClock()

    let elapsed = clock.measure {
        _ = MarkdownProjection.parse(source)
    }

    #expect(source.utf8.count >= 1_048_576)
    #expect(elapsed < .seconds(1))
}

private func span(
    _ type: MarkdownSyntaxType,
    _ sourceFragment: String,
    markers: [String],
    in source: String
) -> MarkdownSpan {
    let range = nsRange(of: sourceFragment, in: source)
    let fragment = (source as NSString).substring(with: range)
    let markerRanges = sequentialRanges(of: markers, in: fragment).map {
        NSRange(location: range.location + $0.location, length: $0.length)
    }
    return MarkdownSpan(type: type, range: range, markerRanges: markerRanges)
}

private func nsRange(of fragment: String, in source: String) -> NSRange {
    let range = (source as NSString).range(of: fragment)
    #expect(range.location != NSNotFound)
    return range
}

private func sequentialRanges(of markers: [String], in source: String) -> [NSRange] {
    let text = source as NSString
    var cursor = 0
    return markers.map { marker in
        let searchRange = NSRange(location: cursor, length: text.length - cursor)
        let range = text.range(of: marker, options: [], range: searchRange)
        #expect(range.location != NSNotFound)
        cursor = NSMaxRange(range)
        return range
    }
}

private func substring(_ source: String, in range: NSRange) -> String {
    (source as NSString).substring(with: range)
}

@Test("增量投影只重排修改的行，后续标记按 UTF-16 偏移")
func incrementalProjectionUpdatesOneLine() throws {
    let before = "# 序\n\n原来 **一段**\n\n- [链接](a.md)\n![图](b.png)"
    let after = "# 序\n\n改成 🚀**两段**\n\n- [链接](a.md)\n![图](b.png)"
    let update = MarkdownProjection.updating(
        after, previousSource: before, previousSpans: MarkdownProjection.parse(before)
    )
    #expect(update.spans == MarkdownProjection.parse(after))
    let range = try #require(update.changedRange)
    #expect(substring(after, in: range) == "改成 🚀**两段**\n")
}

@Test("插删重复行时刷新可能的实际编辑区域")
func incrementalProjectionRepeatingLines() throws {
    let short = "# 稿件\n开头\n- 重复\n- 重复\n尾部\n> 引用"
    let long = "# 稿件\n开头\n- 重复\n- 重复\n- 重复\n尾部\n> 引用"
    for (before, after) in [(short, long), (long, short)] {
        let update = MarkdownProjection.updating(
            after, previousSource: before, previousSpans: MarkdownProjection.parse(before)
        )
        #expect(update.spans == MarkdownProjection.parse(after))
        let range = try #require(update.changedRange)
        #expect(range.location <= (after as NSString).range(of: "- 重复").location)
        #expect(NSMaxRange(range) >= (after as NSString).range(of: "尾部").location)
    }
}

@Test("增量投影和完整解析在换行、空行、标记、组合字形与围栏边界上保持一致")
func incrementalProjectionMatchesFullParse() {
    let examples = [
        "", "# 首段\n\n末段\n", "\n\n# 标题\n", "## 标题\r\n> 引用\r\n\r尾部",
        "**原文** 和 *斜体*\n`代码`\n\n[重复](a)\n[重复](a)\n",
        "🚀🌏✌️加油\n\u{00E9} 👩‍💻\n# 结束", "开头\n```swift\n# 代码\n```\n# 结束",
        "~~~\n# 代码\n", "~~~\n# 代码\n\n", "开头\r\n\r\n\r\n\r\n末段"
    ]
    for before in examples {
        let spans = MarkdownProjection.parse(before)
        for offset in Array(before.unicodeScalars.indices) + [before.endIndex] {
            for fragment in ["\n", "\r", "\r\n", "*强调*", "🎶", "~~~\n", ""] {
                let next = offset == before.endIndex ? offset : before.unicodeScalars.index(after: offset)
                let end = fragment.isEmpty ? next : offset
                let after = String(before[..<offset]) + fragment + String(before[end...])
                let update = MarkdownProjection.updating(after, previousSource: before, previousSpans: spans)
                #expect(update.spans == MarkdownProjection.parse(after))
            }
        }
    }
    let before = "é\n**重点**"
    let after = "e\u{301}\n**重点**"
    let update = MarkdownProjection.updating(
        after, previousSource: before, previousSpans: MarkdownProjection.parse(before)
    )
    #expect(update.spans == MarkdownProjection.parse(after))
}

@Test("对长稿件中间一段的修改只返回该行范围")
func incrementalProjectionLongArticle() throws {
    let surrounding = String(repeating: "### 小标题\n\n中文 **段落** 内容和[来源](link)。\n\n", count: 600)
    let before = surrounding + "今天写稿\n" + surrounding
    let after = surrounding + "今天继续写稿\n" + surrounding
    let cached = MarkdownProjection.parse(before)
    let update = MarkdownProjection.updating(after, previousSource: before, previousSpans: cached)
    #expect(update.spans == MarkdownProjection.parse(after))
    let range = try #require(update.changedRange)
    #expect(substring(after, in: range) == "今天继续写稿\n")
}
