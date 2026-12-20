import AppKit
import CryptoKit
import Foundation
import KuaidaoCore
import SwiftUI
import Testing
@testable import KuaidaoEditor

// Regression: ISSUE-002 — 图片三入口未形成完整闭环，且切换标签时可按错误稿件计算路径。
// Found by /qa on 2026-08-13.
// Report: .gstack/qa-reports/qa-report-kuaidao-image-ingress-2026-08-13.md
@Suite("图片三入口完整闭环", .serialized)
@MainActor
struct ImageIngressIntegrationTests {
    @Test("PNG 剪贴板经真实编辑器归档、保存并重启恢复")
    func pngPasteboardPersistsThroughReopen() async throws {
        let environment = try ImageIngressIntegrationEnvironment()
        defer { environment.cleanUp() }

        let initialText = "前缀 待替换 后缀"
        let fileURL = try environment.createMarkdownFile(named: "剪贴.md", text: initialText)
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        let mounted = try await mountImageIngressEditor(model: model, tabID: tabID)

        let pngData = try makeIntegrationPNGData(
            NSColor(calibratedRed: 0.78, green: 0.29, blue: 0.21, alpha: 1)
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(pasteboard.setData(pngData, forType: .png))

        let replacedRange = (initialText as NSString).range(of: "待替换")
        mounted.textView.setSelectedRange(replacedRange)
        await settleImageIngressUI()
        #expect(model.selection(for: tabID) == replacedRange)

        #expect(mounted.textView.readSelection(from: pasteboard, type: .png))
        await settleImageIngressUI()

        let markdown = "![粘贴图片](assets/粘贴图片.png)"
        let expectedText = "前缀 \(markdown) 后缀"
        let expectedSelection = NSRange(
            location: replacedRange.location + (markdown as NSString).length,
            length: 0
        )
        try await verifySuccessfulImageIngress(
            environment: environment,
            model: model,
            mounted: mounted,
            fileURL: fileURL,
            tabID: tabID,
            expectedText: expectedText,
            expectedSelection: expectedSelection,
            markdown: markdown,
            expectedAssetFilename: "粘贴图片.png",
            expectedAssetData: pngData
        )
    }

    @Test("图片文件剪贴板经拖放生产入口按指定插入点持久化")
    func filePasteboardDropPersistsAtRequestedInsertionPoint() async throws {
        let environment = try ImageIngressIntegrationEnvironment()
        defer { environment.cleanUp() }

        let initialText = "开头--结尾"
        let fileURL = try environment.createMarkdownFile(named: "拖放.md", text: initialText)
        let sourceData = try makeIntegrationPNGData(
            NSColor(calibratedRed: 0.16, green: 0.48, blue: 0.82, alpha: 1)
        )
        let sourceURL = environment.rootURL.appendingPathComponent("拖入图片.PNG")
        try sourceData.write(to: sourceURL, options: .atomic)

        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        let mounted = try await mountImageIngressEditor(model: model, tabID: tabID)
        let textView = try #require(mounted.textView as? MarkdownNSTextView)

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([sourceURL as NSURL]))

        let insertionIndex = ("开头" as NSString).length
        #expect(textView.importDroppedImage(from: pasteboard, at: insertionIndex))
        await settleImageIngressUI()

        let markdown = "![拖入图片](assets/拖入图片.png)"
        let expectedText = "开头\(markdown)--结尾"
        let expectedSelection = NSRange(
            location: insertionIndex + (markdown as NSString).length,
            length: 0
        )
        try await verifySuccessfulImageIngress(
            environment: environment,
            model: model,
            mounted: mounted,
            fileURL: fileURL,
            tabID: tabID,
            expectedText: expectedText,
            expectedSelection: expectedSelection,
            markdown: markdown,
            expectedAssetFilename: "拖入图片.png",
            expectedAssetData: sourceData
        )
        #expect(try Data(contentsOf: sourceURL) == sourceData)
    }

