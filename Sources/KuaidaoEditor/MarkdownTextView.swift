import AppKit
import KuaidaoCore
import SwiftUI
import UniformTypeIdentifiers

enum KuaidaoEditorAppearance {
    static let paper = NSColor(srgbRed: 24 / 255, green: 24 / 255, blue: 24 / 255, alpha: 1)
    static let ink = NSColor(srgbRed: 240 / 255, green: 240 / 255, blue: 240 / 255, alpha: 1)
    static let heading = NSColor(displayP3Red: 148 / 255, green: 191 / 255, blue: 206 / 255, alpha: 1)
    static let currentParagraph = NSColor(srgbRed: 38 / 255, green: 38 / 255, blue: 38 / 255, alpha: 1)
    static let vermilion = NSColor(srgbRed: 0.91, green: 0.39, blue: 0.27, alpha: 1)

    static func bodyFont(
        size: CGFloat = MarkdownReadingMetrics.bodyFontSize,
        weight: NSFont.Weight = .regular
    ) -> NSFont {
        let face = weight == .semibold ? "PingFangSC-Semibold"
            : weight == .medium ? "PingFangSC-Medium" : "PingFangSC-Regular"
        return NSFont(name: face, size: size)
            ?? NSFont.systemFont(ofSize: size, weight: weight)
    }

    @MainActor static let headingMarkerFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
}

enum MarkdownReadingMetrics {
    static let bodyFontSize: CGFloat = 23
    static let preferredCharactersPerLine: CGFloat = 50
    static let syntaxGutterWidth: CGFloat = 48
    static let minimumHorizontalInset: CGFloat = syntaxGutterWidth
    static let verticalInset: CGFloat = 32

    static let bodyLineHeight = bodyFontSize * 1.5
    static let codeFontSize: CGFloat = 20
    static let headingSizes: [CGFloat] = [25, 24, 23, 23, 23, 23]
    static let headingWeights: [NSFont.Weight] = [.semibold, .semibold, .medium, .medium, .medium, .medium]

    /// 插入点高度跟随正文的自然行高，切换到标题时保持不变。
    static func caretHeight(for font: NSFont) -> CGFloat {
        max(1, ceil(font.ascender - font.descender) + 1)
    }

    static var preferredTextWidth: CGFloat {
        bodyFontSize * preferredCharactersPerLine
    }

    static func horizontalInset(for viewportWidth: CGFloat) -> CGFloat {
        max(
            minimumHorizontalInset,
            floor((viewportWidth - preferredTextWidth) / 2)
        )
    }

    static func textContainerInset(for viewportWidth: CGFloat) -> CGFloat {
        horizontalInset(for: viewportWidth) - syntaxGutterWidth
    }
}

enum EditorImageImport {
    case file(URL)
    case pngData(Data, suggestedFilename: String)
}

enum EditorChangeOrigin {
    case typing, polish, undoRedo, other
}

private extension EditorTheme {
    @MainActor static let readingMarkerFont = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)

    func paragraphStyle() -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = bodyLineHeight
        style.firstLineHeadIndent = gutter
        style.headIndent = gutter
        style.tailIndent = -gutter
        return style
    }
}

struct MarkdownTextView: NSViewRepresentable {
    let documentID: UUID
    @Binding var text: String
    @Binding var selection: NSRange
    let onImportImage: (EditorImageImport) -> String?
    var onCompositionChanged: (UUID, Bool) -> Void = { _, _ in }
    var onPolish: (() -> Void)? = nil
    var onEditorChange: ((UUID, NSRange, Int, EditorChangeOrigin) -> Void)? = nil
    var theme: EditorTheme = .writing
    var readingImages: ReadingImageContext?
    var readingProgress: ReadingProgress?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            documentID: documentID,
            text: $text,
            selection: $selection,
            onCompositionChanged: onCompositionChanged
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.postsFrameChangedNotifications = true

