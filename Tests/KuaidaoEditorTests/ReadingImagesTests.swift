import AppKit
import Testing
@testable import KuaidaoEditor

@MainActor
@Suite("阅读插图", .serialized)
struct ReadingImagesTests {
    @Test("仅为阅读时选中的工作区内稿件提供插图上下文")
    func readingContext() throws {
        let name = "OwlReadingImages-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let workspace = root.appendingPathComponent("稿件", isDirectory: true)
        let defaults = try #require(UserDefaults(suiteName: name))
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let document = workspace.appendingPathComponent("当前.md")
        let outside = root.appendingPathComponent("其他.md")
        try Data().write(to: document)
        try Data().write(to: outside)
        let model = AppModel(applicationSupport: root.appendingPathComponent("Support"), userDefaults: defaults,
                             restorePreviousWorkspace: false, monitorExternalChanges: false)
        try #require(model.openWorkspace(workspace))
        model.openFile(WorkspaceFile(url: document))
        #expect(model.readingImageContext == nil)
        model.theme = .reading
        let context = try #require(model.readingImageContext)
        #expect(context.workspaceURL.path == workspace.path)
        #expect(context.documentURL.path == document.path)
        model.openFile(WorkspaceFile(url: outside))
        #expect(model.selectedFileIsInWorkspace == false)
        #expect(model.readingImageContext == nil)
    }

    @Test("切稿取消旧图，同图合并加载并保持比例，拒绝工作区外的真实图片")
    func readingCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = root.appendingPathComponent("稿件", isDirectory: true)
        let folder = workspace.appendingPathComponent("初稿", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2000, pixelsHigh: 200, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: workspace.appendingPathComponent("封面 图.png"))
        let outside = root.appendingPathComponent("outside.png")
        try png.write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("escape.png"), withDestinationURL: outside
        )
        let current = ReadingImageContext(workspaceURL: workspace, documentURL: folder.appendingPathComponent("新.md"))
        let previous = ReadingImageContext(workspaceURL: workspace, documentURL: folder.appendingPathComponent("旧.md"))
        let markdown = "![配图](../封面%20图.png)"
        let cache = ReadingImageCache()
        cache.reset(context: previous)
        _ = cache.image(for: markdown) { Issue.record("切稿后不应收到旧图回调") }
        cache.reset(context: current)
        var count = 0
        let loaded: @MainActor () -> Void = { count += 1 }
        #expect(cache.image(for: markdown, onLoad: loaded) == nil)
        #expect(cache.image(for: markdown, onLoad: loaded) == nil)
        for _ in 0..<200 {
            if count > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let image = try #require(cache.image(for: markdown, onLoad: loaded))
        #expect(image.size == NSSize(width: 1600, height: 160))
        cache.reset(context: current)
        #expect(cache.image(for: markdown, onLoad: loaded) === image)
        cache.reset(context: nil)
        #expect(cache.image(for: markdown, onLoad: loaded) == nil)

        let loader = ImagePreviewLoader()
        for path in ["%2E%2E/../outside.png", "escape.png", outside.absoluteString, "https://example.invalid/a.png"] {
            let result = await loader.loadReadingImage("![图](\(path))", context: current)
            #expect(result == nil)
        }
        #expect(count == 1)
    }
}