    @Test("选图面板成功后的内部生产方法完成归档与重启闭环")
    func selectedImageFilePersistsThroughReopen() async throws {
        let environment = try ImageIngressIntegrationEnvironment()
        defer { environment.cleanUp() }

        let initialText = "正文 [放这里] 结尾"
        let fileURL = try environment.createMarkdownFile(named: "选图.md", text: initialText)
        let sourceData = try makeIntegrationPNGData(
            NSColor(calibratedRed: 0.18, green: 0.67, blue: 0.37, alpha: 1)
        )
        let sourceURL = environment.rootURL.appendingPathComponent("相册 封面.png")
        try sourceData.write(to: sourceURL, options: .atomic)

        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        let replacedRange = (initialText as NSString).range(of: "[放这里]")
        model.updateSelection(replacedRange, for: tabID)
        let mounted = try await mountImageIngressEditor(model: model, tabID: tabID)

        #expect(model.insertImageFile(sourceURL))
        await settleImageIngressUI()

        let markdown = "![相册 封面](<assets/相册 封面.png>)"
        let expectedText = "正文 \(markdown) 结尾"
        let expectedSelection = NSRange(
            location: replacedRange.location + (markdown as NSString).length,
            length: 0
        )
        try await verifySuccessfulImageIngress(
            environment: environment,
            model: model,
            mounted: mounted,
            fileURL: fileURL,
            tabID: tabID,
            expectedText: expectedText,
            expectedSelection: expectedSelection,
            markdown: markdown,
            expectedAssetFilename: "相册 封面.png",
            expectedAssetData: sourceData
        )
    }

    @Test("旧标签视图导入时按自己的目录计算图片路径")
    func nonSelectedTabImportUsesOriginatingDocumentPath() async throws {
        let environment = try ImageIngressIntegrationEnvironment()
        defer { environment.cleanUp() }

        let rootFileURL = try environment.createMarkdownFile(named: "根稿.md", text: "根稿")
        let nestedFileURL = try environment.createMarkdownFile(
            named: "专栏/子稿.md",
            text: "子稿"
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: rootFileURL))
        let rootTabID = try #require(model.selectedTabID)
        let mountedRootEditor = try await mountImageIngressEditor(
            model: model,
            tabID: rootTabID
        )
        model.openFile(WorkspaceFile(url: nestedFileURL))
        let nestedTabID = try #require(model.selectedTabID)
        #expect(nestedTabID != rootTabID)