        let textView = MarkdownNSTextView(usingTextLayoutManager: true)
        textView.onImportImage = onImportImage
        textView.onPolish = onPolish
        context.coordinator.onEditorChange = onEditorChange
        textView.onCompositionStateChanged = { [weak coordinator = context.coordinator] in
            guard let coordinator else { return }
            coordinator.reportCompositionState(
                for: coordinator.documentID,
                isComposing: $0
            )
        }
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.allowsUndo = true
        // usesFindBar 默认是 false，NSTextView 因此直接拒绝 performFindPanelAction:，
        // SwiftUI「编辑」菜单里自带的那一组 Find（⌘F / ⌘G / ⇧⌘G / ⌘E）也就一直是
        // 灰的——整个编辑器没有查找替换。打开这两个属性就够了，不需要自建菜单。
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.configureAppearance(theme)
        textView.font = theme.bodyFont
        textView.textColor = theme.ink
        textView.textContainerInset = NSSize(width: 0, height: theme.verticalInset)
        // 首次赋值就可能触发段落布局，阅读空行需要从第一屏开始生效。
        context.coordinator.textView = textView
        context.coordinator.setReadingContext(readingImages, progress: readingProgress)
        (textView.textLayoutManager?.textContentManager as? NSTextContentStorage)?.delegate = context.coordinator
        textView.string = text
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.containerSize = NSSize(
            width: 760,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.setAccessibilityLabel("Markdown 编辑区")

        scrollView.documentView = textView
        textView.postsFrameChangedNotifications = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        context.coordinator.scrollView = scrollView
        context.coordinator.updateReadingInsets()
        context.coordinator.updateProgress()
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.liveScrollBegan),
            name: NSScrollView.willStartLiveScrollNotification, object: scrollView
        )
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.documentFrameChanged),
            name: NSView.frameDidChangeNotification, object: textView
        )
        context.coordinator.reportCompositionState(for: documentID, isComposing: false)
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.visibleBoundsDidChange),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.visibleBoundsDidChange),
            name: NSView.frameDidChangeNotification,
            object: scrollView.contentView
        )
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.storageDidChange),
            name: NSTextStorage.didProcessEditingNotification,
            object: textView.textStorage
        )
        context.coordinator.adoptUndoManager(
            for: textView,
            leaving: nil,
            entering: text
        )
        context.coordinator.prepareForDisplay()
        return scrollView
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.endReportedComposition()
        coordinator.cancelDocumentTransition()
        coordinator.cancelProjection()
        coordinator.cancelReveal()
        coordinator.setReadingContext(nil, progress: nil)
        coordinator.discardUndoManagers()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        let coordinator = context.coordinator
        coordinator.onCompositionChanged = onCompositionChanged
        coordinator.onEditorChange = onEditorChange
        (textView as? MarkdownNSTextView)?.onPolish = onPolish
        coordinator.setReadingContext(readingImages, progress: readingProgress)
        coordinator.updateTheme(theme)
        coordinator.updateReadingInsets()
        coordinator.reportCurrentCompositionState()

        let changedDocument = coordinator.documentID != documentID
        if changedDocument, textView.hasMarkedText() {
            let pendingDocumentID = documentID
            let pendingText = $text
            let pendingSelection = $selection
            let pendingImageImporter = onImportImage
            coordinator.cancelDocumentTransition()
            coordinator.pendingDocumentID = pendingDocumentID
            coordinator.scheduleDocumentTransition({
                guard let textView = scrollView.documentView as? NSTextView,
                      coordinator.pendingDocumentID == pendingDocumentID else { return true }
                guard !textView.hasMarkedText() else { return false }
                coordinator.applyModelState(
                    documentID: pendingDocumentID,
                    text: pendingText,
                    selection: pendingSelection,
                    to: textView
                )
                (textView as? MarkdownNSTextView)?.onImportImage = pendingImageImporter
                return true
            }, pendingDocumentID: pendingDocumentID)
            return
        }

        coordinator.applyModelState(
            documentID: documentID,
            text: $text,
            selection: $selection,
            to: textView
        )
        (textView as? MarkdownNSTextView)?.onImportImage = onImportImage
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, @preconcurrency NSTextContentStorageDelegate {
        var documentID: UUID
        var text: Binding<String>
        var selection: Binding<NSRange>
        var onCompositionChanged: (UUID, Bool) -> Void
        var onEditorChange: ((UUID, NSRange, Int, EditorChangeOrigin) -> Void)?
        private var proposedRange: NSRange?
        private var pendingChange: (range: NSRange, delta: Int, origin: EditorChangeOrigin)?
        weak var scrollView: NSScrollView?
        weak var textView: MarkdownNSTextView?
        private var theme: EditorTheme { textView?.theme ?? .writing }
        private var bodyStyle: NSParagraphStyle { textView?.defaultParagraphStyle ?? theme.paragraphStyle() }
        private var pendingTheme: EditorTheme?
        private let images = ReadingImageCache()
        private weak var readingProgress: ReadingProgress?
        private var progressQueued = false
        var isApplyingProjection = false

        private static let wholeDocumentLimit = 16_384
        private var projectionTask: Task<Void, Never>?
        private var markerWorkItem: DispatchWorkItem?
        private var documentTransitionWorkItem: DispatchWorkItem?
        private var cachedSource: String?
        private var cachedSpans: [MarkdownSpan] = []
        private var pendingEdits: NSRange?
        private var lastProjectedRange: NSRange?
        private var lastActiveParagraph = NSRange(location: 0, length: 0)
        private var reportedCompositionDocumentID: UUID?
        var pendingDocumentID: UUID?
        private var undoManagers: [UUID: UndoManager] = [:]
        private var undoManagerOrder: [UUID] = []
        private var undoBaselines: [UUID: String] = [:]
        private var revealWorkItem: DispatchWorkItem?
        private var modeAnchor: (range: NSRange, until: TimeInterval)?

        init(
            documentID: UUID,
            text: Binding<String>,
            selection: Binding<NSRange>,
            onCompositionChanged: @escaping (UUID, Bool) -> Void
        ) {
            self.documentID = documentID
            self.text = text
            self.selection = selection
            self.onCompositionChanged = onCompositionChanged
        }

        func textView(
            _ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?
        ) -> Bool {
            // 上屏时 NSTextStorage.editedRange 还可能包括相邻文字的样式变化。
            proposedRange = replacementString == nil ? nil : affectedCharRange
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let textView, !isApplyingProjection else { return }
            cancelReveal()
            reportCompositionState(for: documentID, isComposing: textView.hasMarkedText())
            guard !textView.hasMarkedText() else { return }
            // TextKit 的 NSString 在重复比较长中文稿时会逐字做 Unicode 规范化。
            // 每次提交只转一次，后续模型、字数统计和恢复稿共用同一份字符串。
            var current = textView.string
            current.makeContiguousUTF8()
            text.wrappedValue = current
            selection.wrappedValue = textView.selectedRange()
            if let change = pendingChange {
                pendingChange = nil
                onEditorChange?(documentID, change.range, change.range.length + change.delta, change.origin)
            }
            // 记下这份撤销栈此刻对应的正文。切回这篇稿子时拿它核对：模型如果在后台
            // 把内容整个换过，旧撤销项记的偏移就对不上新正文了。
            undoBaselines[documentID] = current
            scheduleProjection(for: current)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView, !isApplyingProjection else { return }
            let isComposing = textView.hasMarkedText()
            reportCompositionState(for: documentID, isComposing: isComposing)
            guard !isComposing else { return }
            selection.wrappedValue = textView.selectedRange()
            scheduleMarkerUpdate()
        }

        // 等文字替换、组合输入取消等操作可能抹掉样式，单看前后正文的差异会漏掉它们。
        @objc func storageDidChange(_ notification: Notification) {
            guard !isApplyingProjection, let storage = notification.object as? NSTextStorage,
                  storage.editedMask.contains(.editedCharacters) else { return }
            let edit = storage.editedRange
            if onEditorChange != nil {
                // 输入法上屏前可能反复替换拼音，合并成一次相对上次提交正文的 UTF-16 编辑。
                let manager = undoManagers[documentID]
                let undo = manager?.isUndoing == true || manager?.isRedoing == true
                let origin: EditorChangeOrigin = proposedRange == nil ? .other
                    : textView?.changeOrigin ?? .other
                let range = proposedRange ?? NSRange(location: edit.location, length: edit.length - storage.changeInLength)
                let delta = pendingChange?.delta ?? 0
                let lower = min(range.location, pendingChange?.range.location ?? range.location)
                let upper = max(NSMaxRange(pendingChange?.range ?? NSRange()), NSMaxRange(range) - delta)
                pendingChange = (NSRange(location: lower, length: upper - lower),
                                 delta + storage.changeInLength, undo ? .undoRedo : origin)
            }
            proposedRange = nil
            if let pendingEdits {
                let lower = min(pendingEdits.location, edit.location)
                let upper = max(NSMaxRange(pendingEdits) + storage.changeInLength, NSMaxRange(edit))
                self.pendingEdits = NSRange(location: lower, length: upper - lower)
            } else {
                pendingEdits = edit
            }
        }

        @objc func visibleBoundsDidChange(_ notification: Notification) {
            updateReadingInsets()
            updateProgress()
            if notification.name == NSView.frameDidChangeNotification, let anchor = transitionAnchor {
                restoreViewport(anchor)
            }
        }

        private var transitionAnchor: NSRange? {
            guard let modeAnchor, ProcessInfo.processInfo.systemUptime < modeAnchor.until else { return nil }
            return modeAnchor.range
        }

        @objc func documentFrameChanged(_ notification: Notification) {
            updateProgress()
        }

        func setReadingContext(_ context: ReadingImageContext?, progress: ReadingProgress?) {
            images.reset(context: context)
            if readingProgress !== progress {
                readingProgress = progress
                updateProgress()
            }
        }

        func updateProgress() {
            guard readingProgress != nil, !progressQueued else { return }
            progressQueued = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.progressQueued = false
                guard let progress = self.readingProgress, let view = self.textView,
                      let clip = self.scrollView?.contentView, clip.bounds.height > 0 else { return }
                let distance = view.bounds.height - clip.bounds.height
                let fraction = distance > 1 ? min(1, max(0, clip.bounds.minY / distance)) : 1
                if progress.fraction != fraction { progress.fraction = fraction }
            }
        }

        func updateTheme(_ requested: EditorTheme) {
            pendingTheme = nil
            guard let textView, requested != theme else { return }
            guard !textView.hasMarkedText() else {
                pendingTheme = requested
                return
            }

            let anchor = viewportAnchor(in: textView)
            isApplyingProjection = true
            textView.configureAppearance(requested)
            updateReadingInsets()
            isApplyingProjection = false
            prepareForDisplay(viewportAnchor: anchor)
        }

        // 只读已有的行片段。updateNSView 中调用 characterIndexForInsertion 会重入 SwiftUI 布局。
        private func viewportAnchor(in view: NSTextView) -> Int {
            guard let visible = scrollView?.documentVisibleRect, visible.minY > 0,
                  let layout = view.textLayoutManager, let content = layout.textContentManager else { return 0 }
            let point = CGPoint(x: theme.gutter + 1, y: visible.minY + visible.height * 0.25 - theme.verticalInset)
            let start = content.documentRange.location
            guard let fragment = layout.textLayoutFragment(for: point), fragment.state == .layoutAvailable else {
                guard let viewport = layout.textViewportLayoutController.viewportRange else { return 0 }
                return max(0, content.offset(from: start, to: viewport.location))
            }
            let offset = point.y - fragment.layoutFragmentFrame.minY
            let line = fragment.textLineFragment(forVerticalOffset: offset, requiresExactMatch: false)
            let paragraph = content.offset(from: start, to: fragment.rangeInElement.location)
            guard let line else { return max(0, paragraph) }
            let middle = CGPoint(x: line.typographicBounds.width / 2, y: line.typographicBounds.height / 2)
            return max(0, paragraph + line.characterIndex(for: middle))
        }

        func updateReadingInsets() {
            guard let textView, let scrollView else { return }
            let viewportWidth = scrollView.contentView.bounds.width
            guard viewportWidth > 0 else { return }
            let inset = NSSize(
                width: MarkdownReadingMetrics.textContainerInset(for: viewportWidth),
                height: theme.verticalInset
            )
            guard abs(textView.textContainerInset.width - inset.width) > 0.5
                    || abs(textView.textContainerInset.height - inset.height) > 0.5 else {
                return
            }
            textView.textContainerInset = inset
        }

        func cancelProjection() {
            projectionTask?.cancel()
            projectionTask = nil
            markerWorkItem?.cancel()
            markerWorkItem = nil
        }

        func reportCurrentCompositionState() {
            guard let textView else { return }
            reportCompositionState(for: documentID, isComposing: textView.hasMarkedText())
        }

        func reportCompositionState(for documentID: UUID, isComposing: Bool) {
            if isComposing {
                guard reportedCompositionDocumentID != documentID else { return }
                if let previous = reportedCompositionDocumentID {
                    onCompositionChanged(previous, false)
                }
                reportedCompositionDocumentID = documentID
                onCompositionChanged(documentID, true)
            } else if reportedCompositionDocumentID == documentID {
                reportedCompositionDocumentID = nil
                onCompositionChanged(documentID, false)
                guard let textView, !textView.hasMarkedText() else { return }
                // 取消组字或直接 unmark 时，AppKit 不一定再发选区通知。
                let committed = textView.selectedRange()
                if selection.wrappedValue != committed {
                    selection.wrappedValue = committed
                }
                if projectionTask == nil, pendingEdits != nil {
                    scheduleProjection(for: textView.string)
                }
                if pendingTheme != nil {
                    // 等本次提交的正文、选区和撤销记录同步完成后再改样式。
                    DispatchQueue.main.async { [weak self] in
                        guard let self, let pending = self.pendingTheme else { return }
                        self.updateTheme(pending)
                    }
                }
            }
        }

        func endReportedComposition() {
            guard let documentID = reportedCompositionDocumentID else { return }
            reportedCompositionDocumentID = nil
            onCompositionChanged(documentID, false)
        }

        func scheduleDocumentTransition(
            _ attempt: @escaping @MainActor () -> Bool,
            pendingDocumentID: UUID
        ) {
            documentTransitionWorkItem?.cancel()
            self.pendingDocumentID = pendingDocumentID
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if !attempt() {
                    self.scheduleDocumentTransition(
                        attempt,
                        pendingDocumentID: pendingDocumentID
                    )
                }
            }
            documentTransitionWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: workItem)
        }

        func cancelDocumentTransition() {
            documentTransitionWorkItem?.cancel()
            documentTransitionWorkItem = nil
            pendingDocumentID = nil
        }

        func applyModelState(
            documentID newDocumentID: UUID,
            text newText: Binding<String>,
            selection newSelection: Binding<NSRange>,
            to textView: NSTextView
        ) {
            guard !textView.hasMarkedText() else { return }
            text = newText
            selection = newSelection
            cancelDocumentTransition()
            let previousDocumentID = documentID
            let changedDocument = documentID != newDocumentID
            if changedDocument {
                endReportedComposition()
                self.textView?.editingReadingParagraph = false
                documentID = newDocumentID
                adoptUndoManager(
                    for: textView,
                    leaving: previousDocumentID,
                    entering: newText.wrappedValue
                )
            }

            guard changedDocument || !(textView.string as NSString).isEqual(to: newText.wrappedValue) else { return }

            isApplyingProjection = true
            // 直接拿这一篇稿子自己的撤销栈，不绕 textView.undoManager：后者要靠
            // NSTextView 每次都回头问 delegate 才等价。万一它没问，
            // disable/enableUndoRegistration 动的就是窗口那一份，而这一篇真正的撤销栈
            // 还留着对不上的旧偏移——下一次 ⌘Z 就是越界。
            let undoManager = resolvedUndoManager(for: documentID)
            if changedDocument {
                // 换文档时的整段替换本身不该变成新文档栈里的一步撤销，否则切回来
                // 按 ⌘Z 会把这篇稿子变成上一篇的内容。
                undoManager.disableUndoRegistration()
                textView.string = newText.wrappedValue
                undoManager.enableUndoRegistration()
            } else {
                // 同一篇稿子被模型整体换掉（外部重载、恢复历史版本）：针对旧正文
                // 记下的撤销项已经没办法安全回放，只能清空。
                undoManager.removeAllActions()
                textView.string = newText.wrappedValue
                undoManager.removeAllActions()
            }
            isApplyingProjection = false
            undoBaselines[documentID] = newText.wrappedValue
            prepareForDisplay()
        }

        func prepareForDisplay(viewportAnchor: Int? = nil) {
            guard let textView, let storage = textView.textStorage else { return }
            updateProgress()
            let reuseSpans = viewportAnchor != nil && cachedSource != nil && pendingEdits == nil
            cancelProjection()
            pendingEdits = nil
            proposedRange = nil
            pendingChange = nil
            let source = textView.string
            let selection = viewportAnchor == nil ? selection.wrappedValue : textView.selectedRange()
            let selectedParagraph = activeParagraphRange(in: source, selection: selection)
            let active = theme == .reading && !textView.editingReadingParagraph ? NSRange() : selectedParagraph
            let anchor = viewportAnchor.map { NSRange(location: min($0, storage.length), length: 0) }
            let range = displayRange(in: source, around: anchor ?? selectedParagraph)
            lastProjectedRange = range
            lastActiveParagraph = active

            // 在恢复光标之前固定首屏的缩进、行高和换行，避免下一轮又重排一次。
            if reuseSpans {
                // 长稿的视口外段落由 TextKit 在首次布局时向代理索取样式。
                if storage.length > Self.wholeDocumentLimit, let layout = textView.textLayoutManager {
                    layout.invalidateLayout(for: layout.documentRange)
                }
            } else if storage.length <= Self.wholeDocumentLimit {
                cachedSource = source
                cachedSpans = MarkdownProjection.parse(source)
            } else {
                // 长稿只同步处理光标附近，跨窗口代码围栏由后台完整解析校正。
                cachedSource = nil
                let fragment = range.length > Self.wholeDocumentLimit
                    ? "" : (source as NSString).substring(with: range)
                cachedSpans = MarkdownProjection.parse(fragment).map { span in
                    var result = span
                    result.range.location += range.location
                    for i in result.markerRanges.indices {
                        result.markerRanges[i].location += range.location
                    }
                    return result
                }
                scheduleProjection(for: source, delay: .zero)
            }
            applyProjection(in: range, active: active)
            if let anchor {
                // 侧栏动画会继续改变正文宽度，换行稳定前沿用切换时的同一个字。
                modeAnchor = (anchor, ProcessInfo.processInfo.systemUptime + 0.6)
                restoreViewport(anchor)
            } else {
                restoreSelection()
            }
        }

        private func restoreViewport(_ anchor: NSRange) {
            revealWorkItem?.cancel()
            let reveal = DispatchWorkItem { [weak self] in
                guard let self, let view = self.textView, let window = view.window,
                      let clip = self.scrollView?.contentView, !view.hasMarkedText(),
                      self.pendingEdits == nil, anchor.location <= (view.textStorage?.length ?? 0) else { return }
                view.scrollRangeToVisible(anchor)
                @MainActor func alignAnchor() {
                    let rect = view.firstRect(forCharacterRange: anchor, actualRange: nil)
                    guard rect.height > 0 else { return }
                    let line = view.convert(window.convertFromScreen(rect), from: nil)
                    let origin = line.midY - clip.bounds.height * 0.25
                    view.scroll(NSPoint(x: 0, y: max(0, min(origin, view.bounds.height - clip.bounds.height))))
                }
                alignAnchor()
                // 长稿和含图段落在首次滚动后会修正估算高度。
                if anchor.location > 0 {
                    view.textLayoutManager?.textViewportLayoutController.layoutViewport()
                    alignAnchor()
                }
            }
            revealWorkItem = reveal
            DispatchQueue.main.async(execute: reveal)
        }

        @objc func liveScrollBegan(_ notification: Notification) {
            cancelReveal()
        }

        func cancelReveal() {
            modeAnchor = nil
            revealWorkItem?.cancel()
            revealWorkItem = nil
        }

        private func restoreSelection() {
            guard let textView else { return }
            cancelReveal()
            let length = (textView.string as NSString).length
            let requested = selection.wrappedValue
            let location = min(max(requested.location, 0), length)
            let selectedLength = min(max(requested.length, 0), length - location)
            let range = NSRange(location: location, length: selectedLength)
            textView.setSelectedRange(range)
            // 会话恢复老老实实把光标存在第 18000 个字符，然后编辑器从头顶打开，
            // 光标在看不见的地方——每天第一件事是手动找昨天写到哪儿。滚动要等
            // 布局排到那里，所以放到下一个 runloop。
            let reveal = DispatchWorkItem { [weak self] in
                guard let self, let textView = self.textView,
                      !textView.hasMarkedText(), textView.selectedRange() == range else { return }
                // 一个 runloop 之后正文可能又被换过（比如排队的输入法换文档紧接着
                // 落地），range 必须重新夹一次，否则 scrollRangeToVisible 会越界抛
                // NSRangeException。
                let length = (textView.string as NSString).length
                let location = min(max(range.location, 0), length)
                let clamped = NSRange(
                    location: location,
                    length: min(max(range.length, 0), length - location)
                )
                textView.scrollRangeToVisible(clamped)
                if clamped.location > 0 {
                    textView.centerSelectionInVisibleArea(nil)
                }
            }
            revealWorkItem = reveal
            DispatchQueue.main.async(execute: reveal)
        }

        // MARK: 撤销栈
        //
        // 改动前 applyModelState 只要换文档就 removeAllActions()，也就是每一次
        // ⌘⇧[ / ⌘⇧] / 点标签都把撤销历史清空。这里改成每篇稿子一个 UndoManager，
        // 由 NSTextViewDelegate 的 undoManager(for:) 交给 text view。

        func undoManager(for view: NSTextView) -> UndoManager? {
            resolvedUndoManager(for: documentID)
        }

        func adoptUndoManager(
            for textView: NSTextView,
            leaving previousDocumentID: UUID?,
            entering text: String
        ) {
            // previous 必须按「上一个 documentID」去查表拿：调用点已经把 documentID
            // 改成新的了，此刻再问 textView.undoManager，只要 NSTextView 正常回头问
            // delegate，拿到的就是新的那一份。
            let previous = previousDocumentID.flatMap { undoManagers[$0] }
            let manager = resolvedUndoManager(for: documentID)

            // NSTextView 正常情况下每次都会重新问 delegate 要撤销栈。万一它把上一份
            // 缓存住了，上一篇稿子记下的编辑就会在这一篇里被 replay 出来——那是改坏
            // 内容，不是丢历史。核对一次，没换成功就退回旧行为直接清空，最坏情况
            // 等于改动前，不会更糟。
            if let previous, previous !== manager, textView.undoManager === previous {
                previous.removeAllActions()
            }

            // 后台标签可能已载入外部更新。旧撤销项的偏移在新正文上可能越界。
            if (undoBaselines[documentID] as NSString?)?.isEqual(to: text) != true {
                manager.removeAllActions()
            }
            undoBaselines[documentID] = text
        }

        func discardUndoManagers() {
            for manager in undoManagers.values {
                manager.removeAllActions()
            }
            undoManagers.removeAll()
            undoManagerOrder.removeAll()
            undoBaselines.removeAll()
        }

        private func resolvedUndoManager(for id: UUID) -> UndoManager {
            if let existing = undoManagers[id] {
                undoManagerOrder.removeAll { $0 == id }
                undoManagerOrder.append(id)
                return existing
            }
            let manager = UndoManager()
            manager.levelsOfUndo = 120
            undoManagers[id] = manager
            undoManagerOrder.append(id)
            // 每个撤销栈都攥着整段整段的正文，不能无限留着。刚刚追加的这一份永远
            // 在队尾，不会被自己淘汰掉。
            while undoManagerOrder.count > 8 {
                let evicted = undoManagerOrder.removeFirst()
                undoManagers[evicted]?.removeAllActions()
                undoManagers.removeValue(forKey: evicted)
                undoBaselines.removeValue(forKey: evicted)
            }
            return manager
        }

        private func scheduleProjection(for source: String, delay: Duration = .milliseconds(40)) {
            cancelProjection()
            let previous = cachedSource
            let spans = cachedSpans
            projectionTask = Task.detached(priority: .userInitiated) { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                let result = previous.map {
                    MarkdownProjection.updating(source, previousSource: $0, previousSpans: spans)
                } ?? (MarkdownProjection.parse(source), nil)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    self.projectionTask = nil
                    guard let view = self.textView, !view.hasMarkedText(),
                          (view.string as NSString).isEqual(to: source) else { return }
                    self.finishProjection(result.0, source: source, changed: result.1)
                }
            }
        }

        private func finishProjection(_ spans: [MarkdownSpan], source: String, changed: NSRange?) {
            guard let textView else { return }
            let selected = activeParagraphRange(in: source, selection: textView.selectedRange())
            let active = theme == .reading && !textView.editingReadingParagraph ? NSRange() : selected
            let visible = visibleRange(in: textView, fallback: selected)
            let text = source as NSString
            let length = text.length
            let delta = length - (cachedSource?.utf16.count ?? length)
            let preview = cachedSource == nil && pendingEdits == nil ? cachedSpans : nil
            cachedSource = source
            cachedSpans = spans
            var changed = changed
            if let parsed = changed, let pendingEdits, valid(pendingEdits, within: length) {
                let affected = text.paragraphRange(for: pendingEdits)
                changed = parsed.length == 0 ? affected : NSUnionRange(parsed, affected)
            }
            pendingEdits = nil

            // 沿用本次输入之前已经排好版的区域，位置和长度都使用新正文坐标。
            if let changed, var previous = lastProjectedRange,
               changed.length <= Self.wholeDocumentLimit,
               previous.location <= changed.location,
               NSMaxRange(previous) + delta >= NSMaxRange(changed) {
                previous.length += delta
                if contains(visible, in: previous),
                   length > Self.wholeDocumentLimit || previous.length == length {
                    if lastActiveParagraph.location >= NSMaxRange(changed) - delta {
                        lastActiveParagraph.location += delta
                    } else if NSMaxRange(lastActiveParagraph) > changed.location {
                        lastActiveParagraph = NSRange(location: changed.location, length: 0)
                    }
                    lastProjectedRange = previous
                    applyProjection(in: changed, active: active)
                    updateActiveMarkers(to: active)
                    return
                }
            }

            if let preview, let range = lastProjectedRange, contains(visible, in: range),
               spansInParagraphs(range).elementsEqual(preview) {
                updateActiveMarkers(to: active)
                return
            }
            let range = displayRange(in: source, around: visible)
            lastProjectedRange = range
            applyProjection(in: range, active: active)
            lastActiveParagraph = active
        }

        fileprivate func scheduleMarkerUpdate() {
            guard !isApplyingProjection, projectionTask == nil,
                  cachedSource != nil, textView?.hasMarkedText() == false else { return }
            markerWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let view = self.textView, let source = self.cachedSource,
                      !view.hasMarkedText(), self.projectionTask == nil else { return }
                let active = self.theme == .reading && !view.editingReadingParagraph ? NSRange()
                    : self.activeParagraphRange(in: source, selection: view.selectedRange())
                self.updateActiveMarkers(to: active)
            }
            markerWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.015, execute: work)
        }

        private func updateActiveMarkers(to active: NSRange) {
            guard let textView, let storage = textView.textStorage,
                  lastActiveParagraph != active else { return }
            isApplyingProjection = true
            let previous = lastActiveParagraph
            lastActiveParagraph = active
            for range in [previous, active] where range.length > 0 {
                let spans = spansInParagraphs(range)
                guard !spans.isEmpty else { continue }
                storage.beginEditing()
                applyMarkers(spans, in: range, active: active, to: storage)
                storage.endEditing()
            }
            isApplyingProjection = false
        }

        // 范围按整段切分。普通标记不会跨行，只有代码围栏可能从上一段延续进来。
        private func spansInParagraphs(_ range: NSRange) -> ArraySlice<MarkdownSpan> {
            var lower = 0
            var upper = cachedSpans.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if cachedSpans[middle].range.location < range.location {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            if lower > 0, cachedSpans[lower - 1].type == .fencedCode,
               NSMaxRange(cachedSpans[lower - 1].range) > range.location {
                lower -= 1
            }
            return cachedSpans[lower...].prefix { $0.range.location < NSMaxRange(range) }
        }

        // 长稿滚动时，TextKit 首次排版每段就拿到最终样式。滚动结束后再改
        // NSTextStorage 会重新估算前面几千个字的高度，让刚找到的句子跑出视口。
        func textContentStorage(
            _ content: NSTextContentStorage, textParagraphWith range: NSRange
        ) -> NSTextParagraph? {
            guard let storage = content.textStorage, range.length > 0,
                  valid(range, within: storage.length) else { return nil }
            // 只调整 TextKit 的显示段，避免在空行输入时继承压缩的行高。
            if theme == .reading, range.length <= 2 {
                let line = storage.attributedSubstring(from: range).string
                if (line == "\n" || line == "\r" || line == "\r\n"),
                   !spansInParagraphs(range).contains(where: { $0.type == .fencedCode }) {
                    let gap = bodyStyle.mutableCopy() as! NSMutableParagraphStyle
                    gap.minimumLineHeight = 18
                    gap.maximumLineHeight = 18
                    return NSTextParagraph(attributedString: NSAttributedString(
                        string: line, attributes: [.font: theme.bodyFont, .paragraphStyle: gap]
                    ))
                }
            }
            guard let projected = lastProjectedRange, pendingEdits == nil,
                  textView?.hasMarkedText() == false else { return nil }
            let outside = storage.length > Self.wholeDocumentLimit && !contains(range, in: projected)
            let active = NSIntersectionRange(lastActiveParagraph, range).length > 0
            let reading = theme == .reading && !active
            guard outside || reading else { return nil }
            let spans = spansInParagraphs(range)
            guard outside || !spans.isEmpty else { return nil }
            let source = storage.attributedSubstring(from: range).string
            let paragraph = NSMutableAttributedString(string: source, attributes: [
                .font: theme.bodyFont,
                .foregroundColor: theme.ink,
                .paragraphStyle: bodyStyle
            ])
            if !spans.isEmpty {
                let local = spans.map { span in
                    var local = span
                    local.range = NSIntersectionRange(span.range, range)
                    local.range.location -= range.location
                    local.markerRanges = span.markerRanges.compactMap {
                        guard contains($0, in: range) else { return nil }
                        return NSRange(location: $0.location - range.location, length: $0.length)
                    }
                    return local
                }
                for span in local {
                    applyStyle(for: span, to: paragraph, baseParagraphStyle: bodyStyle)
                }
                let full = NSRange(location: 0, length: range.length)
                if reading {
                    renderReadingParagraph(paragraph, spans: local)
                } else {
                    applyMarkers(local[...], in: full, active: active ? full : NSRange(), to: paragraph)
                }
            }
            return NSTextParagraph(attributedString: paragraph)
        }

        // TextKit 要求显示段和源段的 UTF-16 长度一致。只在显示副本中折叠语法，
        // 让选区、查找、撤销和保存都沿用原稿坐标。
        private func renderReadingParagraph(_ paragraph: NSMutableAttributedString, spans: [MarkdownSpan]) {
            let original = paragraph.string as NSString
            let full = NSRange(location: 0, length: paragraph.length)
            func fold(_ range: NSRange) {
                guard range.length > 0 else { return }
                paragraph.replaceCharacters(in: range, with: String(repeating: "\u{200B}", count: range.length))
                paragraph.removeAttribute(.underlineStyle, range: range)
            }

            for span in spans {
                switch span.type {
                case .heading:
                    paragraph.addAttribute(.paragraphStyle, value: bodyStyle, range: full)
                case .unorderedList:
                    if let first = span.markerRanges.first { paragraph.replaceCharacters(in: first, with: "•") }
                    continue
                case .orderedList:
                    continue
                case .blockquote:
                    let quote = bodyStyle.mutableCopy() as! NSMutableParagraphStyle
                    quote.firstLineHeadIndent += 20
                    quote.headIndent += 20
                    paragraph.addAttributes([.paragraphStyle: quote, .foregroundColor: NSColor(white: 0.38, alpha: 1)], range: full)
                case .thematicBreak:
                    fold(span.range)
                    let rule = NSRange(location: span.range.location, length: min(3, span.range.length))
                    paragraph.replaceCharacters(in: rule, with: "———")
                    paragraph.addAttribute(.foregroundColor, value: NSColor.lightGray, range: rule)
                    continue
                case .image:
                    let markdown = original.substring(with: span.range)
                    if let image = images.image(for: markdown, onLoad: { [weak self] in
                        self?.refreshImage(markdown)
                    }) {
                        let attachment = NSTextAttachment()
                        let width = (textView?.textContainer?.size.width ?? 0) - 2 * theme.gutter
                        let scale = min(1, max(1, width) / image.size.width, 420 / image.size.height)
                        attachment.image = image
                        attachment.bounds = CGRect(x: 0, y: 0, width: image.size.width * scale,
                                                   height: image.size.height * scale)
                        fold(span.range)
                        paragraph.replaceCharacters(in: NSRange(location: span.range.location, length: 1),
                                                    with: NSAttributedString(attachment: attachment))
                        let current = paragraph.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
                        let style = (current ?? bodyStyle).mutableCopy() as! NSMutableParagraphStyle
                        style.minimumLineHeight = max(style.minimumLineHeight, attachment.bounds.height + 8)
                        paragraph.addAttribute(.paragraphStyle, value: style, range: full)
                        continue
                    }
                    if markdown.hasPrefix("![](") {
                        fold(span.range)
                        paragraph.replaceCharacters(in: NSRange(location: span.range.location, length: 3), with: "［图］")
                        continue
                    }
                case .italic:
                    paragraph.addAttribute(.obliqueness, value: 0.15, range: span.range)
                default:
                    break
                }
                for var marker in visualMarkerRanges(for: span) {
                    switch span.type {
                    case .heading, .blockquote:
                        if NSMaxRange(marker) < NSMaxRange(span.range),
                           [0x20, 0x09].contains(original.character(at: NSMaxRange(marker))) {
                            marker.length += 1
                        }
                    default: break
                    }
                    fold(marker)
                }
            }
        }

        private func refreshImage(_ markdown: String) {
            guard theme == .reading, let view = textView, let storage = view.textStorage,
                  let source = cachedSource, !view.hasMarkedText(), pendingEdits == nil else { return }
            let text = source as NSString
            let anchor = transitionAnchor ?? NSRange(location: viewportAnchor(in: view), length: 0)
            var aboveAnchor = false
            isApplyingProjection = true
            defer { isApplyingProjection = false }
            for span in cachedSpans where span.type == .image && valid(span.range, within: storage.length) {
                if text.substring(with: span.range) == markdown {
                    aboveAnchor = aboveAnchor || span.range.location < anchor.location
                    storage.edited(.editedAttributes, range: span.range, changeInLength: 0)
                }
            }
            if aboveAnchor { restoreViewport(anchor) }
        }

        private func applyProjection(in projectionRange: NSRange, active: NSRange) {
            guard let textView, let storage = textView.textStorage,
                  valid(projectionRange, within: storage.length), !textView.hasMarkedText() else { return }
            let spans = spansInParagraphs(projectionRange)
            let paragraphStyle = bodyStyle
            let body: [NSAttributedString.Key: Any] = [
                .font: theme.bodyFont,
                .foregroundColor: theme.ink,
                .paragraphStyle: paragraphStyle
            ]
            // 正文通常已继承正确样式。完整核对属性，避免漏掉删除标记或粘贴后的残留格式。
            if spans.isEmpty, projectionRange.length > 0 {
                var effective = NSRange()
                let current = storage.attributes(
                    at: projectionRange.location, longestEffectiveRange: &effective, in: projectionRange
                )
                if effective == projectionRange, (body as NSDictionary).isEqual(to: current) {
                    if !(body as NSDictionary).isEqual(to: textView.typingAttributes) {
                        textView.typingAttributes = body
                    }
                    return
                }
            }
            isApplyingProjection = true
            storage.beginEditing()
            storage.setAttributes(body, range: projectionRange)

            for span in spans where valid(span.range, within: storage.length) {
                let visibleRange = NSIntersectionRange(span.range, projectionRange)
                guard visibleRange.length > 0 else { continue }
                applyStyle(
                    for: MarkdownSpan(
                        type: span.type,
                        range: visibleRange,
                        markerRanges: span.markerRanges
                    ),
                    to: storage,
                    baseParagraphStyle: paragraphStyle
                )
            }

            applyMarkers(spans, in: projectionRange, active: active, to: storage)
            storage.endEditing()
            textView.typingAttributes = body
            isApplyingProjection = false
        }

        private func applyMarkers(
            _ spans: ArraySlice<MarkdownSpan>,
            in range: NSRange,
            active: NSRange,
            to storage: NSMutableAttributedString
        ) {
            for span in spans {
                for markerRange in visualMarkerRanges(for: span) where valid(markerRange, within: storage.length) {
                    guard NSIntersectionRange(markerRange, range).length > 0 else { continue }
                    let isActive = NSIntersectionRange(markerRange, active).length > 0
                    let color: NSColor
                    switch span.type {
                    case .heading:
                        color = isActive ? .secondaryLabelColor : .clear
                    case .unorderedList, .orderedList:
                        color = .secondaryLabelColor
                    case .thematicBreak:
                        color = .separatorColor
                    default:
                        color = isActive ? .tertiaryLabelColor : .clear
                    }
                    storage.addAttribute(
                        .foregroundColor,
                        value: color,
                        range: markerRange
                    )
                }
            }
        }

        private func applyStyle(
            for span: MarkdownSpan,
            to storage: NSMutableAttributedString,
            baseParagraphStyle: NSParagraphStyle
        ) {
            switch span.type {
            case .heading(let level):
                let headingFont = theme.headingFont(level: level)
                let headingStyle = baseParagraphStyle.mutableCopy() as! NSMutableParagraphStyle
                storage.addAttribute(.font, value: headingFont, range: span.range)
                if let markerRange = span.markerRanges.first {
                    var prefixRange = markerRange
                    let separatorLocation = NSMaxRange(markerRange)
                    if separatorLocation < NSMaxRange(span.range) {
                        let separator = (storage.string as NSString).character(at: separatorLocation)
                        if separator == 0x20 || separator == 0x09 {
                            prefixRange.length += 1
                        }
                    }
                    let prefix = (storage.string as NSString).substring(with: prefixRange)
                    // 语法标签留在左侧边栏，字号和位置不随活动段落切换。
                    let marker = theme == .writing ? KuaidaoEditorAppearance.headingMarkerFont : EditorTheme.readingMarkerFont
                    let width = (prefix as NSString).size(withAttributes: [.font: marker]).width
                    headingStyle.firstLineHeadIndent = max(0, theme.gutter - width)
                    storage.addAttribute(.font, value: marker, range: prefixRange)
                }
                storage.addAttributes([
                    .foregroundColor: theme.heading,
                    .paragraphStyle: headingStyle
                ], range: span.range)
            case .bold:
                addFontTrait(.boldFontMask, range: span.range, to: storage)
            case .italic:
                addFontTrait(.italicFontMask, range: span.range, to: storage)
            case .unorderedList, .orderedList:
                storage.addAttribute(
                    .foregroundColor,
                    value: theme.ink,
                    range: span.range
                )
            case .blockquote:
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: span.range)
            case .inlineCode:
                storage.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: theme.codeFontSize, weight: .regular),
                    .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.12)
                ], range: span.range)
            case .fencedCode:
                storage.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: theme.codeFontSize, weight: .regular),
                    .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.10),
                    .foregroundColor: theme.ink
                ], range: span.range)
            case .thematicBreak:
                storage.addAttribute(.foregroundColor, value: NSColor.separatorColor, range: span.range)
            case .link:
                storage.addAttributes([
                    .foregroundColor: theme.link,
                    .underlineStyle: NSUnderlineStyle.single.rawValue
                ], range: span.range)
            case .image:
                storage.addAttribute(
                    .foregroundColor,
                    value: theme.link,
                    range: span.range
                )
            }
        }

        private func addFontTrait(
            _ trait: NSFontTraitMask,
            range: NSRange,
            to storage: NSMutableAttributedString
        ) {
            storage.enumerateAttribute(.font, in: range) { value, subrange, _ in
                guard let font = value as? NSFont else { return }
                let converted = theme == .reading && trait == .boldFontMask
                    ? EditorTheme.readingFont(size: font.pointSize, emphasized: true)
                    : NSFontManager.shared.convert(font, toHaveTrait: trait)
                storage.addAttribute(.font, value: converted, range: subrange)
            }
        }

        private func visualMarkerRanges(for span: MarkdownSpan) -> [NSRange] {
            var ranges = span.markerRanges
            switch span.type {
            case .link, .image:
                guard span.markerRanges.count >= 3,
                      let destinationOpening = span.markerRanges.dropLast().last,
                      let destinationClosing = span.markerRanges.last else {
                    return ranges
                }
                let destinationStart = NSMaxRange(destinationOpening)
                if destinationClosing.location > destinationStart {
                    ranges.append(NSRange(
                        location: destinationStart,
                        length: destinationClosing.location - destinationStart
                    ))
                }
            default:
                break
            }
            return ranges
        }

        private func activeParagraphRange(in source: String, selection: NSRange) -> NSRange {
            let text = source as NSString
            let length = text.length
            guard length > 0 else { return NSRange(location: 0, length: 0) }
            let location = min(max(selection.location, 0), length)
            // 光标停在文末那一空行时（写作时它基本一直在那儿），旧代码的 length - 1
            // 会把活动段落退回上一段。如果上一段是标题，标题就被当成活动段落：#
            // 冒出来、悬挂缩进撤掉，于是你在标题下面敲个回车，标题自己横向跳一下。
            // 让文末空行做它自己的段落。
            if location == length,
               text.character(at: length - 1) == 0x0A
                || text.character(at: length - 1) == 0x0D {
                return NSRange(location: length, length: 0)
            }
            return text.paragraphRange(
                for: NSRange(location: min(location, length - 1), length: 0)
            )
        }

        private func visibleRange(in view: NSTextView, fallback: NSRange) -> NSRange {
            guard let length = view.textStorage?.length, length > Self.wholeDocumentLimit,
                  let layout = view.textLayoutManager, let content = layout.textContentManager,
                  let viewport = layout.textViewportLayoutController.viewportRange else { return fallback }
            let start = content.documentRange.location
            let lower = content.offset(from: start, to: viewport.location)
            let upper = content.offset(from: start, to: viewport.endLocation)
            guard lower >= 0, upper > lower, upper <= length else { return fallback }
            return NSRange(location: lower, length: upper - lower)
        }

        private func displayRange(in source: String, around range: NSRange) -> NSRange {
            let text = source as NSString
            guard text.length > Self.wholeDocumentLimit else {
                return NSRange(location: 0, length: text.length)
            }
            let lower = max(0, range.location - 4_096)
            let upper = min(text.length, NSMaxRange(range) + 4_096)
            return text.paragraphRange(for: NSRange(location: lower, length: upper - lower))
        }

        private func contains(_ range: NSRange, in container: NSRange) -> Bool {
            range.location >= container.location && NSMaxRange(range) <= NSMaxRange(container)
        }

        private func valid(_ range: NSRange, within length: Int) -> Bool {
            range.location >= 0 && range.length >= 0 && NSMaxRange(range) <= length
        }
    }
}

