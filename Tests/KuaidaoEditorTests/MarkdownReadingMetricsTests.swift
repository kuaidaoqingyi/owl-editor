import Testing
@testable import KuaidaoEditor

@Suite("Markdown 阅读排版尺度")
struct MarkdownReadingMetricsTests {
    @Test("正文采用 23 点字号和约 50 个中文字的行长")
    func preferredChineseMeasure() {
        #expect(MarkdownReadingMetrics.bodyFontSize == 23)
        #expect(MarkdownReadingMetrics.preferredCharactersPerLine == 50)
        #expect(MarkdownReadingMetrics.preferredTextWidth == 1_150)
    }

    @Test("窄窗口保留边距，宽窗口只增加两侧留白")
    func responsiveReadingInsets() {
        #expect(MarkdownReadingMetrics.horizontalInset(for: 640) == 48)
        #expect(MarkdownReadingMetrics.horizontalInset(for: 1_400) == 125)
        #expect(MarkdownReadingMetrics.textContainerInset(for: 640) == 0)
        #expect(MarkdownReadingMetrics.textContainerInset(for: 1_400) == 77)
        #expect(MarkdownReadingMetrics.syntaxGutterWidth == 48)
        #expect(MarkdownReadingMetrics.verticalInset == 32)
    }

    @Test("标题与正文接近，层级由字号和字重区分")
    func restrainedHeadingScale() {
        #expect(MarkdownReadingMetrics.headingSizes == [25, 24, 23, 23, 23, 23])
        #expect(MarkdownReadingMetrics.headingWeights == [.semibold, .semibold, .medium, .medium, .medium, .medium])
    }

    @Test("正文行高是字号的一点五倍")
    func writingRhythm() {
        #expect(MarkdownReadingMetrics.bodyLineHeight == 34.5)
    }
}