        let pngData = try makeIntegrationPNGData(
            NSColor(calibratedRed: 0.91, green: 0.48, blue: 0.12, alpha: 1)
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(pasteboard.setData(pngData, forType: .png))

        mountedRootEditor.textView.setSelectedRange(
            NSRange(location: ("根稿" as NSString).length, length: 0)
        )
        #expect(mountedRootEditor.textView.readSelection(from: pasteboard, type: .png))
        await settleImageIngressUI()

        let markdown = "![粘贴图片](assets/粘贴图片.png)"
        let expectedRootText = "根稿\(markdown)"
        #expect(model.selectedTabID == nestedTabID)
        #expect(model.text(for: rootTabID) == expectedRootText)
        #expect(model.text(for: nestedTabID) == "子稿")
        #expect(!model.text(for: rootTabID).contains("../assets/"))
        #expect(try environment.assetURLs().count == 1)
        let pastedAssetURL = try #require(environment.assetURLs().first)
        #expect(try Data(contentsOf: pastedAssetURL) == pngData)
        #expect(NSImage(contentsOf: pastedAssetURL) != nil)

        let selectedFileData = try makeIntegrationPNGData(
            NSColor(calibratedRed: 0.47, green: 0.22, blue: 0.76, alpha: 1)
        )
        let selectedFileURL = environment.rootURL.appendingPathComponent("面板图片.png")
        try selectedFileData.write(to: selectedFileURL, options: .atomic)
        #expect(model.insertImageFile(selectedFileURL, for: rootTabID))
        await settleImageIngressUI()

        let selectedFileMarkdown = "![面板图片](assets/面板图片.png)"
        let finalRootText = expectedRootText + selectedFileMarkdown
        #expect(model.selectedTabID == nestedTabID)
        #expect(model.text(for: rootTabID) == finalRootText)
        #expect(model.text(for: nestedTabID) == "子稿")
        #expect(!model.text(for: rootTabID).contains("../assets/"))
        let finalAssets = try environment.assetURLs()
        #expect(finalAssets.count == 2)
        let selectedAssetURL = try #require(finalAssets.first {
            $0.lastPathComponent == "面板图片.png"
        })
        #expect(try Data(contentsOf: selectedAssetURL) == selectedFileData)
        #expect(NSImage(contentsOf: selectedAssetURL) != nil)

        model.selectedTabID = rootTabID
        #expect(model.selectedImagePreviewURL() == pastedAssetURL.standardizedFileURL)
        model.saveSelectedNow()
        #expect(try String(contentsOf: rootFileURL, encoding: .utf8) == finalRootText)
        #expect(try String(contentsOf: nestedFileURL, encoding: .utf8) == "子稿")

        let reopened = environment.makeModel()
        #expect(reopened.openWorkspace(environment.workspaceURL))
        await reopened.waitForSessionRestoration()
        let reopenedRootTab = try #require(reopened.tabs.first {
            $0.url.standardizedFileURL == rootFileURL.standardizedFileURL
        })
        #expect(reopened.text(for: reopenedRootTab.id) == finalRootText)
        #expect(reopened.conflict == nil)
        #expect(NSImage(contentsOf: pastedAssetURL) != nil)
        #expect(NSImage(contentsOf: selectedAssetURL) != nil)
    }

    @Test("归档失败不修改正文、磁盘、恢复稿或 assets")
    func archiveFailureLeavesAllDocumentStateUntouched() async throws {
        let environment = try ImageIngressIntegrationEnvironment()
        defer { environment.cleanUp() }

        let initialText = "安全原文"
        let fileURL = try environment.createMarkdownFile(named: "失败.md", text: initialText)
        let sourceData = try makeIntegrationPNGData(
            NSColor(calibratedRed: 0.85, green: 0.12, blue: 0.14, alpha: 1)
        )
        let sourceURL = environment.rootURL.appendingPathComponent("不应归档.png")
        try sourceData.write(to: sourceURL, options: .atomic)
        let blockedAssetsData = Data("assets 不是目录".utf8)
        let blockedAssetsURL = environment.workspaceURL
            .appendingPathComponent(AssetManager.assetsDirectoryName)
        try blockedAssetsData.write(to: blockedAssetsURL, options: .atomic)

        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        let selection = NSRange(location: 2, length: 2)
        model.updateSelection(selection, for: tabID)
        let mounted = try await mountImageIngressEditor(model: model, tabID: tabID)
        #expect(await waitForImageIngressFileTree(model) {
            $0.url.standardizedFileURL == fileURL.standardizedFileURL
        })
        let baselineTab = try #require(model.tabs.first { $0.id == tabID })
        let baselineDiskData = try Data(contentsOf: fileURL)
        let baselineDiskFingerprint = try DiskFingerprint.make(for: fileURL)
        let baselineRecovery = try environment.recoveryStore.load(sourcePath: fileURL.path)
        let baselineTree = model.fileTree

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(pasteboard.setData(sourceData, forType: .png))
        #expect(mounted.textView.readSelection(from: pasteboard, type: .png))
        await settleImageIngressUI(milliseconds: 900)

        let finalTab = try #require(model.tabs.first { $0.id == tabID })
        #expect(finalTab.buffer.text == baselineTab.buffer.text)
        #expect(finalTab.buffer.revision == baselineTab.buffer.revision)
        #expect(finalTab.isDirty == baselineTab.isDirty)
        #expect(finalTab.selection == selection)
        #expect(mounted.textView.string == initialText)
        #expect(mounted.textView.selectedRange() == selection)
        #expect(try Data(contentsOf: fileURL) == baselineDiskData)
        #expect(try DiskFingerprint.make(for: fileURL) == baselineDiskFingerprint)
        #expect(try environment.recoveryStore.load(sourcePath: fileURL.path) == baselineRecovery)
        #expect(try Data(contentsOf: blockedAssetsURL) == blockedAssetsData)
        #expect(model.fileTree == baselineTree)
        #expect(model.selectedImagePreviewURL() == nil)
        #expect(model.alertMessage?.hasPrefix("无法归档图片：") == true)
    }

    @Test("特殊文件名生成可解析且可重开预览的 Markdown")
    func specialFilenameProducesSafeMarkdownDestination() async throws {
        let environment = try ImageIngressIntegrationEnvironment()
        defer { environment.cleanUp() }

        let fileURL = try environment.createMarkdownFile(named: "特殊文件名.md", text: "插图：")
        let sourceData = try makeIntegrationPNGData(
            NSColor(calibratedRed: 0.25, green: 0.58, blue: 0.42, alpha: 1)
        )
        let sourceURL = environment.rootURL.appendingPathComponent("封面) 100%>.png")
        try sourceData.write(to: sourceURL, options: .atomic)

        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        model.updateSelection(
            NSRange(location: ("插图：" as NSString).length, length: 0),
            for: tabID
        )
        _ = try await mountImageIngressEditor(model: model, tabID: tabID)

        #expect(model.insertImageFile(sourceURL, for: tabID))
        await settleImageIngressUI()

        let markdown = "![封面) 100%>](<assets/封面%29 100%25%3E.png>)"
        let expectedText = "插图：\(markdown)"
        #expect(model.text(for: tabID) == expectedText)
        let imageSpans = MarkdownProjection.parse(expectedText).filter { $0.type == .image }
        #expect(imageSpans.count == 1)
        let assetURL = try #require(environment.assetURLs().first)
        #expect(assetURL.lastPathComponent == "封面) 100%>.png")
        #expect(try Data(contentsOf: assetURL) == sourceData)
        #expect(NSImage(contentsOf: assetURL) != nil)
        #expect(model.selectedImagePreviewURL() == assetURL.standardizedFileURL)

        model.saveSelectedNow()
        let reopened = environment.makeModel()
        #expect(reopened.openWorkspace(environment.workspaceURL))
        await reopened.waitForSessionRestoration()
        let reopenedTab = try #require(reopened.tabs.first {
            $0.url.standardizedFileURL == fileURL.standardizedFileURL
        })
        #expect(reopened.text(for: reopenedTab.id) == expectedText)
        #expect(reopened.conflict == nil)
        #expect(reopened.selectedImagePreviewURL() == assetURL.standardizedFileURL)
        #expect(NSImage(contentsOf: assetURL) != nil)
    }

    // Regression: ISSUE-004 — IME 延迟切换时图片 importer 先切到新标签。
    // Found by /qa on 2026-08-13.
    // Report: .gstack/qa-reports/qa-report-kuaidao-image-ingress-2026-08-13.md
    @Test("IME 组合文本期间 importer 与正文 binding 同步切换")
    func imePendingDocumentKeepsImporterWithActiveBinding() async throws {
        let state = IMEImageIngressState()
        let mounted = try await mountIMEImageIngressEditor(state: state)
        let textView = try #require(mounted.textView as? MarkdownNSTextView)
        let originalTextView = ObjectIdentifier(textView)

        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        textView.setMarkedText(
            "pinyin",
            selectedRange: NSRange(location: 6, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(textView.hasMarkedText())

        state.activeDocumentID = state.documentB
        await settleImageIngressUI(milliseconds: 80)
        #expect(ObjectIdentifier(textView) == originalTextView)
        #expect(textView.hasMarkedText())

        let pasteboardA = NSPasteboard.withUniqueName()
        defer { pasteboardA.releaseGlobally() }
        pasteboardA.clearContents()
        let redPNG = try makeIntegrationPNGData(
            NSColor(calibratedRed: 0.82, green: 0.19, blue: 0.13, alpha: 1)
        )
        #expect(pasteboardA.setData(redPNG, forType: .png))
        #expect(textView.readSelection(from: pasteboardA, type: .png))
        #expect(state.importedDocumentIDs.first == state.documentA)

        if textView.hasMarkedText() {
            textView.unmarkText()
        }
        await settleImageIngressUI(milliseconds: 320)
        #expect(ObjectIdentifier(textView) == originalTextView)
        #expect(textView.string == state.text(for: state.documentB))
        #expect(state.text(for: state.documentA).contains(state.markdownA))
        #expect(!state.text(for: state.documentA).contains(state.markdownB))

        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        let pasteboardB = NSPasteboard.withUniqueName()
        defer { pasteboardB.releaseGlobally() }
        pasteboardB.clearContents()
        let bluePNG = try makeIntegrationPNGData(
            NSColor(calibratedRed: 0.12, green: 0.34, blue: 0.82, alpha: 1)
        )
        #expect(pasteboardB.setData(bluePNG, forType: .png))
        #expect(textView.readSelection(from: pasteboardB, type: .png))
        await settleImageIngressUI()

        #expect(state.importedDocumentIDs == [state.documentA, state.documentB])
        #expect(state.text(for: state.documentB) == "乙稿\(state.markdownB)")
        #expect(textView.string == state.text(for: state.documentB))
    }

    @Test("IME 取消后延迟切换完成再归属图片")
    func imeCancellationCompletesPendingDocumentBeforeImagePaste() async throws {
        let environment = try ImageIngressIntegrationEnvironment()
        defer { environment.cleanUp() }

        let rootFileURL = try environment.createMarkdownFile(named: "根稿.md", text: "甲稿")
        let nestedFileURL = try environment.createMarkdownFile(named: "专栏/子稿.md", text: "乙稿")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: rootFileURL))
        let rootTabID = try #require(model.selectedTabID)
        model.openFile(WorkspaceFile(url: nestedFileURL))
        let nestedTabID = try #require(model.selectedTabID)
        model.selectedTabID = rootTabID
        model.updateSelection(NSRange(location: 2, length: 0), for: rootTabID)
        model.updateSelection(NSRange(location: 2, length: 0), for: nestedTabID)

        let mounted = try await mountSelectedImageIngressEditor(model: model)
        let textView = try #require(mounted.textView as? MarkdownNSTextView)
        let originalTextView = ObjectIdentifier(textView)
        #expect(textView.string == "甲稿")

        textView.setMarkedText(
            "pinyin",
            selectedRange: NSRange(location: 6, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(textView.hasMarkedText())

        model.selectedTabID = nestedTabID
        await settleImageIngressUI(milliseconds: 80)
        #expect(ObjectIdentifier(textView) == originalTextView)
        #expect(textView.hasMarkedText())
        #expect(model.text(for: rootTabID) == "甲稿")
        #expect(model.text(for: nestedTabID) == "乙稿")

        let markedRange = textView.markedRange()
        #expect(markedRange.location != NSNotFound)
        let productionDelegate = textView.delegate
        textView.delegate = nil
        textView.setMarkedText(
            "",
            selectedRange: NSRange(location: 0, length: 0),
            replacementRange: markedRange
        )
        textView.unmarkText()
        textView.delegate = productionDelegate
        #expect(!textView.hasMarkedText())
        #expect(model.text(for: rootTabID) == "甲稿")
        #expect(model.text(for: nestedTabID) == "乙稿")
        await settleImageIngressUI(milliseconds: 160)

        #expect(ObjectIdentifier(textView) == originalTextView)
        #expect(textView.string == "乙稿")
        #expect(model.selectedTabID == nestedTabID)

        let pngData = try makeIntegrationPNGData(
            NSColor(calibratedRed: 0.24, green: 0.51, blue: 0.77, alpha: 1)
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(pasteboard.setData(pngData, forType: .png))
        #expect(textView.readSelection(from: pasteboard, type: .png))
        await settleImageIngressUI()

        let markdown = "![粘贴图片](../assets/粘贴图片.png)"
        #expect(model.text(for: rootTabID) == "甲稿")
        #expect(model.text(for: nestedTabID) == "乙稿\(markdown)")
        #expect(textView.string == model.text(for: nestedTabID))
        #expect(try Data(contentsOf: rootFileURL) == Data("甲稿".utf8))
        let assetURL = try #require(environment.assetURLs().first)
        #expect(try environment.assetURLs().count == 1)
        #expect(assetURL.lastPathComponent == "粘贴图片.png")
        #expect(try Data(contentsOf: assetURL) == pngData)
    }
}

@MainActor
private struct MountedImageIngressEditor {
    let window: NSWindow
    let textView: NSTextView
}

private struct ImageIngressAppModelHarness: View {
    @ObservedObject var model: AppModel
    let tabID: UUID

    var body: some View {
        MarkdownTextView(
            documentID: tabID,
            text: Binding(
                get: { model.text(for: tabID) },
                set: { model.updateText($0, for: tabID) }
            ),
            selection: Binding(
                get: { model.selection(for: tabID) },
                set: { model.updateSelection($0, for: tabID) }
            ),
            onImportImage: { model.archiveImportedImage($0, for: tabID) }
        )
        .frame(width: 640, height: 420)
    }
}

private struct SelectedImageIngressAppModelHarness: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let index = model.selectedTabIndex {
            let tabID = model.tabs[index].id
            MarkdownTextView(
                documentID: tabID,
                text: Binding(
                    get: { model.text(for: tabID) },
                    set: { model.updateText($0, for: tabID) }
                ),
                selection: Binding(
                    get: { model.selection(for: tabID) },
                    set: { model.updateSelection($0, for: tabID) }
                ),
                onImportImage: { model.archiveImportedImage($0, for: tabID) }
            )
            .frame(width: 640, height: 420)
        }
    }
}

