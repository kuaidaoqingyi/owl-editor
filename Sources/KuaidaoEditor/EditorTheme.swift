import AppKit

enum EditorTheme: String, CaseIterable {
    case writing
    case reading

    var paper: NSColor {
        self == .writing ? KuaidaoEditorAppearance.paper
            : NSColor(srgbRed: 253 / 255, green: 252 / 255, blue: 249 / 255, alpha: 1)
    }

    var ink: NSColor {
        self == .writing ? KuaidaoEditorAppearance.ink
            : NSColor(srgbRed: 41 / 255, green: 41 / 255, blue: 40 / 255, alpha: 1)
    }

    var heading: NSColor { self == .writing ? KuaidaoEditorAppearance.heading : ink }
    var link: NSColor {
        self == .writing ? KuaidaoEditorAppearance.vermilion
            : NSColor(srgbRed: 36 / 255, green: 105 / 255, blue: 78 / 255, alpha: 1)
    }

    var bodyLineHeight: CGFloat { self == .reading ? 40 : MarkdownReadingMetrics.bodyLineHeight }
    var codeFontSize: CGFloat { self == .writing ? MarkdownReadingMetrics.codeFontSize : 18 }
    var verticalInset: CGFloat { MarkdownReadingMetrics.verticalInset }
    var gutter: CGFloat { MarkdownReadingMetrics.syntaxGutterWidth }
    var bodyFont: NSFont {
        self == .reading ? Self.readingFont(size: 26) : KuaidaoEditorAppearance.bodyFont()
    }

    static func readingFont(size: CGFloat, emphasized: Bool = false) -> NSFont {
        NSFont(name: emphasized ? "LXGWWenKai-Medium" : "LXGWWenKai-Regular", size: size)
            ?? NSFont(name: emphasized ? "STKaitiSC-Bold" : "STKaitiSC-Regular", size: size)
            ?? KuaidaoEditorAppearance.bodyFont(size: size, weight: emphasized ? .semibold : .regular)
    }

    func headingFont(level: Int) -> NSFont {
        if self == .reading {
            let sizes: [CGFloat] = [32, 30, 28, 27, 26, 26]
            return Self.readingFont(size: sizes[level - 1], emphasized: true)
        }
        return KuaidaoEditorAppearance.bodyFont(
            size: MarkdownReadingMetrics.headingSizes[level - 1],
            weight: MarkdownReadingMetrics.headingWeights[level - 1]
        )
    }
}
