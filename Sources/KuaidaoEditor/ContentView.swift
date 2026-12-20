import AppKit
import KuaidaoCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var appModel: AppModel
    @State var columnVisibility = NavigationSplitViewVisibility.detailOnly
    @State private var writingColumns: NavigationSplitViewVisibility?
    @State private var readingProgress = ReadingProgress()
    @State private var detailWidth: CGFloat = 0
    @FocusState private var editorFocused: Bool

    private var reading: Bool { appModel.theme == .reading }
    private var readingManuscript: Bool { reading && appModel.selectedTabID != nil }
    private var palette: KuaidaoPalette { KuaidaoPalette(theme: appModel.theme) }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            VStack(spacing: 0) {
                ManuscriptSidebar(appModel: appModel) { editorFocused = true }
                    .equatable()
                    .id(appModel.workspaceURL)
                KuaidaoRule()
                if !reading, sidebarVisible, let index = appModel.selectedTabIndex {
                    let tab = appModel.tabs[index]
                    WritingStatisticsBar(text: tab.buffer.text, selection: tab.selection, inSidebar: true)
                        .id(tab.id)
                }
                HStack(spacing: 2) {
                    ForEach(EditorTheme.allCases, id: \.self) { theme in
                        let selected = appModel.theme == theme
                        Button {
                            if !selected { appModel.theme = theme }
                        } label: {
                            Label(theme == .writing ? "写作" : "阅读",
                                  systemImage: theme == .writing ? "pencil.line" : "book")
                                .labelStyle(.titleAndIcon)
                                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? palette.highlight : palette.mutedInk)
                                .frame(maxWidth: .infinity, minHeight: 30)
                                .background(selected ? palette.paper : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help(theme == .writing ? "写作模式 · 深色苹方（⇧⌘R 切换）" : "阅读模式 · 霞鹜文楷（⇧⌘R 切换）")
                    }
                }
                .padding(3)
                .background(palette.rule, in: RoundedRectangle(cornerRadius: 9))
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .background(palette.sidebarPaper)
            .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 320)
        } detail: {
            editorArea
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
        }
        .onChange(of: readingManuscript, initial: true) {
            if readingManuscript {
                writingColumns = columnVisibility
                columnVisibility = .detailOnly
            } else if let writingColumns {
                columnVisibility = writingColumns
                self.writingColumns = nil
            }
        }
        .onChange(of: appModel.workspaceURL) {
            if appModel.workspaceURL != nil, appModel.tabs.isEmpty {
                columnVisibility = .all
            }
        }
        .preferredColorScheme(reading ? .light : .dark)
        .toolbar { toolbarContent }
        .toolbarBackground(palette.paper, for: .windowToolbar)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .tint(palette.accent)
        .environment(\.colorScheme, reading ? .light : .dark)
        .alert(
            "猫头鹰编辑器",
            isPresented: Binding(
                get: { appModel.alertMessage != nil },
                set: { if !$0 { appModel.alertMessage = nil } }
            )
        ) {
            Button("好") { appModel.alertMessage = nil }
        } message: {
            Text(appModel.alertMessage ?? "")
        }
        .sheet(item: $appModel.conflict) { conflict in
            ConflictResolutionView(conflict: conflict)
                .environmentObject(appModel)
        }
        .sheet(item: $appModel.historyPresentation) { presentation in
            VersionHistoryView(presentation: presentation)
                .environmentObject(appModel)
        }
        .sheet(item: $appModel.recoveryPresentation) { presentation in
            RecoveryCenterView(presentation: presentation)
                .environmentObject(appModel)
        }
        .sheet(isPresented: $appModel.showsWritingStyle) {
            WritingStyleView()
                .environmentObject(appModel)
        }
        .overlay(alignment: .bottom) {
            if let message = appModel.statusMessage {
                Text(message)
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .foregroundStyle(palette.charcoal)
                    .background(palette.paper, in: Capsule())
                    .overlay {
                        Capsule()
                            .stroke(palette.rule, lineWidth: 1)
                    }
                    .shadow(color: palette.charcoal.opacity(0.12), radius: 8, y: 3)
                    .padding(.bottom, 18)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: appModel.statusMessage)
        .environment(\.editorPalette, palette)
        .onOpenURL { url in
            appModel.handleOpenURL(url)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if reading || appModel.tabs.count == 1, let index = appModel.selectedTabIndex {
            let tab = appModel.tabs[index]
            // 窗口骤窄时 AppKit 会沿用旧宽度并收起标题。每 32 点换一档，让工具栏重新测量。
            let title = ToolbarItem(id: "manuscript-title-\(Int(titleWidthLimit) / 32)", placement: .principal) {
                HStack(spacing: 8) {
                    if tab.isDirty {
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 6, height: 6)
                    }
                    ManuscriptTitle(file: WorkspaceFile(url: tab.url), theme: appModel.theme)
                        .equatable()
                }
                .frame(maxWidth: titleWidthLimit)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: tab.url.lastPathComponent))
                .accessibilityValue(tabAccessibilityValue(for: tab))
                .help(tab.url.path)
            }
            if #available(macOS 26, *) {
                title.sharedBackgroundVisibility(.hidden)
            } else {
                title
            }
        }
        if reading {
            ToolbarItem(id: "return-to-writing", placement: .primaryAction) {
                Button {
                    appModel.theme = .writing
                    if appModel.selectedTabID != nil { editorFocused = true }
                } label: {
                    Label("写作", systemImage: "pencil.line")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(palette.accent)
                }
                .accessibilityLabel("切换到写作模式")
                .help("切换到写作模式（⇧⌘R）")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button {
                    appModel.createMarkdownFile()
                } label: {
                    Label("新建稿件…", systemImage: "square.and.pencil")
                }
                .disabled(appModel.workspaceURL == nil)
                Button {
                    appModel.openMarkdownFile()
                } label: {
                    Label("打开文件…", systemImage: "doc")
                }
                Button {
                    appModel.chooseWorkspace()
                } label: {
                    Label("打开文件夹…", systemImage: "folder")
                }
                if let tabID = appModel.selectedTabID {
                    Divider()
                    Button("我的文风…") { appModel.showsWritingStyle = true }
                    Button {
                        appModel.chooseAndInsertImage()
                    } label: {
                        Label("插入图片…", systemImage: "photo.badge.plus")
                    }
                    .disabled(!appModel.selectedFileIsInWorkspace)
                    Button("关闭当前稿件") { appModel.closeTab(tabID) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
            }
            .menuIndicator(.hidden)
            .accessibilityLabel("稿件操作")
            .help("稿件操作")
        }
    }

    private var sidebarVisible: Bool { columnVisibility != .detailOnly }

    private var titleWidthLimit: CGFloat {
        // 侧栏收起时，左侧的窗口按钮也占用标题栏空间。
        let margin: CGFloat = sidebarVisible ? 60 : 156
        return max(320, detailWidth - 2 * margin)
    }

    private var editorArea: some View {
        VStack(spacing: 0) {
            if !reading, appModel.tabs.count > 1 {
                tabStrip
                KuaidaoRule()
            }

            if let index = appModel.selectedTabIndex {
                let tab = appModel.tabs[index]
                let tabID = tab.id
                if appModel.selectedFileNeedsFolderAccess {
                    HStack(spacing: 10) {
                        Text("获得所在文件夹权限后可安全保存。")
                            .foregroundStyle(palette.mutedInk)
                        Spacer(minLength: 0)
                        Button("允许访问所在文件夹…") {
                            appModel.authorizeSelectedFileFolder()
                        }
                        .buttonStyle(.link)
                    }
                    .font(.caption)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(palette.sidebarPaper)
                }
                ZStack(alignment: .bottomTrailing) {
                    MarkdownTextView(
                        documentID: tabID,
                        text: Binding(
                            get: { appModel.text(for: tabID) },
                            set: { appModel.updateText($0, for: tabID) }
                        ),
                        selection: Binding(
                            get: { appModel.selection(for: tabID) },
                            set: { appModel.updateSelection($0, for: tabID) }
                        ),
                        onImportImage: { appModel.archiveImportedImage($0, for: tabID) },
                        onCompositionChanged: { documentID, isComposing in
                            appModel.setComposition(isComposing, for: documentID)
                        },
                        onPolish: appModel.requestPolish,
                        onEditorChange: appModel.recordEditorChange,
                        theme: appModel.theme,
                        readingImages: reading ? appModel.readingImageContext : nil,
                        readingProgress: reading ? readingProgress : nil
                    )
                    .focused($editorFocused)
                    if !reading, let request = appModel.selectedImagePreviewRequest {
                        SelectedImagePreview(request: request)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let presentation = appModel.polishPresentation, presentation.tabID == tabID {
                    KuaidaoRule()
                    PolishPanel(presentation: presentation)
                }
                if reading || !sidebarVisible {
                    if reading {
                        ReadingProgressLine(progress: readingProgress)
                    } else {
                        KuaidaoRule()
                    }
                    WritingStatisticsBar(text: tab.buffer.text, selection: tab.selection, inSidebar: false)
                        .id(tabID)
                }
            } else {
                VStack(spacing: 18) {
                    TypewriterBrandMark()
                        .frame(width: 48, height: 48)
                    VStack(spacing: 7) {
                        Text("选一篇稿子，开始写")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(palette.charcoal)
                        Text("原始 Markdown 会始终留在你选择的文件夹里。")
                            .font(.callout)
                            .foregroundStyle(palette.mutedInk)
                    }
                    HStack {
                        Button("打开文件…") {
                            appModel.openMarkdownFile()
                        }
                        .buttonStyle(.borderedProminent)
                        if appModel.workspaceURL != nil {
                            Button("新建一篇稿件") {
                                appModel.createMarkdownFile()
                            }
                            .buttonStyle(.bordered)
                            if columnVisibility == .detailOnly {
                                Button("显示稿件列表") { columnVisibility = .all }
                            }
                        } else {
                            Button("打开文件夹…") { appModel.chooseWorkspace() }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(palette.paper)
    }

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(appModel.tabs) { tab in
                    let isActive = tab.id == appModel.selectedTabID
                    ZStack(alignment: .trailing) {
                        Button {
                            appModel.selectedTabID = tab.id
                        } label: {
                            HStack(spacing: 6) {
                                Text(tab.url.lastPathComponent)
                                    .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if tab.isDirty {
                                    Circle()
                                        .fill(palette.accent)
                                        .frame(width: 5, height: 5)
                                        .accessibilityHidden(true)
                                }
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(isActive ? palette.charcoal : palette.mutedInk)
                            .padding(.leading, 10)
                            .padding(.trailing, 30)
                            .frame(minWidth: 120, maxWidth: 240, minHeight: 30)
                            .background(
                                isActive ? palette.paper : Color.clear,
                                in: RoundedRectangle(cornerRadius: 4)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(isActive ? palette.rule : Color.clear, lineWidth: 1)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tab.title)
                        .accessibilityValue(tabAccessibilityValue(for: tab))
                        .help(tab.url.path)

                        Button {
                            appModel.closeTab(tab.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(palette.mutedInk)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 3)
                        .accessibilityLabel("关闭 \(tab.title)")
                    }
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
        }
        .frame(height: 38)
        .background(palette.sidebarPaper)
    }

    private func tabAccessibilityValue(for tab: DocumentTab) -> String {
        let selectionState = tab.id == appModel.selectedTabID ? "已选择" : "未选择"
        let saveState = tab.isDirty ? "有未保存修改" : "已保存"
        return "\(selectionState)，\(saveState)"
    }
}

@MainActor
final class ReadingProgress: ObservableObject {
    @Published var fraction: CGFloat = 0
}

private struct ReadingProgressLine: View {
    @Environment(\.editorPalette) private var palette
    @ObservedObject var progress: ReadingProgress

    var body: some View {
        Rectangle()
            .fill(palette.rule)
            .overlay {
                Rectangle()
                    .fill(palette.accent.opacity(0.68))
                    .scaleEffect(x: progress.fraction, y: 1, anchor: .leading)
            }
            .frame(height: 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("阅读进度")
            .accessibilityValue(Text(Double(progress.fraction), format: .percent.precision(.fractionLength(0))))
    }
}

private struct ManuscriptTitle: View, Equatable {
    let file: WorkspaceFile
    let theme: EditorTheme

    var body: some View {
        let (issue, title) = file.manuscriptParts
        HStack(spacing: 8) {
            if let issue {
                Text(verbatim: issue)
                    .monospacedDigit()
                    .foregroundStyle(Color(white: theme == .reading ? 0.40 : 0.60))
                    .fixedSize()
                Text("·")
                    .foregroundStyle(Color(white: theme == .reading ? 0.52 : 0.49))
                    .fixedSize()
            }
            Text(verbatim: title)
                .foregroundStyle(Color(white: theme == .reading ? 0.32 : 0.74))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.system(size: 13))
    }
}

struct PolishPanel: View {
    @Environment(\.editorPalette) private var palette
    @EnvironmentObject private var appModel: AppModel
    let presentation: PolishPresentation
    @State private var comparisonHeight: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if case .suggestion(let replacement) = presentation.phase {
                ScrollView {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                        GridRow(alignment: .firstTextBaseline) {
                            Text("原句").font(.callout).fixedSize()
                            Text(verbatim: presentation.original)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .foregroundStyle(palette.mutedInk)
                        GridRow(alignment: .firstTextBaseline) {
                            Text("建议").font(.callout).fixedSize()
                            Text(verbatim: replacement)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .foregroundStyle(palette.highlight)
                    }
                    .font(.system(size: 17))
                    .lineSpacing(5)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        comparisonHeight = min(150, ceil($0))
                    }
                }
                .frame(height: comparisonHeight)
                .scrollBounceBehavior(.basedOnSize)
            }
            HStack(spacing: 12) {
                switch presentation.phase {
                case .loading:
                    ProgressView().controlSize(.small)
                    Text("Codex 正在处理选中的文字…")
                    Spacer()
                    dismissButton("取消")
                case .suggestion:
                    Label("顺一下 · Codex", systemImage: "pencil.line")
                        .labelStyle(.titleAndIcon)
                    Spacer()
                    dismissButton("保留原句")
                    Button {
                        appModel.acceptPolish()
                    } label: {
                        Text("用这句")
                            .fontWeight(.medium)
                            .foregroundStyle(palette.paper)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                            .background(palette.highlight, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .focusable(false)
                case .message(let message):
                    Text(verbatim: message)
                    Spacer()
                    dismissButton("关闭")
                }
            }
            .foregroundStyle(palette.mutedInk)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(palette.sidebarPaper)
    }

    private func dismissButton(_ label: String) -> some View {
        Button(label) { appModel.cancelPolish() }
            .keyboardShortcut(.cancelAction)
            .focusable(false)
    }
}

private struct SelectedImagePreview: View {
    @Environment(\.editorPalette) private var palette
    let request: ImagePreviewRequest
    @State private var loaded: (request: ImagePreviewRequest, thumbnail: ImagePreviewLoader.Thumbnail)?

    var body: some View {
        ZStack {
            if let loaded, loaded.request == request {
                VStack(alignment: .leading, spacing: 6) {
                    Image(decorative: loaded.thumbnail.image, scale: 2)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 260, maxHeight: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Text(loaded.thumbnail.url.lastPathComponent)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(10)
                .background(palette.sidebarPaper, in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(palette.rule, lineWidth: 1)
                }
                .shadow(color: palette.charcoal.opacity(0.12), radius: 12, y: 5)
                .padding(18)
            }
        }
        .task(id: request) {
            if loaded == nil {
                try? await Task.sleep(for: .milliseconds(60))
            }
            guard !Task.isCancelled else { return }
            let thumbnail = await ImagePreviewLoader.shared.load(request)
            guard !Task.isCancelled else { return }
            loaded = thumbnail.map { (request, $0) }
        }
    }
}

struct WritingStatistics: Equatable {
    let unitCount: Int
    let readingMinutes: Int
    let paragraphCount: Int

    static let empty = WritingStatistics(text: "")

    init(text: String) {
        let unitCount = Self.countUnits(in: text)
        self.unitCount = unitCount
        readingMinutes = unitCount == 0 ? 0 : max(1, Int(ceil(Double(unitCount) / 300)))
        paragraphCount = Self.countParagraphs(in: text)
    }

    @concurrent
    static func displayCount(
        in text: String,
        selection: NSRange? = nil,
        after delay: Duration
    ) async -> Int? {
        if delay > .zero { try? await Task.sleep(for: delay) }
        guard !Task.isCancelled else { return nil }
        let count = selection.map { selectedUnitCount(in: text, selection: $0) }
            ?? countUnits(in: text)
        return Task.isCancelled ? nil : count
    }

    static func countUnits(in text: String) -> Int {
        let cjkCount = text.unicodeScalars.reduce(into: 0) { count, scalar in
            if isCJK(scalar.value) { count += 1 }
        }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let latinAndNumberCount = latinAndNumberRegex?.numberOfMatches(
            in: text,
            range: fullRange
        ) ?? 0
        return cjkCount + latinAndNumberCount
    }

    static func selectedUnitCount(in text: String, selection: NSRange) -> Int {
        guard selection.location != NSNotFound else { return 0 }
        let source = text as NSString
        let location = min(max(selection.location, 0), source.length)
        let length = min(max(selection.length, 0), source.length - location)
        guard length > 0 else { return 0 }
        return countUnits(in: source.substring(with: NSRange(location: location, length: length)))
    }

    private static let latinAndNumberRegex = try? NSRegularExpression(
        pattern: "[\\p{Latin}0-9]+"
    )

    private static func isCJK(_ value: UInt32) -> Bool {
        switch value {
        case 0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xF900...0xFAFF,
             0x20000...0x2FA1F,
             0x3040...0x30FF,
             0x31F0...0x31FF,
             0xAC00...0xD7AF:
            true
        default:
            false
        }
    }

    private static func countParagraphs(in text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var count = 0
        var isInsideParagraph = false

        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let hasContent = !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if hasContent, !isInsideParagraph {
                count += 1
                isInsideParagraph = true
            } else if !hasContent {
                isInsideParagraph = false
            }
        }
        return count
    }
}

struct KuaidaoPalette: Equatable {
    let theme: EditorTheme
    var paper: Color { Color(nsColor: theme.paper) }
    var sidebarPaper: Color { Color(white: theme == .writing ? 0.08 : 0.94) }
    var charcoal: Color { Color(nsColor: theme.ink) }
    var mutedInk: Color { Color(white: theme == .writing ? 0.67 : 0.38) }
    var accent: Color { Color(nsColor: theme.link) }
    var highlight: Color { theme == .writing ? Color(nsColor: theme.heading) : accent }
    var rule: Color { theme == .writing ? .white.opacity(0.10) : .black.opacity(0.13) }
}

extension EnvironmentValues {
    @Entry var editorPalette = KuaidaoPalette(theme: .writing)
}

private struct KuaidaoRule: View {
    @Environment(\.editorPalette) private var palette
    var body: some View {
        Rectangle()
            .fill(palette.rule)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

private struct TypewriterBrandMark: View {
    @Environment(\.editorPalette) private var palette
    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .scaleEffect(1.32)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        .background(palette.paper, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(palette.rule, lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

private struct WritingStatisticsBar: View {
    @Environment(\.editorPalette) private var palette
    private struct Selection: Equatable {
        let range: NSRange
        let text: String
    }

    let text: String
    let selection: NSRange
    let inSidebar: Bool
    @State private var total: Int?
    @State private var selectedUnitCount = 0

    var body: some View {
        let active = selection.length > 0 ? Selection(range: selection, text: text) : nil
        let selected = active == nil ? 0 : selectedUnitCount
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text("全文")
            Text("\(total ?? 0)")
                .font(.system(size: inSidebar ? 17 : 13, weight: .semibold))
                .foregroundStyle(palette.charcoal)
            Text("字")
            if inSidebar { Spacer(minLength: 2) }
            if active != nil {
                Text("选中 \(selected) 字")
                    .foregroundStyle(palette.highlight)
                    .padding(.leading, 5)
            }
            if !inSidebar { Spacer(minLength: 0) }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .font(.system(size: 12))
        .monospacedDigit()
        .foregroundStyle(palette.mutedInk)
        .padding(.horizontal, inSidebar ? 17 : 14)
        .padding(.top, inSidebar ? 12 : 0)
        .frame(height: inSidebar ? nil : 28)
        .task(id: text) {
            let count = await WritingStatistics.displayCount(
                in: text, after: total == nil ? .zero : .milliseconds(80)
            )
            if let count, !Task.isCancelled { total = count }
        }
        .task(id: active) {
            guard let active else {
                selectedUnitCount = 0
                return
            }
            let count = await WritingStatistics.displayCount(
                in: active.text, selection: active.range, after: .milliseconds(25)
            )
            if let count, !Task.isCancelled { selectedUnitCount = count }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("总字数 \(total ?? 0)，选中 \(selected) 字")
    }
}

private struct RecoveryCenterView: View {
    @EnvironmentObject private var appModel: AppModel
    let presentation: RecoveryCenterPresentation
    @State private var selectedSourcePath: String?

    init(presentation: RecoveryCenterPresentation) {
        self.presentation = presentation
        _selectedSourcePath = State(initialValue: presentation.drafts.first?.sourcePath)
    }

    private var selectedDraft: RecoveryDraft? {
        presentation.drafts.first { $0.sourcePath == selectedSourcePath }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("恢复中心")
                        .font(.title2.bold())
                    Text("这些草稿与原文件不一致，或原文件已移动。查看和导出都不会删除恢复稿。")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") {
                    appModel.recoveryPresentation = nil
                }
            }

            HSplitView {
                List(selection: $selectedSourcePath) {
                    ForEach(presentation.drafts, id: \.sourcePath) { draft in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(URL(fileURLWithPath: draft.sourcePath).lastPathComponent)
                                .lineLimit(1)
                            Text(draft.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(draft.sourcePath)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(2)
                        }
                        .tag(draft.sourcePath)
                        .accessibilityLabel("\(URL(fileURLWithPath: draft.sourcePath).lastPathComponent)，更新于 \(draft.updatedAt.formatted())")
                    }
                }
                .frame(minWidth: 260, idealWidth: 310)

                ScrollView {
                    Text(selectedDraft?.text ?? "")
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(14)
                }
                .frame(minWidth: 500)
                .accessibilityLabel("恢复稿全文")
            }

            HStack {
                Text("导出会新建 UTF-8 Markdown，如果目标已存在则拒绝覆盖。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("复制全文") {
                    guard let selectedDraft else { return }
                    appModel.copyRecoveryDraft(selectedDraft)
                }
                .disabled(selectedDraft == nil)
                Button("导出副本…") {
                    guard let selectedDraft else { return }
                    appModel.saveRecoveryDraftAs(selectedDraft)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedDraft == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 860, minHeight: 560)
    }
}

private struct VersionHistoryView: View {
    @EnvironmentObject private var appModel: AppModel
    let presentation: VersionHistoryPresentation
    @State private var selectedVersionID: UUID?

    init(presentation: VersionHistoryPresentation) {
        self.presentation = presentation
        _selectedVersionID = State(initialValue: presentation.versions.first?.id)
    }

    private var selectedVersion: DocumentVersion? {
        presentation.versions.first { $0.id == selectedVersionID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("版本记录")
                        .font(.title2.bold())
                    Text(presentation.filename)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") {
                    appModel.historyPresentation = nil
                }
            }

            if presentation.versions.isEmpty {
                ContentUnavailableView {
                    Label("还没有版本快照", systemImage: "clock")
                } description: {
                    Text("保存后的稿件会定期留下快照，也可以从“文件”菜单手动创建。")
                }
            } else {
                HSplitView {
                    List(presentation.versions, selection: $selectedVersionID) { version in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(version.createdAt.formatted(date: .abbreviated, time: .shortened))
                            Text(reasonLabel(version.reason))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(version.id)
                    }
                    .frame(minWidth: 220, idealWidth: 250)

                    ScrollView {
                        Text(selectedVersion?.text ?? "")
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(14)
                    }
                    .frame(minWidth: 480)
                }

                HStack {
                    Text("恢复前会先保存当前版本，可随时再回来。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("恢复这个版本") {
                        guard let selectedVersion else { return }
                        appModel.restoreVersion(selectedVersion, tabID: presentation.tabID)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedVersion == nil)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 780, minHeight: 540)
    }

    private func reasonLabel(_ reason: VersionReason) -> String {
        switch reason {
        case .periodic: "自动保存"
        case .beforeConflict: "冲突处理前"
        case .beforeRestore: "恢复旧版本前"
        case .beforeMove: "移动或重命名前"
        case .manual: "手动快照"
        }
    }
}

enum ConflictResolutionCopy {
    static let title = "发现两个不同版本"
    static let cause = "这通常是因为文件被其他程序修改，或猫头鹰编辑器恢复了尚未写回磁盘的稿件。"
    static let safetyStatus = "猫头鹰编辑器已暂停保存，没有覆盖磁盘文件。"
    static let diskOnlyLegend = "− 红色：仅磁盘版本有"
    static let currentOnlyLegend = "+ 绿色：仅我的稿件有"
    static let unchangedLegend = "无标记：两边相同"
    static let decisionHint = "拿不准时，先保留两个版本最安全；选择一种处理方式后才能继续。"

    static func summary(filename: String) -> String {
        "磁盘上的「\(filename)」和你在猫头鹰编辑器里的稿件不同。"
    }

    static func overwriteConfirmation(filename: String) -> String {
        "你的稿件将替换磁盘上的「\(filename)」。磁盘版本会先存入版本历史。"
    }
}

enum ConflictResolutionChoice: Equatable {
    case keepBoth
    case useDisk
    case overwriteDisk

    var title: String {
        switch self {
        case .keepBoth: "保留两个版本（推荐）"
        case .useDisk: "使用磁盘版本"
        case .overwriteDisk: "用我的稿件替换磁盘文件"
        }
    }

    var consequence: String {
        switch self {
        case .keepBoth: "把我的稿件另存为新文件，再在当前标签载入磁盘版本；不会覆盖已有文件。"
        case .useDisk: "我的稿件会先存入版本历史，再载入磁盘内容；磁盘文件不变。"
        case .overwriteDisk: "磁盘版本会先存入版本历史；下一步仍需输入完整文件名确认。"
        }
    }

    var buttonTitle: String {
        switch self {
        case .keepBoth: "保留两个版本…"
        case .useDisk: "使用磁盘版本"
        case .overwriteDisk: "继续覆盖…"
        }
    }

    var isRecommended: Bool { self == .keepBoth }
    var isDestructive: Bool { self == .overwriteDisk }
}

private struct ConflictResolutionView: View {
    @Environment(\.editorPalette) private var palette
    @EnvironmentObject private var appModel: AppModel
    let conflict: DocumentConflict
    @State private var overwriteFilename = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ConflictResolutionCopy.title)
                .font(.title2.bold())
            VStack(alignment: .leading, spacing: 4) {
                Text(ConflictResolutionCopy.summary(filename: conflict.filename))
                Text(ConflictResolutionCopy.safetyStatus)
                    .fontWeight(.semibold)
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            DisclosureGroup("查看变化与说明") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(ConflictResolutionCopy.cause)
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 18) {
                        Text(ConflictResolutionCopy.diskOnlyLegend)
                            .foregroundStyle(.red)
                        Text(ConflictResolutionCopy.currentOnlyLegend)
                            .foregroundStyle(.green)
                        Text(ConflictResolutionCopy.unchangedLegend)
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(
                        "差异图例：\(ConflictResolutionCopy.diskOnlyLegend)；"
                            + "\(ConflictResolutionCopy.currentOnlyLegend)；"
                            + ConflictResolutionCopy.unchangedLegend
                    )

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(conflict.diff.enumerated()), id: \.offset) { _, entry in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(marker(for: entry.kind))
                                        .frame(width: 18)
                                        .foregroundStyle(color(for: entry.kind))
                                    Text(entry.text.isEmpty ? " " : entry.text)
                                        .font(.system(.body, design: .monospaced))
                                        .textSelection(.enabled)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(color(for: entry.kind).opacity(0.08))
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(accessibilityLabel(for: entry))
                            }
                        }
                    }
                    .frame(minHeight: 140, maxHeight: 240)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
                }
                .padding(.top, 8)
            }
            .font(.callout)
            .foregroundStyle(palette.charcoal)

            VStack(alignment: .leading, spacing: 8) {
                Text(ConflictResolutionCopy.decisionHint)
                    .font(.callout.weight(.semibold))

                choiceRow(.keepBoth) {
                    Button(ConflictResolutionChoice.keepBoth.buttonTitle) {
                        appModel.saveMyVersionAs(conflictID: conflict.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityHint(ConflictResolutionChoice.keepBoth.consequence)
                }

                choiceRow(.useDisk) {
                    Button(ConflictResolutionChoice.useDisk.buttonTitle) {
                        appModel.reloadExternalVersion(conflictID: conflict.id)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint(ConflictResolutionChoice.useDisk.consequence)
                }

                choiceRow(.overwriteDisk) {
                    if let confirmation = appModel.overwriteConfirmation,
                       confirmation.conflictID == conflict.id {
                        overwriteConfirmationView(confirmation)
                    } else {
                        Button(
                            ConflictResolutionChoice.overwriteDisk.buttonTitle,
                            role: .destructive
                        ) {
                            overwriteFilename = ""
                            appModel.requestOverwriteWithMyVersion(conflictID: conflict.id)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityHint(ConflictResolutionChoice.overwriteDisk.consequence)
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 760, minHeight: 360)
        .interactiveDismissDisabled(true)
    }

    private func choiceRow<Action: View>(
        _ choice: ConflictResolutionChoice,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(choice.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(choice.isDestructive ? Color.red : Color.primary)
                Text(choice.consequence)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            action()
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            choice.isRecommended
                ? palette.accent.opacity(0.06)
                : (choice.isDestructive ? Color.red.opacity(0.04) : Color.clear),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    choice.isRecommended
                        ? palette.accent.opacity(0.4)
                        : Color.secondary.opacity(0.16),
                    lineWidth: 1
                )
        }
        .accessibilityElement(children: .contain)
    }

    private func overwriteConfirmationView(_ confirmation: OverwriteConfirmation) -> some View {
        VStack(alignment: .trailing, spacing: 7) {
            Text(ConflictResolutionCopy.overwriteConfirmation(filename: confirmation.filename))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.red)
            Text("为避免误触，请手动输入完整文件名。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let failureMessage = confirmation.failureMessage {
                Text(failureMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityLabel("覆盖未执行：\(failureMessage)")
            }
            TextField("输入文件名 \(confirmation.filename) 以确认", text: $overwriteFilename)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
                .accessibilityLabel("输入当前文件名以确认覆盖")
                .accessibilityHint("只有与完整文件名完全一致时才能继续")
            HStack {
                Button("返回", role: .cancel) {
                    overwriteFilename = ""
                    appModel.cancelOverwriteWithMyVersion(
                        confirmationID: confirmation.id
                    )
                }
                .keyboardShortcut(.cancelAction)
                Button("替换磁盘文件", role: .destructive) {
                    appModel.confirmOverwriteWithMyVersion(
                        confirmationID: confirmation.id,
                        conflictID: conflict.id,
                        typedFilename: overwriteFilename
                    )
                }
                .disabled(
                    confirmation.isCommitting
                        || overwriteFilename != confirmation.filename
                )
                .accessibilityLabel("确认覆盖磁盘版本，这会替换当前磁盘文件")
            }
        }
    }

    private func marker(for kind: LineDiffKind) -> String {
        switch kind {
        case .unchanged: " "
        case .removed: "−"
        case .added: "+"
        }
    }

    private func color(for kind: LineDiffKind) -> Color {
        switch kind {
        case .unchanged: .secondary
        case .removed: .red
        case .added: .green
        }
    }

    private func accessibilityLabel(for entry: LineDiffEntry) -> String {
        let text = entry.text.isEmpty ? "空行" : entry.text
        return switch entry.kind {
        case .unchanged: "两边相同：\(text)"
        case .removed: "仅磁盘版本有：\(text)"
        case .added: "仅我的稿件有：\(text)"
        }
    }
}
