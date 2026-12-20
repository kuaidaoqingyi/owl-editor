import AppKit
import Foundation
import Testing
@testable import KuaidaoEditor

@Suite("图片路径回归", .serialized)
@MainActor
struct AppModelImagePathTests {
    @Test("图片后台缩略只缓存当前文件，替换后重新加载，换段和切稿隐藏旧图")
    func previewThumbnailAndInvalidation() async throws {
        let environment = try AppModelImageTestEnvironment()
        defer { environment.cleanUp() }
        let document = try environment.createMarkdownFile(at: "draft.md")
        let second = try environment.createMarkdownFile(at: "second.md")
        let imageURL = environment.workspaceURL.appendingPathComponent("photo.png")
        try makeAppModelImagePathPNGData(.systemBlue, width: 1040).write(to: imageURL)
        let model = environment.makeModel()
        #expect(model.selectedImagePreviewRequest == nil)
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: document))
        let tabID = try #require(model.selectedTabID)
        let text = "![相片](photo.png)\n正文\n"
        model.updateText(text, for: tabID)
        let request = try #require(model.selectedImagePreviewRequest)
        let loader = ImagePreviewLoader()
        let first = try #require(await loader.load(request))
        #expect(first.image.width <= 520)
        let repeated = try #require(await loader.load(request))
        #expect(first.image === repeated.image)

        try makeAppModelImagePathPNGData(.systemGreen).write(to: imageURL, options: .atomic)
        let replaced = try #require(await loader.load(request))
        #expect(replaced.image.width == 2)
        #expect(first.image !== replaced.image)
        model.updateSelection((text as NSString).range(of: "正文"), for: tabID)
        let body = try #require(model.selectedImagePreviewRequest)
        #expect(body != request)
        #expect(await loader.load(body) == nil)
        model.updateText("![相片](photo.png)\n", for: tabID)
        model.updateSelection(NSRange(location: 900, length: 0), for: tabID)
        #expect(model.selectedImagePreviewURL() == nil)
        model.openFile(WorkspaceFile(url: second))
        let other = try #require(model.selectedImagePreviewRequest)
        #expect(other != request)
        #expect(await loader.load(other) == nil)
        model.saveAllNow()
    }

    @Test("根目录稿件使用 assets 相对路径并可预览")
    func rootDocumentUsesWorkspaceAssetPath() throws {
        let environment = try AppModelImageTestEnvironment()
        defer { environment.cleanUp() }

        let documentURL = try environment.createMarkdownFile(at: "draft.md")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: documentURL))

        let imageData = try makeAppModelImagePathPNGData(.systemBlue)
        let markdown = try #require(model.archiveImportedImage(.pngData(
            imageData,
            suggestedFilename: "封面 图.png"
        )))
        #expect(markdown == "![封面 图](<assets/封面 图.png>)")

        let assetURL = environment.workspaceURL
            .appendingPathComponent("assets/封面 图.png")
        #expect(FileManager.default.fileExists(atPath: assetURL.path))
        #expect(try Data(contentsOf: assetURL) == imageData)
        #expect(NSImage(contentsOf: assetURL) != nil)

        let tabID = try #require(model.selectedTabID)
        model.updateText(markdown, for: tabID)
        #expect(model.selectedImagePreviewURL() == assetURL.standardizedFileURL)
        model.saveAllNow()
    }

    @Test("子目录稿件使用指向根 assets 的 POSIX 相对路径")
    func nestedDocumentUsesDocumentRelativeAssetPath() throws {
        let environment = try AppModelImageTestEnvironment()
        defer { environment.cleanUp() }

        let documentURL = try environment.createMarkdownFile(at: "专栏/draft.md")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: documentURL))

        let imageData = try makeAppModelImagePathPNGData(.systemGreen)
        let markdown = try #require(model.archiveImportedImage(.pngData(
            imageData,
            suggestedFilename: "插图.png"
        )))
        #expect(markdown == "![插图](../assets/插图.png)")
        #expect(!FileManager.default.fileExists(
            atPath: environment.workspaceURL.appendingPathComponent("专栏/assets").path
        ))

        let assetURL = environment.workspaceURL.appendingPathComponent("assets/插图.png")
        #expect(try Data(contentsOf: assetURL) == imageData)
        #expect(NSImage(contentsOf: assetURL) != nil)
        let tabID = try #require(model.selectedTabID)
        model.updateText(markdown, for: tabID)
        #expect(model.selectedImagePreviewURL() == assetURL.standardizedFileURL)
        model.saveAllNow()
    }

    @Test("预览拒绝穿越工作区和符号链接逃逸")
    func previewRejectsUnsafePaths() throws {
        let environment = try AppModelImageTestEnvironment()
        defer { environment.cleanUp() }

        let documentURL = try environment.createMarkdownFile(at: "专栏/draft.md")
        let outsideImage = environment.rootURL.appendingPathComponent("outside.png")
        try Data("outside".utf8).write(to: outsideImage)
        let escapeLink = documentURL.deletingLastPathComponent().appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(
            at: escapeLink,
            withDestinationURL: environment.rootURL
        )

        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: documentURL))
        let tabID = try #require(model.selectedTabID)

        model.updateText("![outside](%2E%2E/%2E%2E/outside.png)", for: tabID)
        #expect(model.selectedImagePreviewURL() == nil)

        model.updateText("![outside](escape/outside.png)", for: tabID)
        #expect(model.selectedImagePreviewURL() == nil)

        model.updateText("![outside](file:///\(outsideImage.path))", for: tabID)
        #expect(model.selectedImagePreviewURL() == nil)
        model.saveAllNow()
    }
}

@MainActor
private func makeAppModelImagePathPNGData(_ color: NSColor, width: Int = 2) throws -> Data {
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: 2,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ))
    bitmap.setColor(try #require(color.usingColorSpace(.deviceRGB)), atX: 0, y: 0)
    bitmap.setColor(.white, atX: 1, y: 1)
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

private struct AppModelImageTestEnvironment {
    let rootURL: URL
    let workspaceURL: URL
    let applicationSupportURL: URL
    let defaultsSuiteName: String
    let userDefaults: UserDefaults

    init() throws {
        let identifier = UUID().uuidString
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("KuaidaoAppModelImageTests-\(identifier)", isDirectory: true)
        workspaceURL = rootURL.appendingPathComponent("Workspace", isDirectory: true)
        applicationSupportURL = rootURL.appendingPathComponent("ApplicationSupport", isDirectory: true)
        defaultsSuiteName = "KuaidaoAppModelImageTests.\(identifier)"
        userDefaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
        try FileManager.default.createDirectory(
            at: workspaceURL,
            withIntermediateDirectories: true
        )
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

    func createMarkdownFile(at relativePath: String) throws -> URL {
        let url = workspaceURL.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data().write(to: url)
        return url
    }

    func cleanUp() {
        userDefaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: rootURL)
    }
}
