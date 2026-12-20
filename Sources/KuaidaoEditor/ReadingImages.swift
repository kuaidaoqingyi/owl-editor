import AppKit

struct ReadingImageContext: Equatable, Sendable {
    let workspaceURL: URL
    let documentURL: URL
}

extension AppModel {
    var readingImageContext: ReadingImageContext? {
        guard theme == .reading, let workspaceURL, let index = selectedTabIndex,
              tabs[index].url.isWithinDirectory(workspaceURL) else { return nil }
        return ReadingImageContext(workspaceURL: workspaceURL, documentURL: tabs[index].url)
    }
}

@MainActor
final class ReadingImageCache {
    private let loader = ImagePreviewLoader()
    private let images = NSCache<NSString, NSImage>()
    private var pending: [String: Task<Void, Never>] = [:]
    private var failed: Set<String> = []
    private var context: ReadingImageContext?

    init() {
        images.totalCostLimit = 64 * 1024 * 1024
        images.countLimit = 32
    }

    deinit {
        for task in pending.values { task.cancel() }
    }

    func reset(context: ReadingImageContext?) {
        guard context != self.context else { return }
        for task in pending.values { task.cancel() }
        pending.removeAll()
        failed.removeAll()
        images.removeAllObjects()
        self.context = context
    }

    func image(for markdown: String, onLoad: @escaping @MainActor () -> Void) -> NSImage? {
        guard let context else { return nil }
        if let image = images.object(forKey: markdown as NSString) { return image }
        guard pending[markdown] == nil, !failed.contains(markdown) else { return nil }
        pending[markdown] = Task(priority: .utility) { [weak self, loader] in
            let decoded = await loader.loadReadingImage(markdown, context: context)
            guard let self, !Task.isCancelled else { return }
            self.pending[markdown] = nil
            guard let decoded else {
                self.failed.insert(markdown)
                return
            }
            let size = NSSize(width: decoded.width, height: decoded.height)
            let image = NSImage(cgImage: decoded, size: size)
            self.images.setObject(image, forKey: markdown as NSString, cost: decoded.bytesPerRow * decoded.height)
            onLoad()
        }
        return nil
    }
}
