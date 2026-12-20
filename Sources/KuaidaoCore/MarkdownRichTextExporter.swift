import Foundation
import Markdown

public struct MarkdownClipboardPayload: Sendable, Equatable {
    public let plainText: String
    public let html: String

    public init(plainText: String, html: String) {
        self.plainText = plainText
        self.html = html
    }
}

public enum MarkdownRichTextExporter {
    public static func export(_ markdown: String) -> MarkdownClipboardPayload {
        let document = Document(parsing: markdown)
        var htmlVisitor = SafeHTMLVisitor()
        var plainTextVisitor = PlainTextVisitor()
        let body = htmlVisitor.visit(document)
        let plainText = plainTextVisitor.visit(document)

        return MarkdownClipboardPayload(
            plainText: plainText,
            html: """
            <!doctype html>
            <html><head><meta charset="utf-8"></head><body>\(body)</body></html>
            """
        )
    }
}

private struct SafeHTMLVisitor: MarkupVisitor {
    mutating func defaultVisit(_ markup: Markup) -> String {
        markup.children.map { visit($0) }.joined()
    }

    mutating func visitDocument(_ document: Document) -> String {
        defaultVisit(document)
    }

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) -> String {
        "<blockquote>\(defaultVisit(blockQuote))</blockquote>"
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) -> String {
        "<pre><code>\(escapeText(codeBlock.code))</code></pre>"
    }

    mutating func visitHeading(_ heading: Heading) -> String {
        "<h\(heading.level)>\(defaultVisit(heading))</h\(heading.level)>"
    }

    mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) -> String {
        "<hr>"
    }

    mutating func visitHTMLBlock(_ html: HTMLBlock) -> String {
        "<pre>\(escapeText(html.rawHTML))</pre>"
    }

    mutating func visitListItem(_ listItem: ListItem) -> String {
        "<li>\(defaultVisit(listItem))</li>"
    }

    mutating func visitOrderedList(_ orderedList: OrderedList) -> String {
        let start = orderedList.startIndex == 1 ? "" : " start=\"\(orderedList.startIndex)\""
        return "<ol\(start)>\(defaultVisit(orderedList))</ol>"
    }

    mutating func visitUnorderedList(_ unorderedList: UnorderedList) -> String {
        "<ul>\(defaultVisit(unorderedList))</ul>"
    }

    mutating func visitParagraph(_ paragraph: Paragraph) -> String {
        "<p>\(defaultVisit(paragraph))</p>"
    }

    mutating func visitInlineCode(_ inlineCode: InlineCode) -> String {
        "<code>\(escapeText(inlineCode.code))</code>"
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) -> String {
        "<em>\(defaultVisit(emphasis))</em>"
    }

    mutating func visitStrong(_ strong: Strong) -> String {
        "<strong>\(defaultVisit(strong))</strong>"
    }

    mutating func visitImage(_ image: Markdown.Image) -> String {
        defaultVisit(image)
    }

    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) -> String {
        escapeText(inlineHTML.rawHTML)
    }

    mutating func visitLineBreak(_ lineBreak: LineBreak) -> String {
        "<br>"
    }

    mutating func visitSoftBreak(_ softBreak: SoftBreak) -> String {
        "\n"
    }

    mutating func visitLink(_ link: Link) -> String {
        guard let destination = link.destination, !destination.isEmpty else {
            return defaultVisit(link)
        }
        return "<a href=\"\(escapeAttribute(destination))\">\(defaultVisit(link))</a>"
    }

    mutating func visitText(_ text: Text) -> String {
        escapeText(text.string)
    }

    private func escapeText(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private func escapeAttribute(_ value: String) -> String {
        escapeText(value)
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

private struct PlainTextVisitor: MarkupVisitor {
    mutating func defaultVisit(_ markup: Markup) -> String {
        markup.children.map { visit($0) }.joined()
    }

    mutating func visitDocument(_ document: Document) -> String {
        joinBlocks(document.children.map { visit($0) })
    }

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) -> String {
        defaultVisit(blockQuote)
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) -> String {
        codeBlock.code
    }

    mutating func visitHeading(_ heading: Heading) -> String {
        defaultVisit(heading)
    }

    mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) -> String {
        "—"
    }

    mutating func visitHTMLBlock(_ html: HTMLBlock) -> String {
        html.rawHTML
    }

    mutating func visitListItem(_ listItem: ListItem) -> String {
        defaultVisit(listItem)
    }

    mutating func visitOrderedList(_ orderedList: OrderedList) -> String {
        orderedList.children.enumerated().map { offset, child in
            "\(orderedList.startIndex + UInt(offset)). \(visit(child))"
        }.joined(separator: "\n")
    }

    mutating func visitUnorderedList(_ unorderedList: UnorderedList) -> String {
        unorderedList.children.map { "• \(visit($0))" }.joined(separator: "\n")
    }

    mutating func visitParagraph(_ paragraph: Paragraph) -> String {
        defaultVisit(paragraph)
    }

    mutating func visitInlineCode(_ inlineCode: InlineCode) -> String {
        inlineCode.code
    }

    mutating func visitImage(_ image: Markdown.Image) -> String {
        defaultVisit(image)
    }

    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) -> String {
        inlineHTML.rawHTML
    }

    mutating func visitLineBreak(_ lineBreak: LineBreak) -> String {
        "\n"
    }

    mutating func visitSoftBreak(_ softBreak: SoftBreak) -> String {
        "\n"
    }

    mutating func visitLink(_ link: Link) -> String {
        defaultVisit(link)
    }

    mutating func visitText(_ text: Text) -> String {
        text.string
    }

    private func joinBlocks(_ blocks: [String]) -> String {
        blocks.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