@MainActor
final class MarkdownNSTextView: NSTextView {
    var onImportImage: ((EditorImageImport) -> String?)?
    var onCompositionStateChanged: ((Bool) -> Void)?
    var onPolish: (() -> Void)?
    fileprivate private(set) var changeOrigin: EditorChangeOrigin = .typing

    override func menu(for event: NSEvent) -> NSMenu? {
        let range = selectedRange()
        let menu = super.menu(for: event)
        guard let coordinator = delegate as? MarkdownTextView.Coordinator,
              coordinator.pendingDocumentID == nil,
              range.length > 0, range == selectedRange(), selectedRanges.count == 1,
              onPolish != nil, !hasMarkedText(), isEditable else { return menu }
        let result = menu ?? NSMenu()
        let item = NSMenuItem(title: "顺一下", action: #selector(requestPolish), keyEquivalent: "")
        item.target = self
        item.representedObject = (coordinator.documentID, range)
        result.insertItem(.separator(), at: 0)
        result.insertItem(item, at: 0)
        return result
    }

    @objc private func requestPolish(_ item: NSMenuItem) {
        guard let (id, range) = item.representedObject as? (UUID, NSRange),
              let coordinator = delegate as? MarkdownTextView.Coordinator,
              id == coordinator.documentID, coordinator.pendingDocumentID == nil,
              range == selectedRange(), window?.firstResponder === self, !hasMarkedText() else { return }
        onPolish?()
    }

    func canPolish(documentID: UUID, range: NSRange, original: String) -> Bool {
        guard let coordinator = delegate as? MarkdownTextView.Coordinator,
              coordinator.documentID == documentID, coordinator.pendingDocumentID == nil,
              !coordinator.isApplyingProjection, !hasMarkedText(), isEditable,
              window?.firstResponder === self, selectedRanges.count == 1,
              range.length > 0, selectedRange() == range,
              let indices = Range(range, in: string) else { return false }
        return string[indices].utf16.elementsEqual(original.utf16)
    }

    func applyPolish(documentID: UUID, range: NSRange, original: String, replacement: String) -> Bool {
        guard canPolish(documentID: documentID, range: range, original: original),
              !replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              original != replacement, let textStorage else { return false }
        breakUndoCoalescing()
        guard shouldChangeText(in: range, replacementString: replacement) else { return false }
        changeOrigin = .polish
        defer { changeOrigin = .typing }
        textStorage.replaceCharacters(in: range, with: replacement)
        setSelectedRange(NSRange(location: range.location + replacement.utf16.count, length: 0))
        didChangeText()
        undoManager?.setActionName("顺一下")
        breakUndoCoalescing()
        return true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private var highlightedParagraph = NSRect.zero
    private var insertionHeight = MarkdownReadingMetrics.caretHeight(for: KuaidaoEditorAppearance.bodyFont())
    private(set) var theme: EditorTheme = .writing
    fileprivate(set) var editingReadingParagraph = false

    override var shouldDrawInsertionPoint: Bool {
        (theme == .writing || editingReadingParagraph) && super.shouldDrawInsertionPoint
    }

    private func setReadingEdit(_ editing: Bool) {
        guard theme == .reading, editingReadingParagraph != editing else { return }
        editingReadingParagraph = editing
        updateInsertionPointStateAndRestartTimer(true)
        (delegate as? MarkdownTextView.Coordinator)?.scheduleMarkerUpdate()
    }

    override func mouseDown(with event: NSEvent) {
        (delegate as? MarkdownTextView.Coordinator)?.cancelReveal()
        super.mouseDown(with: event)
        if !hasMarkedText() { setReadingEdit(selectedRange().length == 0) }
    }

    override func cancelOperation(_ sender: Any?) {
        guard theme == .reading, editingReadingParagraph, !hasMarkedText() else {
            super.cancelOperation(sender)
            return
        }
        breakUndoCoalescing()
        setReadingEdit(false)
    }

    override func keyDown(with event: NSEvent) {
        if theme == .reading, !hasMarkedText(), event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if event.keyCode == 53, editingReadingParagraph {
                cancelOperation(nil)
                return
            }
            if !editingReadingParagraph, selectedRange().length == 0 {
                switch event.keyCode {
                case 49:
                    if event.modifierFlags.contains(.shift) { scrollPageUp(nil) } else { scrollPageDown(nil) }
                    return
                case 125: scrollLineDown(nil); return
                case 126: scrollLineUp(nil); return
                case 116, 121, 115, 119, 53: break
                default: setReadingEdit(true)
                }
            }
        }
        super.keyDown(with: event)
    }

    fileprivate func configureAppearance(_ value: EditorTheme) {
        theme = value
        editingReadingParagraph = false
        appearance = NSAppearance(named: theme == .writing ? .darkAqua : .aqua)
        backgroundColor = theme.paper
        defaultParagraphStyle = theme.paragraphStyle()
        insertionPointColor = theme.ink
        insertionHeight = MarkdownReadingMetrics.caretHeight(for: theme.bodyFont)
        highlightedParagraph = .zero
        needsDisplay = true
    }

    // 单移光标时 AppKit 可能只刷新插入点图层，正文背景不会收到绘制请求。
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        updateParagraphBackground()
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        updateParagraphBackground()
    }

