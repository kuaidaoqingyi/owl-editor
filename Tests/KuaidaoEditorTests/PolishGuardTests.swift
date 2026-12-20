import Foundation
import Testing
@testable import KuaidaoEditor

@Suite("顺一下 · 选区边界与内容保护")
struct PolishGuardTests {
    @Test("正文允许跨段、表情、加粗内部和列表内容")
    func prose() throws {
        let text = "# 标题\n\n我写了 👩‍💻 这几个字。\n\n下一段。\n**好好说话**\n- 说点人话"
        for body in ["我写了 👩‍💻 这几个字。\n\n下一段。\n", "好好说话", "说点人话"] {
            let range = (text as NSString).range(of: body)
            #expect(try PolishGuard.validateSelection(range, in: text) == body)
        }
    }

    @Test("拒绝越界、空白、过长和半个组合字符")
    func malformed() throws {
        let text = " 🦉e\u{301}" + String(repeating: "文", count: 8193)
        for (location, length) in [(0, 0), (0, 1), (1, 1), (3, 1), (5, 8193), (NSNotFound, 10), (-1, 1), (8197, 2)] {
            #expect(throws: PolishFailure.self) {
                try PolishGuard.validateSelection(NSRange(location: location, length: length), in: text)
            }
        }
        #expect(try PolishGuard.validateSelection(NSRange(location: 5, length: 8192), in: text).count == 8192)
    }

    @Test("只选受保护区域内部也不发送", arguments: [
        "# 正文", "正文\n===", "> 正文", "\u{60}正文\u{60}", "~~~\n正文\n~~~", "~~~\n正文",
        "[正文](a.md)", "![正文](image.png)", "[正文][ref]", "[ref]: 正文",
        "---\ntitle: 正文\n---\n内容", "https://example.org/正文", "<a title=\"正文\">", "| 正文 | 注 |",
        "    正文", ">正文"
    ])
    func protected(_ document: String) {
        #expect(throws: PolishFailure.self) {
            try PolishGuard.validateSelection((document as NSString).range(of: "正文"), in: document)
        }
    }

    @Test("选区不能跨过 Markdown 标记")
    func syntax() {
        for text in ["**着重**", "1. 步骤", "- 列表", "正文\n\n![图](file.png)"] {
            #expect(throws: PolishFailure.self) {
                try PolishGuard.validateSelection(NSRange(location: 0, length: text.utf16.count), in: text)
            }
        }
    }

    @Test("只换正文，保留空行、行首空白、CRLF 和行尾硬换行")
    func structure() throws {
        let original = " \r\n  原来有 3.6%。  \r\n \r\n\t两小时。\r\n"
        let expected = " \r\n  之前有 3.6%。  \r\n \r\n\t两个小时。\r\n"
        #expect(try PolishGuard.validatedReplacement("之前有 3.6%。\n\n两个小时。", original: original) == expected)
        #expect(try PolishGuard.validatedReplacement("不需要改。", original: original) == original)
    }

    @Test("拒绝越权标记、合并分段和关键数字变化", arguments: [
        " ", "3.6%\n两小时。", "3.6%\n多出一行\n两小时。", "3.6% 两小时。",
        "# 3.6%\n\n两小时。", "3.6%\n\n[两小时](example)", "3.6%\n\n\u{60}两小时\u{60}",
        "3.6%\n\n两小时。https://example.org", "-3.6%\n\n两小时。", "3.6\n\n两小时。",
        "3.7%\n\n两小时。", "3.6%\n\n三小时。", "3.6%\n\n两分钟。", "两小时。\n\n3.6%"
    ])
    func rejects(_ proposal: String) {
        #expect(throws: PolishFailure.self) {
            try PolishGuard.validatedReplacement(proposal, original: "3.6%\n\n两小时。")
        }
    }

    @Test("数字后即使留空格，也要核对数量级")
    func orderOfMagnitude() throws {
        #expect(try PolishGuard.validatedReplacement("花了 3万元。", original: "总计 3 万元。") == "花了 3万元。")
        #expect(throws: PolishFailure.self) {
            try PolishGuard.validatedReplacement("有 3 亿元。", original: "总计 3 万元。")
        }
    }
}
