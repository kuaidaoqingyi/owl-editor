import Testing
@testable import KuaidaoCore

@Test("导出飞书可识别的基础富文本")
func exportsSemanticRichText() {
    let source = """
    # 标题

    一段 **粗体**、*斜体*、`代码` 和 [链接](https://example.com?a=1&b=2)。

    - 第一项
    - 第二项

    > 引用

    ```swift
    let value = "<安全>"
    ```
    """

    let payload = MarkdownRichTextExporter.export(source)

    #expect(payload.html.contains("<h1>标题</h1>"))
    #expect(payload.html.contains("<strong>粗体</strong>"))
    #expect(payload.html.contains("<em>斜体</em>"))
    #expect(payload.html.contains("<code>代码</code>"))
    #expect(payload.html.contains("<ul><li>"))
    #expect(payload.html.contains("<blockquote>"))
    #expect(payload.html.contains("href=\"https://example.com?a=1&amp;b=2\""))
    #expect(payload.html.contains("&lt;安全&gt;"))
    #expect(payload.plainText.contains("标题"))
    #expect(payload.plainText.contains("• 第一项"))
}

@Test("图片只导出 alt 文本，不携带本地图片")
func imageExportsAltOnly() {
    let payload = MarkdownRichTextExporter.export("前 ![示意图](assets/demo.png) 后")

    #expect(payload.plainText == "前 示意图 后")
    #expect(payload.html.contains("前 示意图 后"))
    #expect(!payload.html.contains("<img"))
    #expect(!payload.html.contains("assets/demo.png"))
}

@Test("原始 HTML 与不完整语法不会注入或丢正文")
func escapesHTMLAndPreservesIncompleteText() {
    let payload = MarkdownRichTextExporter.export("<script>alert('x')</script>\n\n**未闭合")

    #expect(!payload.html.contains("<script>"))
    #expect(payload.html.contains("&lt;script&gt;"))
    #expect(payload.html.contains("**未闭合"))
    #expect(payload.plainText.contains("**未闭合"))
}
