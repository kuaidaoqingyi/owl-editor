import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum AssetManagerError: Error, Equatable {
    case invalidFilename
    case invalidImageData
    case unsupportedImageFormat
    case assetsPathIsNotDirectory
}

extension AssetManagerError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidFilename:
            "图片文件名不安全。"
        case .invalidImageData:
            "文件不是完整且可读取的图片。"
        case .unsupportedImageFormat:
            "仅支持 PNG、JPEG 和 GIF 图片。"
        case .assetsPathIsNotDirectory:
            "工作区中的 assets 不是文件夹。"
        }
    }
}

public struct AssetManager {
    public static let assetsDirectoryName = "assets"

    private let fileManager: FileManager
    private let fileOperations: WorkspaceFileOperations

    public init(
        workspaceRoot: URL,
        fileManager: FileManager = .default
    ) throws {
        self.fileManager = fileManager
        self.fileOperations = try WorkspaceFileOperations(
            workspaceRoot: workspaceRoot,
            fileManager: fileManager
        )
    }

    public func archiveImage(
        at sourceURL: URL,
        preferredFilename: String? = nil
    ) throws -> String {
        let data = try Data(contentsOf: sourceURL, options: [.mappedIfSafe])
        return try archiveImage(
            data: data,
            originalFilename: preferredFilename ?? sourceURL.lastPathComponent
        )
    }

    public func archiveImage(
        data: Data,
        originalFilename: String
    ) throws -> String {
        let validatedFilename: String
        do {
            validatedFilename = try WorkspacePathResolver.validateSingleComponent(originalFilename)
        } catch {
            throw AssetManagerError.invalidFilename
        }

        let imageFormat = try validatedImageFormat(for: data)
        let filename = canonicalFilename(
            validatedFilename,
            for: imageFormat
        )
        let assetsDirectory = try prepareAssetsDirectory()
        let digest = SHA256.hash(data: data)
        if let existing = try existingAsset(
            with: digest,
            matching: imageFormat,
            in: assetsDirectory
        ) {
            return relativePath(for: existing.lastPathComponent)
        }

        var sequence = 1
        while true {
            let candidateName = sequencedFilename(filename, sequence: sequence)
            let relativePath = relativePath(for: candidateName)
            do {
                try fileOperations.createFile(at: relativePath, contents: data)
                return relativePath
            } catch WorkspaceFileOperationsError.itemAlreadyExists {
                sequence += 1
            }
        }
    }

    private func validatedImageFormat(for data: Data) throws -> SupportedImageFormat {
        guard
            !data.isEmpty,
            let imageSource = CGImageSourceCreateWithData(
                data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary
            ),
            CGImageSourceGetStatus(imageSource) == .statusComplete,
            let typeIdentifier = CGImageSourceGetType(imageSource)
        else {
            throw AssetManagerError.invalidImageData
        }

        guard let format = SupportedImageFormat(typeIdentifier: typeIdentifier) else {
            throw AssetManagerError.unsupportedImageFormat
        }

        guard CGImageSourceGetCount(imageSource) > 0 else {
            throw AssetManagerError.invalidImageData
        }

        let decodingOptions = [
            kCGImageSourceShouldCache: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        guard
            CGImageSourceGetStatusAtIndex(imageSource, 0) == .statusComplete,
            let image = CGImageSourceCreateImageAtIndex(
                imageSource,
                0,
                decodingOptions
            ),
            image.width > 0,
            image.height > 0
        else {
            throw AssetManagerError.invalidImageData
        }

        return format
    }

    private func canonicalFilename(
        _ filename: String,
        for imageFormat: SupportedImageFormat
    ) -> String {
        let filename = filename as NSString
        let basename = filename.pathExtension.isEmpty
            ? filename as String
            : filename.deletingPathExtension
        return "\(basename).\(imageFormat.filenameExtension)"
    }

    private func prepareAssetsDirectory() throws -> URL {
        let assetsURL = try fileOperations.resolvedURL(
            for: Self.assetsDirectoryName
        )
        if fileOperations.itemExists(at: assetsURL) {
            var isDirectory: ObjCBool = false
            guard
                fileManager.fileExists(atPath: assetsURL.path, isDirectory: &isDirectory),
                isDirectory.boolValue
            else {
                throw AssetManagerError.assetsPathIsNotDirectory
            }
            return assetsURL
        }

        return try fileOperations.createDirectory(at: Self.assetsDirectoryName)
    }

    private func existingAsset(
        with digest: SHA256.Digest,
        matching imageFormat: SupportedImageFormat,
        in assetsDirectory: URL
    ) throws -> URL? {
        let urls = try fileManager.contentsOfDirectory(
            at: assetsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }

        for url in urls {
            let values = try url.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
            )
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                continue
            }
            guard url.pathExtension == imageFormat.filenameExtension else { continue }

            let existingData = try Data(contentsOf: url, options: [.mappedIfSafe])
            if SHA256.hash(data: existingData) == digest {
                return url
            }
        }
        return nil
    }

    private func sequencedFilename(_ filename: String, sequence: Int) -> String {
        guard sequence > 1 else { return filename }

        let filenameURL = URL(fileURLWithPath: filename)
        let pathExtension = filenameURL.pathExtension
        guard !pathExtension.isEmpty else {
            return "\(filename)-\(sequence)"
        }

        let basename = filenameURL.deletingPathExtension().lastPathComponent
        return "\(basename)-\(sequence).\(pathExtension)"
    }

    private func relativePath(for filename: String) -> String {
        "\(Self.assetsDirectoryName)/\(filename)"
    }
}

private enum SupportedImageFormat {
    case png
    case jpeg
    case gif

    init?(typeIdentifier: CFString) {
        switch typeIdentifier as String {
        case UTType.png.identifier:
            self = .png
        case UTType.jpeg.identifier:
            self = .jpeg
        case UTType.gif.identifier:
            self = .gif
        default:
            return nil
        }
    }

    var filenameExtension: String {
        switch self {
        case .png:
            "png"
        case .jpeg:
            "jpg"
        case .gif:
            "gif"
        }
    }

}