@MainActor
private final class IMEImageIngressState: ObservableObject {
    let documentA: UUID
    let documentB: UUID
    let markdownA = "![A](assets/A.png)"
    let markdownB = "![B](assets/B.png)"

    @Published var activeDocumentID: UUID
    @Published private var texts: [UUID: String]
    @Published private var selections: [UUID: NSRange]
    private(set) var importedDocumentIDs: [UUID] = []

    init() {
        let documentA = UUID()
        let documentB = UUID()
        self.documentA = documentA
        self.documentB = documentB
        activeDocumentID = documentA
        texts = [documentA: "甲稿", documentB: "乙稿"]
        selections = [documentA: NSRange(location: 2, length: 0),
                      documentB: NSRange(location: 2, length: 0)]
    }

    func text(for documentID: UUID) -> String { texts[documentID, default: ""] }

    func updateText(_ text: String, for documentID: UUID) {
        texts[documentID] = text
    }

    func selection(for documentID: UUID) -> NSRange {
        selections[documentID, default: NSRange(location: 0, length: 0)]
    }

    func updateSelection(_ selection: NSRange, for documentID: UUID) {
        selections[documentID] = selection
    }

    func importImage(for documentID: UUID) -> String {
        importedDocumentIDs.append(documentID)
        return documentID == documentA ? markdownA : markdownB
    }
}

