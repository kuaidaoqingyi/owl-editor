import AppKit
import SwiftUI
import Testing
@testable import KuaidaoEditor

@Suite("Markdown 编辑器图片入口", .serialized)
@MainActor
struct MarkdownTextViewAssetIngressTests {
    @Test("真实 PNG 剪贴板只导入一次并替换当前选区")
    func pngPasteboardImportsOnceAndReplacesSelection() async throws {
        let pngData = try makePNGData()
        let recorder = ImageImportRecorder(markdown: "![粘贴图](assets/粘贴图.png)")
        let mounted = try await mountAssetEditor(
            text: "前缀 待替换 后缀",
            recorder: recorder
        )

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(pasteboard.setData(pngData, forType: .png))

        let selection = (mounted.textView.string as NSString).range(of: "待替换")
        mounted.textView.setSelectedRange(selection)
        let handled = mounted.textView.readSelection(from: pasteboard, type: .png)
        await settleAssetIngressUI()

        #expect(handled)
        #expect(recorder.imports.count == 1)
        let imported = try #require(recorder.imports.first)
        guard case let .pngData(actualData, suggestedFilename) = imported else {
            Issue.record("剪贴入口应传入 PNG 数据")
            return
        }
        #expect(actualData == pngData)
        #expect(suggestedFilename == "粘贴图片.png")
        #expect(mounted.textView.string == "前缀 ![粘贴图](assets/粘贴图.png) 后缀")
        #expect(mounted.state.text == mounted.textView.string)
        #expect(mounted.textView.selectedRange() == NSRange(
            location: selection.location + (recorder.markdown as NSString).length,
            length: 0
        ))
    }

    @Test("拖放生产路径从真实图片文件导入一次并落在文末")
    func imageFileDropPathImportsOnceAtDocumentEnd() async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KuaidaoEditorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let imageURL = temporaryDirectory.appendingPathComponent("拖入图片.PNG")
        try makePNGData().write(to: imageURL, options: .atomic)

        let recorder = ImageImportRecorder(markdown: "![拖入图](assets/拖入图.PNG)")
        let mounted = try await mountAssetEditor(
            text: "原文内容",
            recorder: recorder
        )

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([imageURL as NSURL]))

        let textView = try #require(mounted.textView as? MarkdownNSTextView)
        let localDropPoint = NSPoint(
            x: textView.bounds.maxX - 1,
            y: textView.textContainerOrigin.y + (textView.font?.pointSize ?? 17) / 2
        )
        let windowDropPoint = textView.convert(localDropPoint, to: nil)
        let insertionIndex = textView.dropInsertionIndex(atWindowPoint: windowDropPoint)
        #expect(insertionIndex == (textView.string as NSString).length)
        #expect(recorder.imports.isEmpty)
        #expect(textView.importDroppedImage(from: pasteboard, at: insertionIndex))
        await settleAssetIngressUI()

        #expect(recorder.imports.count == 1)
        let imported = try #require(recorder.imports.first)
        guard case let .file(actualURL) = imported else {
            Issue.record("文件拖放入口应传入图片 URL")
            return
        }
        #expect(actualURL.standardizedFileURL == imageURL.standardizedFileURL)
        #expect(actualURL.pathExtension == "PNG")
        #expect(mounted.textView.string == "原文内容![拖入图](assets/拖入图.PNG)")
        #expect(mounted.state.text == mounted.textView.string)
        #expect(mounted.textView.selectedRange() == NSRange(
            location: ("原文内容" as NSString).length
                + (recorder.markdown as NSString).length,
            length: 0
        ))
        #expect(mounted.state.selection == mounted.textView.selectedRange())
    }
}

@MainActor
private final class ImageImportRecorder {
    let markdown: String
    private(set) var imports: [EditorImageImport] = []

    init(markdown: String) {
        self.markdown = markdown
    }

    func importImage(_ image: EditorImageImport) -> String? {
        imports.append(image)
        return markdown
    }
}

@MainActor
private final class AssetEditorState: ObservableObject {
    @Published var text: String
    @Published var selection = NSRange(location: 0, length: 0)

    init(text: String) {
        self.text = text
    }
}

private struct AssetEditorHarnessView: View {
    @ObservedObject var state: AssetEditorState
    let recorder: ImageImportRecorder

    var body: some View {
        MarkdownTextView(
            documentID: UUID(uuidString: "AA47A270-EF5D-4E19-BBC1-C94A84DCC441")!,
            text: Binding(
                get: { state.text },
                set: { state.text = $0 }
            ),
            selection: Binding(
                get: { state.selection },
                set: { state.selection = $0 }
            ),
            onImportImage: recorder.importImage
        )
        .frame(width: 640, height: 420)
    }
}

@MainActor
private struct MountedAssetEditor {
    let state: AssetEditorState
    let window: NSWindow
    let textView: NSTextView
}

@MainActor
private func mountAssetEditor(
    text: String,
    recorder: ImageImportRecorder
) async throws -> MountedAssetEditor {
    _ = NSApplication.shared
    let state = AssetEditorState(text: text)
    let hostingView = NSHostingView(
        rootView: AssetEditorHarnessView(state: state, recorder: recorder)
    )
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.contentView = hostingView
    hostingView.layoutSubtreeIfNeeded()
    await settleAssetIngressUI()

    guard let textView = findAssetTextView(in: hostingView) else {
        window.close()
        throw AssetIngressTestError.textViewNotFound
    }
    _ = window.makeFirstResponder(textView)
    textView.layoutSubtreeIfNeeded()
    AssetEditorWindowRetainer.shared.windows.append(window)
    return MountedAssetEditor(state: state, window: window, textView: textView)
}

@MainActor
private final class AssetEditorWindowRetainer {
    static let shared = AssetEditorWindowRetainer()
    var windows: [NSWindow] = []
}

@MainActor
private func findAssetTextView(in view: NSView) -> NSTextView? {
    if let textView = view as? NSTextView { return textView }
    for subview in view.subviews {
        if let found = findAssetTextView(in: subview) { return found }
    }
    return nil
}

@MainActor
private func settleAssetIngressUI(milliseconds: UInt64 = 120) async {
    try? await Task.sleep(for: .milliseconds(milliseconds))
    await Task.yield()
}

@MainActor
private func makePNGData() throws -> Data {
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: 2,
        pixelsHigh: 2,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ))
    bitmap.setColor(
        NSColor(calibratedRed: 0.1, green: 0.3, blue: 0.9, alpha: 1),
        atX: 0,
        y: 0
    )
    bitmap.setColor(
        NSColor(calibratedRed: 0.1, green: 0.8, blue: 0.3, alpha: 1),
        atX: 1,
        y: 1
    )
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

private enum AssetIngressTestError: Error {
    case textViewNotFound
}
