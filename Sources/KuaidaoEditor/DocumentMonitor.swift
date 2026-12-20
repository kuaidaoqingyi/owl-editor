import Darwin
import Foundation

final class DocumentMonitor {
    private let descriptor: Int32
    private let source: DispatchSourceFileSystemObject

    init?(url: URL, onChange: @escaping @MainActor @Sendable () -> Void) {
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        descriptor = fd
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            // 读取本身可能触发属性通知，避免后台指纹检查反复唤醒自己。
            eventMask: [.write, .extend, .delete, .rename, .revoke],
            queue: .main
        )
        source.setCancelHandler { close(fd) }
        source.setEventHandler { MainActor.assumeIsolated { onChange() } }
        source.resume()
    }

    deinit { source.cancel() }

    func observes(_ url: URL) -> Bool {
        var original = stat()
        var current = stat()
        return fstat(descriptor, &original) == 0 && lstat(url.path, &current) == 0
            && original.st_ino == current.st_ino && original.st_dev == current.st_dev
    }

    // 同名替换不等于改名。只认原句柄对应的同目录、单硬链接普通文件。
    func renamedSibling(of oldURL: URL) -> URL? {
        var info = stat()
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fstat(descriptor, &info) == 0, info.st_nlink == 1,
              fcntl(descriptor, F_GETPATH, &path) == 0 else { return nil }
        let resolved = path.withUnsafeBufferPointer {
            URL(fileURLWithFileSystemRepresentation: $0.baseAddress!, isDirectory: false, relativeTo: nil)
        }
        let parent = oldURL.deletingLastPathComponent()
        guard resolved.deletingLastPathComponent().resolvingSymlinksInPath().path ==
                parent.resolvingSymlinksInPath().path,
              !resolved.lastPathComponent.hasPrefix("."),
              ["md", "markdown"].contains(resolved.pathExtension.lowercased()) else { return nil }
        let candidate = parent.appendingPathComponent(resolved.lastPathComponent)
        var target = stat()
        guard candidate != oldURL, lstat(candidate.path, &target) == 0,
              target.st_mode & S_IFMT == S_IFREG,
              target.st_dev == info.st_dev, target.st_ino == info.st_ino else { return nil }
        return candidate
    }
}