private struct IMEImageIngressHarness: View {
    @ObservedObject var state: IMEImageIngressState

    var body: some View {
        let documentID = state.activeDocumentID
        MarkdownTextView(
            documentID: documentID,
            text: Binding(
                get: { state.text(for: documentID) },
                set: { state.updateText($0, for: documentID) }
            ),
            selection: Binding(
                get: { state.selection(for: documentID) },
                set: { state.updateSelection($0, for: documentID) }
            ),
            onImportImage: { _ in state.importImage(for: documentID) }
        )
        .frame(width: 640, height: 420)
    }
}

@MainActor
private func mountIMEImageIngressEditor(
    state: IMEImageIngressState
) async throws -> MountedImageIngressEditor {
    _ = NSApplication.shared
    let hostingView = NSHostingView(rootView: IMEImageIngressHarness(state: state))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.contentView = hostingView
    hostingView.layoutSubtreeIfNeeded()
    await settleImageIngressUI()
    guard let textView = findImageIngressTextView(in: hostingView) else {
        window.close()
        throw ImageIngressIntegrationError.textViewNotFound
    }
    _ = window.makeFirstResponder(textView)
    #expect(!window.isVisible)
    ImageIngressWindowRetainer.shared.windows.append(window)
    return MountedImageIngressEditor(window: window, textView: textView)
}