    private func updateParagraphBackground() {
        guard theme == .writing else { return }
        let next = currentParagraphRect()
        guard next != highlightedParagraph else { return }
        setNeedsDisplay(highlightedParagraph, avoidAdditionalLayout: true)
        highlightedParagraph = next
        setNeedsDisplay(next, avoidAdditionalLayout: true)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard highlightedParagraph.intersects(rect) else { return }
        KuaidaoEditorAppearance.currentParagraph.setFill()
        highlightedParagraph.intersection(rect).fill()
    }

    private func currentParagraphRect() -> NSRect {
        let caret = selectedRange()
        guard caret.length == 0, let length = textStorage?.length, caret.location <= length,
              let layout = textLayoutManager, let content = layout.textContentManager else { return .zero }
        let inset = textContainerOrigin.x + MarkdownReadingMetrics.syntaxGutterWidth
        var rect = NSRect(x: inset, y: textContainerOrigin.y, width: max(0, bounds.width - 2 * inset),
                          height: MarkdownReadingMetrics.bodyLineHeight)
        guard length > 0 else { return rect }

        // 首次定位时 viewportRange 可能仍为空，段落本身却已排好。只读已有布局。
        guard let location = content.location(content.documentRange.location, offsetBy: min(caret.location, length - 1)),
              let fragment = layout.textLayoutFragment(for: location), fragment.state == .layoutAvailable
        else { return .zero }
        rect.origin.y += fragment.layoutFragmentFrame.minY
        rect.size.height = fragment.layoutFragmentFrame.height
        // TextKit 把文末换行后的空行附在上一段的末尾。
        if let last = fragment.textLineFragments.last, last.characterRange.length == 0 {
            if caret.location == length {
                rect.origin.y += last.typographicBounds.minY
                rect.size.height = last.typographicBounds.height
            } else {
                rect.size.height = last.typographicBounds.minY
            }
        }
        return rect
    }

