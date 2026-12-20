import CryptoKit
import Foundation

public struct RecoveryDraft: Codable, Sendable, Equatable {
    public var sourcePath: String
    public var text: String
    public var revision: UInt64
    public var updatedAt: Date

    public init(sourcePath: String, text: String, revision: UInt64, updatedAt: Date) {
        self.sourcePath = sourcePath
        self.text = text
        self.revision = revision
        self.updatedAt = updatedAt
    }
}

public final class RecoveryStore: @unchecked Sendable {
    // 多个标签和恢复中心可能使用不同的 store，读取与删除必须排在已提交的写入之后。
    private static let writes = DispatchQueue(label: "KuaidaoEditor.recovery", qos: .userInitiated)
    private let rootURL: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(rootURL: URL, fileManager: FileManager = .default) {
        self.rootURL = rootURL
        self.fileManager = fileManager
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder.dateDecodingStrategy = .iso8601
    }

    public func save(_ draft: RecoveryDraft) throws {
        try Self.writes.sync { try write(draft) }
    }

    public func enqueueSave(
        _ draft: RecoveryDraft,
        completion: @escaping @Sendable (Bool) -> Void
    ) -> DispatchWorkItem {
        let item = DispatchWorkItem { [self] in
            do {
                try write(draft)
                completion(true)
            } catch {
                completion(false)
            }
        }
        Self.writes.async(execute: item)
        return item
    }

    private func write(_ draft: RecoveryDraft) throws {
        try fileManager.createDirectory(
            at: rootURL,
            withIntermediateDirectories: true
        )
        let data = try encoder.encode(draft)
        try data.write(to: draftURL(for: draft.sourcePath), options: .atomic)
    }

    public func load(sourcePath: String) throws -> RecoveryDraft? {
        try Self.writes.sync {
            let url = draftURL(for: sourcePath)
            guard fileManager.fileExists(atPath: url.path) else { return nil }
            return try decoder.decode(RecoveryDraft.self, from: Data(contentsOf: url))
        }
    }

    public func remove(sourcePath: String) throws {
        try Self.writes.sync {
            let url = draftURL(for: sourcePath)
            guard fileManager.fileExists(atPath: url.path) else { return }
            try fileManager.removeItem(at: url)
        }
    }

    // 启动扫描与写作并行。只清理扫描时见过的那一版，后来的输入始终保留。
    public func enqueueRemovalIfUnchanged(_ draft: RecoveryDraft) {
        Self.writes.async { [self] in
            let url = draftURL(for: draft.sourcePath)
            guard let data = try? Data(contentsOf: url),
                  let current = try? decoder.decode(RecoveryDraft.self, from: data),
                  current == draft, current.text.utf8.elementsEqual(draft.text.utf8) else { return }
            try? fileManager.removeItem(at: url)
        }
    }

    public func loadAll() throws -> [RecoveryDraft] {
        Self.writes.sync {}
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard fileManager.fileExists(atPath: rootURL.path) else { return [] }
        return try fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension == "json" }
        .compactMap { try? decoder.decode(RecoveryDraft.self, from: Data(contentsOf: $0)) }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    private func draftURL(for sourcePath: String) -> URL {
        let digest = SHA256.hash(data: Data(sourcePath.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return rootURL.appendingPathComponent(digest).appendingPathExtension("json")
    }
}

