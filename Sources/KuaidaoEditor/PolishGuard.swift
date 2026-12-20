import Foundation
import KuaidaoCore

struct PolishGuard {
    // 投影之外，保护文档开头的元数据、参考链接、裸网址、HTML 标签和表格行。
    private static let protectedMarkup = try? NSRegularExpression(pattern: #"""
    (?imx)
    \A\uFEFF?---\h*\R(?s:.*?)^(?:---|\.\.\.)\h*$
    | ^[^\r\n]+\R\h{0,3}(?:=+|-+)\h*$
    | ^(?:\h{0,3}>|\t|\x20{4})[^\r\n]*
    | ^\h*\[[^\]\r\n]+\]:[^\r\n]*
    | !?\[[^\]\r\n]*\]\[[^\]\r\n]*\]
    | (?:https?://|ftp://|mailto:|www\.)[^\s<>"，。；！？、（）]+
    | </?[a-z][^>\r\n]*>
    | ^\h*\|[^\r\n]*\|[^\r\n]*$
    """#)

    static func validateSelection(_ range: NSRange, in text: String) throws -> String {
        guard range.length <= 8192 else {
            throw PolishFailure("所选文字太长，请分成几段再试。")
        }
        guard range.location >= 0, range.length > 0, range.location <= text.utf16.count - range.length,
              let bounds = Range(range, in: text),
              (text as NSString).rangeOfComposedCharacterSequences(for: range) == range,
              !text[bounds].allSatisfy(\.isWhitespace) else {
            throw PolishFailure("请先选中一段正文。")
        }
        func intersects(_ span: NSRange) -> Bool { NSIntersectionRange(span, range).length > 0 }
        let protected = MarkdownProjection.parse(text).contains { span in
            switch span.type {
            case .bold, .italic, .orderedList, .unorderedList:
                return span.markerRanges.contains(where: intersects)
            default:
                return intersects(span.range)
            }
        }
        let full = NSRange(location: 0, length: text.utf16.count)
        guard !protected, let protectedMarkup,
              !protectedMarkup.matches(in: text, range: full).contains(where: { intersects($0.range) }) else {
            throw PolishFailure("请只选正文，避开标题、引用、代码、链接、图片和 Markdown 标记。")
        }
        return String(text[bounds])
    }

    static func validatedReplacement(_ proposed: String, original: String) throws -> String {
        let body = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let start = original.firstIndex(where: { !$0.isWhitespace }),
              let end = original.lastIndex(where: { !$0.isWhitespace }) else {
            throw PolishFailure("没有可用的改稿。")
        }
        if proposed == original || ["不需要改", "不需要改。", "无需修改", "无需修改。"].contains(body) {
            return original
        }
        let syntax = CharacterSet(charactersIn: "*_[]#~|\u{60}<>")
        guard MarkdownProjection.parse(body).isEmpty, let protectedMarkup,
              protectedMarkup.firstMatch(in: body, range: NSRange(location: 0, length: body.utf16.count)) == nil,
              original.unicodeScalars.filter(syntax.contains) == body.unicodeScalars.filter(syntax.contains) else {
            throw PolishFailure("建议改动了 Markdown 结构或包含链接，已保留原句。")
        }

        let before = original[start...end].split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let after = body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let changedStructure = PolishFailure("建议改变了原来的分行或分段，已保留原句。")
        guard before.count == after.count else { throw changedStructure }
        var result = ""
        var cursor = original.startIndex
        for (old, new) in zip(before, after) {
            let line = new.trimmingCharacters(in: .whitespaces)
            guard let first = old.firstIndex(where: { !$0.isWhitespace }),
                  let last = old.lastIndex(where: { !$0.isWhitespace }) else {
                guard line.isEmpty else { throw changedStructure }
                continue
            }
            guard !line.isEmpty else { throw changedStructure }
            guard numbers(in: String(old)) == numbers(in: line) else {
                throw PolishFailure("建议里的数字和原文对不上，已保留原句。")
            }
            // 只替换每行非空白的正文，保留原本的换行符、缩进和行尾硬换行空格。
            result += original[cursor..<first]
            result += line
            cursor = original.index(after: last)
        }
        result += original[cursor...]
        return result
    }

    static func numbers(in line: String) -> [String] {
        let pattern = /(?:[+\-−]?\p{Nd}+(?:[.,]\p{Nd}+)*(?:\h*(?:[%％‰]|万亿|万|亿))?|[零〇一二三四五六七八九十百千万亿两]+(?=个?小时|分钟|秒|天|个月|年|元|倍|岁))(?:\h*(?:个?小时|分钟|秒|天|个月|年|元|倍|岁))?/
        return line.matches(of: pattern).map {
            $0.output.filter { !$0.isWhitespace }.replacingOccurrences(of: "个小时", with: "小时")
        }
    }
}
