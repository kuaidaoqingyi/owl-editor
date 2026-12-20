import Foundation
import Testing
@testable import KuaidaoEditor

@Suite("写作计数器")
struct WritingStatisticsTests {
    @Test("后台字数和选中字数保持原计数口径，取消后不提交旧结果")
    func backgroundCounters() async {
        let text = "甲😀乙\n\nEnglish 42 中文"
        let selection = (text as NSString).range(of: "English 42 中文")
        let total = await WritingStatistics.displayCount(in: text, after: .zero)
        let selected = await WritingStatistics.displayCount(
            in: text, selection: selection, after: .zero
        )
        #expect(total == 6)
        #expect(selected == 4)
        let outdated = Task {
            await WritingStatistics.displayCount(in: text, after: .seconds(5))
        }
        outdated.cancel()
        #expect(await outdated.value == nil)
    }

    @Test("中文逐字，连续英文和数字按词计数")
    func mixedChineseEnglishAndNumbers() {
        let statistics = WritingStatistics(
            text: "# 你好，world 2026!\n\n第二段\nline two"
        )

        #expect(statistics.unitCount == 9)
        #expect(statistics.paragraphCount == 2)
        #expect(statistics.readingMinutes == 1)
    }

    @Test("空稿与长稿的阅读时间边界明确")
    func readingTimeBoundaries() {
        #expect(WritingStatistics(text: "").readingMinutes == 0)
        #expect(WritingStatistics(text: String(repeating: "字", count: 300)).readingMinutes == 1)
        #expect(WritingStatistics(text: String(repeating: "字", count: 301)).readingMinutes == 2)
    }

    @Test("不同换行符都能按空行分段")
    func paragraphNewlineStyles() {
        #expect(WritingStatistics(text: "甲\n\n乙\n丙").paragraphCount == 2)
        #expect(WritingStatistics(text: "甲\r\n\r\n乙").paragraphCount == 2)
        #expect(WritingStatistics(text: "甲\r\r乙\r丙").paragraphCount == 2)
    }

    @Test("选中计数使用 UTF-16 范围且安全夹取")
    func selectedRangeCounting() {
        let text = "甲😀乙 English 42"
        let source = text as NSString

        #expect(
            WritingStatistics.selectedUnitCount(
                in: text,
                selection: source.range(of: "甲😀乙")
            ) == 2
        )
        #expect(
            WritingStatistics.selectedUnitCount(
                in: text,
                selection: source.range(of: "English 42")
            ) == 2
        )
        #expect(
            WritingStatistics.selectedUnitCount(
                in: text,
                selection: NSRange(location: source.length + 10, length: 20)
            ) == 0
        )
    }
}