@MainActor
private func mountImageIngressEditor(
    model: AppModel,
    tabID: UUID
) async throws -> MountedImageIngressEditor {
    _ = NSApplication.shared
    let hostingView = NSHostingView(
        rootView: ImageIngressAppModelHarness(model: model, tabID: tabID)
    )
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.contentView = hostingView
    hostingView.layoutSubtreeIfNeeded()
    await settleImageIngressUI()

    guard let textView = findImageIngressTextView(in: hostingView) else {
        window.close()
        throw ImageIngressIntegrationError.textViewNotFound
    }
    _ = window.makeFirstResponder(textView)
    #expect(!window.isVisible)
    ImageIngressWindowRetainer.shared.windows.append(window)
    return MountedImageIngressEditor(window: window, textView: textView)
}

@MainActor
private func mountSelectedImageIngressEditor(
    model: AppModel
) async throws -> MountedImageIngressEditor {
    _ = NSApplication.shared
    let hostingView = NSHostingView(
        rootView: SelectedImageIngressAppModelHarness(model: model)
    )
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.contentView = hostingView
    hostingView.layoutSubtreeIfNeeded()
    await settleImageIngressUI()

    guard let textView = findImageIngressTextView(in: hostingView) else {
        window.close()
        throw ImageIngressIntegrationError.textViewNotFound
    }
    _ = window.makeFirstResponder(textView)
    #expect(!window.isVisible)
    ImageIngressWindowRetainer.shared.windows.append(window)
    return MountedImageIngressEditor(window: window, textView: textView)
}

