import AppKit
import Foundation
import Testing
@testable import KuaidaoCore

@Test("图片归档到 assets 并返回 POSIX 相对路径")
func archivesImageWithChineseFilename() throws {
    let workspace = try makeAssetWorkspace()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let source = workspace.appendingPathComponent("导入来源-封面.png")
    let imageData = try makeAssetTestImageData(.png, seed: 1)
    try imageData.write(to: source)
    let manager = try AssetManager(workspaceRoot: workspace)

    let relativePath = try manager.archiveImage(
        at: source,
        preferredFilename: "中文封面.png"
    )

    #expect(relativePath == "assets/中文封面.png")
    #expect(!relativePath.hasPrefix("/"))
    #expect(try Data(
        contentsOf: workspace.appendingPathComponent(relativePath)
    ) == imageData)
}

@Test("相同内容使用已归档文件，不再复制")
func reusesAssetWithSameContent() throws {
    let workspace = try makeAssetWorkspace()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let manager = try AssetManager(workspaceRoot: workspace)
    let imageData = try makeAssetTestImageData(.png, seed: 2)

    let first = try manager.archiveImage(
        data: imageData,
        originalFilename: "封面.png"
    )
    let reused = try manager.archiveImage(
        data: imageData,
        originalFilename: "另一个名字.PNG"
    )
    let assets = try FileManager.default.contentsOfDirectory(
        at: workspace.appendingPathComponent("assets"),
        includingPropertiesForKeys: nil
    )

    #expect(first == "assets/封面.png")
    #expect(reused == first)
    #expect(assets.map(\.lastPathComponent) == ["封面.png"])
}

@Test("同名不同内容按序号保存，不覆盖旧图")
func sequencesDifferentAssetsWithSameFilename() throws {
    let workspace = try makeAssetWorkspace()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let manager = try AssetManager(workspaceRoot: workspace)

    let first = try manager.archiveImage(
        data: makeAssetTestImageData(.png, seed: 3),
        originalFilename: "配图.png"
    )
    let second = try manager.archiveImage(
        data: makeAssetTestImageData(.png, seed: 4),
        originalFilename: "配图.png"
    )
    let third = try manager.archiveImage(
        data: makeAssetTestImageData(.png, seed: 5),
        originalFilename: "配图.png"
    )

    #expect(first == "assets/配图.png")
    #expect(second == "assets/配图-2.png")
    #expect(third == "assets/配图-3.png")
    #expect(try Data(
        contentsOf: workspace.appendingPathComponent(first)
    ) == makeAssetTestImageData(.png, seed: 3))
}

@Test("图片文件名不得穿越路径")
func rejectsAssetFilenameTraversal() throws {
    let workspace = try makeAssetWorkspace()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let manager = try AssetManager(workspaceRoot: workspace)

    #expect(throws: AssetManagerError.invalidFilename) {
        try manager.archiveImage(
            data: Data("image".utf8),
            originalFilename: "../逃逸.png"
        )
    }
    #expect(throws: AssetManagerError.invalidFilename) {
        try manager.archiveImage(
            data: Data("image".utf8),
            originalFilename: "嵌套/逃逸.png"
        )
    }
    #expect(!FileManager.default.fileExists(
        atPath: workspace.deletingLastPathComponent().appendingPathComponent("逃逸.png").path
    ))
}

@Test("assets 符号链接指向工作区外时拒绝归档")
func rejectsAssetsSymlinkOutsideWorkspace() throws {
    let container = try makeAssetWorkspace()
    defer { try? FileManager.default.removeItem(at: container) }
    let workspace = container.appendingPathComponent("workspace", isDirectory: true)
    let outside = container.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(
        at: workspace.appendingPathComponent("assets"),
        withDestinationURL: outside
    )
    let manager = try AssetManager(workspaceRoot: workspace)

    let imageData = try makeAssetTestImageData(.png, seed: 6)
    #expect(throws: WorkspaceFileOperationsError.pathOutsideWorkspace) {
        try manager.archiveImage(
            data: imageData,
            originalFilename: "封面.png"
        )
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
}

private func makeAssetWorkspace() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("AssetManagerTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

private func makeAssetTestImageData(
    _ type: NSBitmapImageRep.FileType,
    seed: UInt8
) throws -> Data {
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
        NSColor(calibratedRed: CGFloat(seed) / 8, green: 0.25, blue: 0.75, alpha: 1),
        atX: 0,
        y: 0
    )
    bitmap.setColor(.white, atX: 1, y: 1)
    return try #require(bitmap.representation(using: type, properties: [:]))
}
