import Foundation
import ImageIO
import KuaidaoCore

extension URL {
    func isWithinDirectory(_ root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.path
        let candidatePath = standardizedFileURL.path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }
}

struct ImagePreviewRequest: Equatable, Sendable {
    let documentID: UUID
    let workspaceURL: URL
    let documentURL: URL
    let location: Int
    let revision: UInt64
    let text: String

    func resolvedURL() -> URL? {
        let source = text as NSString
        let paragraph = paragraphRange(in: source)
        guard source.range(of: "![", options: .literal, range: paragraph).location != NSNotFound else {
            return nil
        }
        let paragraphText = source.substring(with: paragraph)
        let paragraphNSString = paragraphText as NSString
        guard let imageSpan = MarkdownProjection.parse(paragraphText).first(where: {
            $0.type == .image
        }) else { return nil }

        let raw = paragraphNSString.substring(with: imageSpan.range)
        return Self.resolveImage(raw, workspaceURL: workspaceURL, documentURL: documentURL)
    }

    static func resolveImage(_ raw: String, workspaceURL: URL, documentURL: URL) -> URL? {
        guard raw.hasPrefix("!["), let opening = raw.range(of: "]("), raw.hasSuffix(")") else { return nil }
        var destination = String(raw[opening.upperBound..<raw.index(before: raw.endIndex)])
        if destination.hasPrefix("<"), destination.hasSuffix(">") {
            destination.removeFirst()
            destination.removeLast()
        }
        destination = destination.removingPercentEncoding ?? destination
        guard !destination.isEmpty,
              !destination.contains("\0"),
              !destination.hasPrefix("/"),
              URL(string: destination)?.scheme == nil else { return nil }

        let root = workspaceURL.standardizedFileURL.resolvingSymlinksInPath()
        let documentDirectory = documentURL.deletingLastPathComponent().standardizedFileURL
        guard documentDirectory.isWithinDirectory(workspaceURL) else {
            return nil
        }

        let candidate = documentDirectory
            .appendingPathComponent(destination)
            .standardizedFileURL
        guard candidate.isWithinDirectory(workspaceURL) else { return nil }

        let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedCandidate.isWithinDirectory(root) else { return nil }
        let values = try? resolvedCandidate.resourceValues(forKeys: [.isRegularFileKey])
        guard values?.isRegularFile == true else { return nil }
        return resolvedCandidate
    }

    private func paragraphRange(in text: NSString) -> NSRange {
        let length = text.length
        guard length > 0 else { return NSRange(location: 0, length: 0) }
        let location = min(max(self.location, 0), length)
        // 文末换行后的光标属于空段，不能继续显示上一段的图。
        if location == length,
           text.character(at: length - 1) == 0x0A
            || text.character(at: length - 1) == 0x0D {
            return NSRange(location: length, length: 0)
        }
        return text.paragraphRange(
            for: NSRange(location: min(location, length - 1), length: 0)
        )
    }
}

actor ImagePreviewLoader {
    static let shared = ImagePreviewLoader()

    struct Thumbnail: Sendable {
        let url: URL
        let image: CGImage
    }

    private struct FileStamp: Equatable {
        let url: URL
        let modified: Date
        let size: UInt64
        let fileNumber: UInt64

        init?(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let modified = attributes[.modificationDate] as? Date,
                  let size = attributes[.size] as? UInt64,
                  let fileNumber = attributes[.systemFileNumber] as? UInt64 else { return nil }
            self.url = url
            self.modified = modified
            self.size = size
            self.fileNumber = fileNumber
        }
    }

    private var cached: (stamp: FileStamp, thumbnail: Thumbnail)?

    func load(_ request: ImagePreviewRequest) -> Thumbnail? {
        guard !Task.isCancelled, let url = request.resolvedURL(),
              !Task.isCancelled, let stamp = FileStamp(url) else { return nil }
        if let cached, cached.stamp == stamp { return cached.thumbnail }
        guard let image = decode(stamp, maximumSize: 520) else { return nil }
        let thumbnail = Thumbnail(url: url, image: image)
        cached = (stamp, thumbnail)
        return thumbnail
    }

    func loadReadingImage(_ markdown: String, context: ReadingImageContext) -> CGImage? {
        guard !Task.isCancelled, let url = ImagePreviewRequest.resolveImage(
            markdown, workspaceURL: context.workspaceURL, documentURL: context.documentURL
        ), !Task.isCancelled, let stamp = FileStamp(url) else { return nil }
        return decode(stamp, maximumSize: 1600)
    }

    private func decode(_ stamp: FileStamp, maximumSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithURL(stamp.url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              !Task.isCancelled, FileStamp(stamp.url) == stamp else { return nil }
        return image
    }
}