@MainActor
private func verifySuccessfulImageIngress(
    environment: ImageIngressIntegrationEnvironment,
    model: AppModel,
    mounted: MountedImageIngressEditor,
    fileURL: URL,
    tabID: UUID,
    expectedText: String,
    expectedSelection: NSRange,
    markdown: String,
    expectedAssetFilename: String,
    expectedAssetData: Data
) async throws {
    #expect(model.text(for: tabID) == expectedText)
    #expect(mounted.textView.string == expectedText)
    #expect(model.selection(for: tabID) == expectedSelection)
    #expect(mounted.textView.selectedRange() == expectedSelection)
    #expect(expectedText.components(separatedBy: markdown).count - 1 == 1)

    let assetURLs = try environment.assetURLs()
    #expect(assetURLs.count == 1)
    let assetURL = try #require(assetURLs.first)
    #expect(assetURL.lastPathComponent == expectedAssetFilename)
    let archivedData = try Data(contentsOf: assetURL)
    #expect(archivedData == expectedAssetData)
    #expect(sha256(archivedData) == sha256(expectedAssetData))
    #expect(model.selectedImagePreviewURL() == assetURL.standardizedFileURL)
    #expect(NSImage(contentsOf: assetURL) != nil)
    #expect(await waitForImageIngressFileTree(model) {
        $0.isDirectory && $0.name == AssetManager.assetsDirectoryName
    })

    let dirtyTab = try #require(model.tabs.first { $0.id == tabID })
    #expect(dirtyTab.isDirty)
    #expect(dirtyTab.buffer.revision == 1)
    let loadedRecoveryBeforeSave = try environment.recoveryStore.load(
        sourcePath: fileURL.path
    )
    let recoveryBeforeSave = try #require(loadedRecoveryBeforeSave)
    #expect(recoveryBeforeSave.text == expectedText)
    #expect(recoveryBeforeSave.revision == dirtyTab.buffer.revision)

    model.saveSelectedNow()
    let expectedDiskData = Data(expectedText.utf8)
    #expect(try Data(contentsOf: fileURL) == expectedDiskData)
    #expect(try DiskFingerprint.make(for: fileURL).contentSHA256 == sha256(expectedDiskData))
    #expect(model.tabs.first { $0.id == tabID }?.isDirty == false)
    #expect(model.conflict == nil)
    #expect(try environment.assetURLs().count == 1)
    let loadedRecoveryAfterSave = try environment.recoveryStore.load(
        sourcePath: fileURL.path
    )
    let recoveryAfterSave = try #require(loadedRecoveryAfterSave)
    #expect(recoveryAfterSave.text == expectedText)

    let reopened = environment.makeModel()
    #expect(reopened.openWorkspace(environment.workspaceURL))
    await reopened.waitForSessionRestoration()
    let reopenedTab = try #require(reopened.tabs.first {
        $0.url.standardizedFileURL == fileURL.standardizedFileURL
    })
    #expect(reopened.text(for: reopenedTab.id) == expectedText)
    #expect(!reopenedTab.isDirty)
    #expect(!reopenedTab.requiresRecoveryDecision)
    #expect(reopened.conflict == nil)
    #expect(reopened.selectedImagePreviewURL() == assetURL.standardizedFileURL)
    #expect(NSImage(contentsOf: assetURL) != nil)
    #expect(try environment.assetURLs().count == 1)
    #expect(try Data(contentsOf: assetURL) == expectedAssetData)
}

