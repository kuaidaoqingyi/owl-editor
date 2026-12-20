import AppKit
import Foundation
import Testing
@testable import KuaidaoCore

// Regression: ISSUE-002 — 损坏或伪装字节可被当作图片永久归档。
// Found by /qa on 2026-08-13.
// Report: .gstack/qa-reports/qa-report-kuaidao-image-ingress-2026-08-13.md
@Suite("图片资产内容校验", .serialized)
struct AssetManagerImageValidationTests {
    @Test("损坏图片不会创建 assets")
    func corruptImageIsRejectedBeforeCreatingAssets() throws {
        let workspace = try makeValidationWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let manager = try AssetManager(workspaceRoot: workspace)

        #expect(throws: AssetManagerError.invalidImageData) {
            try manager.archiveImage(
                data: Data("不是图片".utf8),
                originalFilename: "伪装.png"
            )
        }
        #expect(!FileManager.default.fileExists(
            atPath: workspace.appendingPathComponent("assets").path
        ))
    }

    @Test("PNG JPEG GIF 按真实格式规范扩展名")
    func supportedFormatsUseCanonicalExtensions() throws {
        let workspace = try makeValidationWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let manager = try AssetManager(workspaceRoot: workspace)

        let png = try manager.archiveImage(
            data: makeValidationImage(.png, seed: 1),
            originalFilename: "蓝图.jpg"
        )
        let jpeg = try manager.archiveImage(
            data: makeValidationImage(.jpeg, seed: 2),
            originalFilename: "绿图.PNG"
        )
        let gif = try manager.archiveImage(
            data: makeValidationImage(.gif, seed: 3),
            originalFilename: "动图.webp"
        )

        #expect(png == "assets/蓝图.png")
        #expect(jpeg == "assets/绿图.jpg")
        #expect(gif == "assets/动图.gif")
        for path in [png, jpeg, gif] {
            #expect(NSImage(contentsOf: workspace.appendingPathComponent(path)) != nil)
        }
    }

    @Test("等价扩展名的相同内容只保留一份")
    func equivalentExtensionsStillDeduplicate() throws {
        let workspace = try makeValidationWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let manager = try AssetManager(workspaceRoot: workspace)
        let data = try makeValidationImage(.jpeg, seed: 4)

        let first = try manager.archiveImage(data: data, originalFilename: "封面.JPEG")
        let second = try manager.archiveImage(data: data, originalFilename: "另一张.jpg")
        let assets = try FileManager.default.contentsOfDirectory(
            at: workspace.appendingPathComponent("assets"),
            includingPropertiesForKeys: nil
        )

        #expect(first == "assets/封面.jpg")
        #expect(second == first)
        #expect(assets.count == 1)
    }

    @Test("错误扩展名的同内容旧文件不影响规范扩展名去重")
    func mismatchedLegacyExtensionsDoNotBypassCanonicalDeduplication() throws {
        let workspace = try makeValidationWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let assets = workspace.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(
            at: assets,
            withIntermediateDirectories: false
        )
        let data = try makeValidationImage(.png, seed: 5)
        let legacyJPEG = assets.appendingPathComponent("旧封面.jpg")
        let legacyMarkdown = assets.appendingPathComponent("说明.md")
        try data.write(to: legacyJPEG)
        try data.write(to: legacyMarkdown)
        let manager = try AssetManager(workspaceRoot: workspace)

        let canonical = try manager.archiveImage(
            data: data,
            originalFilename: "新封面.jpeg"
        )
        let reused = try manager.archiveImage(
            data: data,
            originalFilename: "其他名字.jpg"
        )
        let archivedFiles = try FileManager.default.contentsOfDirectory(
            at: assets,
            includingPropertiesForKeys: nil
        )

        #expect(canonical == "assets/新封面.png")
        #expect(reused == canonical)
        #expect(archivedFiles.count == 3)
        #expect(try Data(contentsOf: legacyJPEG) == data)
        #expect(try Data(contentsOf: legacyMarkdown) == data)
        #expect(try Data(contentsOf: workspace.appendingPathComponent(canonical)) == data)
    }

    @Test("同名不同真实图片按序号保存")
    func distinctImagesWithSameNameAreSequenced() throws {
        let workspace = try makeValidationWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let manager = try AssetManager(workspaceRoot: workspace)

        let first = try manager.archiveImage(
            data: makeValidationImage(.png, seed: 5),
            originalFilename: "配图.png"
        )
        let second = try manager.archiveImage(
            data: makeValidationImage(.png, seed: 6),
            originalFilename: "配图.png"
        )

        #expect(first == "assets/配图.png")
        #expect(second == "assets/配图-2.png")
    }
}

private func makeValidationWorkspace() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("AssetManagerValidation-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

private func makeValidationImage(
    _ type: NSBitmapImageRep.FileType,
    seed: UInt8
) throws -> Data {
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
    bitmap.setColor(
        NSColor(calibratedRed: CGFloat(seed) / 8, green: 0.35, blue: 0.65, alpha: 1),
        atX: 0,
        y: 0
    )
    bitmap.setColor(.black, atX: 1, y: 0)
    bitmap.setColor(.white, atX: 2, y: 1)
    return try #require(bitmap.representation(using: type, properties: [:]))
}
