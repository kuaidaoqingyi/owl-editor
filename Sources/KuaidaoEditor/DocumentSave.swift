import Foundation
import KuaidaoCore

struct DocumentSave: Sendable {
    let result: SaveResult
    let format: TextFileFormat?
    let versionDate: Date?

    init(_ tab: DocumentTab, versions: VersionStore) {
        let data = TextFileCodec.encode(tab.buffer.text, preserving: tab.format)
        result = SaveCoordinator().save(data, to: tab.url, expectedFingerprint: tab.diskFingerprint)
        if case .saved = result {
            format = try? TextFileCodec.decode(data).format
            versionDate = Self.periodicVersion(for: tab, in: versions)
        } else {
            format = nil
            versionDate = nil
        }
    }

    static func periodicVersion(for tab: DocumentTab, in versions: VersionStore) -> Date? {
        let now = Date()
        let last = tab.lastVersionAt ?? (try? versions.versions(sourcePath: tab.url.path).first?.createdAt)
        if let last, now.timeIntervalSince(last) < 300 { return last }
        guard let version = try? versions.create(
            sourcePath: tab.url.path, text: tab.buffer.text, revision: tab.buffer.revision,
            reason: .periodic, now: now
        ) else { return last }
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: now) ?? .distantPast
        _ = try? versions.prune(sourcePath: tab.url.path, keepingMostRecent: 50, newerThan: cutoff)
        return version.createdAt
    }
}

// 每篇稿件最多有一次自动提交。只有明确保存、改路径或退出等操作需要等它交接。
final class AutosaveJob: @unchecked Sendable {
    let snapshot: DocumentTab
    private let queue = DispatchQueue(label: "KuaidaoEditor.autosave", qos: .userInitiated)
    private var completed: DocumentSave?

    init(_ tab: DocumentTab, versions: VersionStore, onComplete: @escaping @MainActor @Sendable (AutosaveJob) -> Void) {
        snapshot = tab
        queue.async { [self] in
            completed = DocumentSave(tab, versions: versions)
            Task { @MainActor in onComplete(self) }
        }
    }

    func result() -> DocumentSave {
        // 结果只能从上述串行队列读写，初始化时已排入提交操作。
        queue.sync { completed! }
    }
}