@MainActor
private func waitForImageIngressFileTree(
    _ model: AppModel,
    matching predicate: @escaping (WorkspaceNode) -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(1))
    while clock.now < deadline {
        if model.fileTree.contains(where: predicate) { return true }
        try? await clock.sleep(for: .milliseconds(1))
    }
    return model.fileTree.contains(where: predicate)
}

@MainActor
private func findImageIngressTextView(in view: NSView) -> NSTextView? {
    if let scrollView = view as? NSScrollView,
       let textView = scrollView.documentView as? NSTextView {
        return textView
    }
    for subview in view.subviews {
        if let found = findImageIngressTextView(in: subview) { return found }
    }
    return nil
}

@MainActor
private func settleImageIngressUI(milliseconds: Int = 140) async {
    await Task.yield()
    try? await Task.sleep(for: .milliseconds(milliseconds))
}

@MainActor
private func makeIntegrationPNGData(_ color: NSColor) throws -> Data {
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: 3,
        pixelsHigh: 2,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ))
    bitmap.setColor(color, atX: 0, y: 0)
    bitmap.setColor(.white, atX: 1, y: 0)
    bitmap.setColor(.black, atX: 2, y: 1)
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

@MainActor
private final class ImageIngressWindowRetainer {
    static let shared = ImageIngressWindowRetainer()
    var windows: [NSWindow] = []
}

private struct ImageIngressIntegrationEnvironment {
    let rootURL: URL
    let workspaceURL: URL
    let applicationSupportURL: URL
    let recoveryURL: URL
    let defaultsSuiteName: String
    let userDefaults: UserDefaults

    init() throws {
        let identifier = UUID().uuidString
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("KuaidaoImageIngressIntegration-\(identifier)", isDirectory: true)
        workspaceURL = rootURL.appendingPathComponent("Workspace", isDirectory: true)
        applicationSupportURL = rootURL
            .appendingPathComponent("ApplicationSupport", isDirectory: true)
        recoveryURL = applicationSupportURL.appendingPathComponent("Recovery", isDirectory: true)
        defaultsSuiteName = "KuaidaoImageIngressIntegration.\(identifier)"
        userDefaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
        try FileManager.default.createDirectory(
            at: workspaceURL,
            withIntermediateDirectories: true
        )
    }

    var recoveryStore: RecoveryStore {
        RecoveryStore(rootURL: recoveryURL)
    }

    @MainActor
    func makeModel() -> AppModel {
        AppModel(
            applicationSupport: applicationSupportURL,
            userDefaults: userDefaults,
            restorePreviousWorkspace: false,
            monitorExternalChanges: false
        )
    }

    func createMarkdownFile(named name: String, text: String) throws -> URL {
        let url = workspaceURL.appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }

    func assetURLs() throws -> [URL] {
        let assetsURL = workspaceURL
            .appendingPathComponent(AssetManager.assetsDirectoryName, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: assetsURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return [] }
        return try FileManager.default.contentsOfDirectory(
            at: assetsURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ).filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    func cleanUp() {
        userDefaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private enum ImageIngressIntegrationError: Error {
    case textViewNotFound
}