    // 在不同字号的行框内保持插入点高度一致并居中。
    private func normalizedInsertionRect(_ rect: NSRect) -> NSRect {
        guard rect.height > 0 else { return rect }
        let height = theme == .reading ? min(insertionHeight, rect.height) : insertionHeight
        return NSRect(
            x: rect.origin.x,
            y: rect.midY - height / 2,
            width: rect.width,
            height: height
        )
    }

    override func drawInsertionPoint(
        in rect: NSRect,
        color: NSColor,
        turnedOn flag: Bool
    ) {
        super.drawInsertionPoint(
            in: normalizedInsertionRect(rect),
            color: color,
            turnedOn: flag
        )
    }

    override func setNeedsDisplay(
        _ invalidRect: NSRect,
        avoidAdditionalLayout flag: Bool
    ) {
        // AppKit 会用 NSZeroRect 当空操作信号，别把它撑成一个 2×2 的重画区。
        guard !invalidRect.isEmpty else {
            super.setNeedsDisplay(invalidRect, avoidAdditionalLayout: flag)
            return
        }
        // 光标现在可能比它所在的行框高（空行、代码块里）。闪烁时如果只失效原来
        // 那一块，屏幕上会留下残影，所以并上放大后的矩形一起重画。
        super.setNeedsDisplay(
            invalidRect
                .union(normalizedInsertionRect(invalidRect))
                .insetBy(dx: -1, dy: -1),
            avoidAdditionalLayout: flag
        )
    }

    override func setMarkedText(
        _ string: Any,
        selectedRange: NSRange,
        replacementRange: NSRange
    ) {
        super.setMarkedText(
            string,
            selectedRange: selectedRange,
            replacementRange: replacementRange
        )
        onCompositionStateChanged?(hasMarkedText())
    }

    override func unmarkText() {
        super.unmarkText()
        onCompositionStateChanged?(false)
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        super.insertText(insertString, replacementRange: replacementRange)
        onCompositionStateChanged?(hasMarkedText())
    }

    override func insertTab(_ sender: Any?) {
        window?.selectKeyView(following: self)
    }

    override func insertBacktab(_ sender: Any?) {
        window?.selectKeyView(preceding: self)
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        var types = super.readablePasteboardTypes
        for type in [NSPasteboard.PasteboardType.png, .tiff, .fileURL]
            where !types.contains(type) {
            types.append(type)
        }
        return types
    }

    override func paste(_ sender: Any?) {
        changeOrigin = .other
        defer { changeOrigin = .typing }
        if importImage(from: .general) { return }
        super.paste(sender)
    }

    override func readSelection(
        from pasteboard: NSPasteboard,
        type: NSPasteboard.PasteboardType
    ) -> Bool {
        let previous = changeOrigin
        changeOrigin = .other
        defer { changeOrigin = previous }
        if [.png, .tiff, .fileURL].contains(type), importImage(from: pasteboard) {
            return true
        }
        return super.readSelection(from: pasteboard, type: type)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        canImportImage(from: sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        changeOrigin = .other
        defer { changeOrigin = .typing }
        let insertionIndex = dropInsertionIndex(atWindowPoint: sender.draggingLocation)
        if importDroppedImage(
            from: sender.draggingPasteboard,
            at: insertionIndex
        ) {
            return true
        }
        return super.performDragOperation(sender)
    }

    func dropInsertionIndex(atWindowPoint point: NSPoint) -> Int {
        let localPoint = convert(point, from: nil)
        return min(
            max(characterIndexForInsertion(at: localPoint), 0),
            (string as NSString).length
        )
    }

    func importDroppedImage(
        from pasteboard: NSPasteboard,
        at insertionIndex: Int
    ) -> Bool {
        let documentLength = (string as NSString).length
        let clampedIndex = min(max(insertionIndex, 0), documentLength)
        return importImage(
            from: pasteboard,
            replacementRange: NSRange(location: clampedIndex, length: 0)
        )
    }

    private func canImportImage(from pasteboard: NSPasteboard) -> Bool {
        imageFileURL(from: pasteboard) != nil || NSImage(pasteboard: pasteboard) != nil
    }

    private func importImage(
        from pasteboard: NSPasteboard,
        replacementRange: NSRange? = nil
    ) -> Bool {
        guard let onImportImage else { return false }
        let imported: EditorImageImport

        if let fileURL = imageFileURL(from: pasteboard) {
            imported = .file(fileURL)
        } else if let pngData = pasteboard.data(forType: .png) {
            imported = .pngData(pngData, suggestedFilename: "粘贴图片.png")
        } else if let image = NSImage(pasteboard: pasteboard),
                  let tiffData = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiffData),
                  let pngData = bitmap.representation(using: .png, properties: [:]) {
            imported = .pngData(pngData, suggestedFilename: "粘贴图片.png")
        } else {
            return false
        }

        guard let markdown = onImportImage(imported) else { return true }
        let targetRange = replacementRange ?? selectedRange()
        insertText(markdown, replacementRange: targetRange)
        setSelectedRange(NSRange(
            location: targetRange.location + (markdown as NSString).length,
            length: 0
        ))
        return true
    }

    private func imageFileURL(from pasteboard: NSPasteboard) -> URL? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]
        return pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: options
        )?.compactMap { $0 as? URL }.first
    }
}
