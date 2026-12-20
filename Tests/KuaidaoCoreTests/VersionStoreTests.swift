import CryptoKit
import Foundation
import Testing
@testable import KuaidaoCore

@Test("版本按时间倒序返回")
func versionsAreNewestFirst() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VersionStore(rootURL: root)
    let path = "/tmp/draft.md"

    _ = try store.create(
        sourcePath: path,
        text: "v1",
        revision: 1,
        reason: .periodic,
        now: Date(timeIntervalSince1970: 10)
    )
    _ = try store.create(
        sourcePath: path,
        text: "v2",
        revision: 2,
        reason: .manual,
        now: Date(timeIntervalSince1970: 20)
    )

    #expect(try store.versions(sourcePath: path).map(\.text) == ["v2", "v1"])
}

@Test("版本根据数量与日期裁剪")
func prunesOldVersions() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VersionStore(rootURL: root)
    let path = "/tmp/draft.md"

    for index in 0..<4 {
        _ = try store.create(
            sourcePath: path,
            text: "v\(index)",
            revision: UInt64(index),
            reason: .periodic,
            now: Date(timeIntervalSince1970: TimeInterval(index * 10))
        )
    }

    #expect(try store.prune(
        sourcePath: path,
        keepingMostRecent: 2,
        newerThan: Date(timeIntervalSince1970: 15)
    ) == 2)
    #expect(try store.versions(sourcePath: path).map(\.text) == ["v3", "v2"])
}

@Test("重命名时合并新旧历史并保留原 UUID")
func relocatesAndMergesVersions() throws {
    let root = try makeVersionStoreRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VersionStore(rootURL: root)
    let oldPath = "/tmp/项目/旧名.md"
    let newPath = "/tmp/项目/新名.md"

    let oldFirst = try store.create(
        sourcePath: oldPath,
        text: "old-1",
        revision: 1,
        reason: .periodic,
        now: Date(timeIntervalSince1970: 10)
    )
    let oldSecond = try store.create(
        sourcePath: oldPath,
        text: "old-2",
        revision: 2,
        reason: .beforeMove,
        now: Date(timeIntervalSince1970: 20)
    )
    let existing = try store.create(
        sourcePath: newPath,
        text: "already-there",
        revision: 3,
        reason: .manual,
        now: Date(timeIntervalSince1970: 30)
    )

    #expect(try store.relocate(sourcePath: oldPath, to: newPath) == 2)

    let merged = try store.versions(sourcePath: newPath)
    #expect(try store.versions(sourcePath: oldPath).isEmpty)
    #expect(Set(merged.map(\.id)) == Set([oldFirst.id, oldSecond.id, existing.id]))
    #expect(merged.allSatisfy { $0.sourcePath == newPath })
    #expect(merged.map(\.text) == ["already-there", "old-2", "old-1"])
}

@Test("目标已有相同 UUID 时不覆盖且保留两条历史")
func relocationDoesNotOverwriteUUIDCollision() throws {
    let root = try makeVersionStoreRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VersionStore(rootURL: root)
    let oldPath = "/tmp/项目/旧名.md"
    let newPath = "/tmp/项目/新名.md"
    let incoming = try store.create(
        sourcePath: oldPath,
        text: "incoming",
        revision: 7,
        reason: .beforeMove,
        now: Date(timeIntervalSince1970: 40)
    )
    let destinationRecord = DocumentVersion(
        id: incoming.id,
        sourcePath: newPath,
        createdAt: Date(timeIntervalSince1970: 50),
        reason: .manual,
        text: "destination",
        revision: 8
    )
    try writeRawVersion(destinationRecord, rootURL: root)

    #expect(try store.relocate(sourcePath: oldPath, to: newPath) == 1)

    let merged = try store.versions(sourcePath: newPath)
    #expect(merged.count == 2)
    #expect(merged.contains { $0.id == incoming.id && $0.text == "destination" })
    #expect(merged.contains { $0.id != incoming.id && $0.text == "incoming" })
}

@Test("预备迁移在 UUID 冲突后可重试且不重复副本")
func preparationRetryAfterUUIDCollisionIsIdempotent() throws {
    let root = try makeVersionStoreRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VersionStore(rootURL: root)
    let oldPath = "/tmp/项目/旧名.md"
    let newPath = "/tmp/项目/新名.md"
    let incoming = try store.create(
        sourcePath: oldPath,
        text: "incoming",
        revision: 7,
        reason: .beforeMove,
        now: Date(timeIntervalSince1970: 40)
    )
    try writeRawVersion(
        DocumentVersion(
            id: incoming.id,
            sourcePath: newPath,
            createdAt: Date(timeIntervalSince1970: 50),
            reason: .manual,
            text: "destination",
            revision: 8
        ),
        rootURL: root
    )

    _ = try store.prepareRelocation(sourcePath: oldPath, to: newPath, scope: .file)
    let afterFirstPrepare = try store.versions(sourcePath: newPath)
    let retryPlan = try store.prepareRelocation(sourcePath: oldPath, to: newPath, scope: .file)
    let afterRetry = try store.versions(sourcePath: newPath)

    #expect(afterFirstPrepare.count == 2)
    #expect(Set(afterRetry.map(\.id)) == Set(afterFirstPrepare.map(\.id)))
    #expect(try store.completeRelocation(retryPlan) == 1)
    #expect(try store.versions(sourcePath: oldPath).isEmpty)
}

@Test("相同正文但不同 UUID 的版本迁移后都保留")
func relocationPreservesDistinctIdentitiesWithSamePayload() throws {
    let root = try makeVersionStoreRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VersionStore(rootURL: root)
    let oldPath = "/tmp/项目/旧名.md"
    let newPath = "/tmp/项目/新名.md"
    let timestamp = Date(timeIntervalSince1970: 60)
    let incoming = try store.create(
        sourcePath: oldPath,
        text: "same",
        revision: 4,
        reason: .manual,
        now: timestamp
    )
    let existing = try store.create(
        sourcePath: newPath,
        text: "same",
        revision: 4,
        reason: .manual,
        now: timestamp
    )

    #expect(try store.relocate(sourcePath: oldPath, to: newPath) == 1)

    let identities = Set(try store.versions(sourcePath: newPath).map(\.id))
    #expect(identities == Set([incoming.id, existing.id]))
}

@Test("目录移动会迁移所有子稿件历史但不误伤同前缀路径")
func relocatesDirectoryHistoryByPathBoundary() throws {
    let root = try makeVersionStoreRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VersionStore(rootURL: root)
    let oldDirectory = "/tmp/项目/草稿"
    let newDirectory = "/tmp/项目/已发布/草稿"
    let first = try store.create(
        sourcePath: oldDirectory + "/甲.md",
        text: "A",
        revision: 1,
        reason: .periodic,
        now: Date(timeIntervalSince1970: 10)
    )
    let second = try store.create(
        sourcePath: oldDirectory + "/子目录/乙.md",
        text: "B",
        revision: 2,
        reason: .manual,
        now: Date(timeIntervalSince1970: 20)
    )
    let siblingPath = "/tmp/项目/草稿-备份/丙.md"
    let sibling = try store.create(
        sourcePath: siblingPath,
        text: "C",
        revision: 3,
        reason: .manual,
        now: Date(timeIntervalSince1970: 30)
    )

    #expect(try store.relocate(
        sourcePath: oldDirectory,
        to: newDirectory,
        scope: .directory
    ) == 2)

    let movedFirst = try store.versions(sourcePath: newDirectory + "/甲.md")
    let movedSecond = try store.versions(sourcePath: newDirectory + "/子目录/乙.md")
    #expect(movedFirst.map(\.id) == [first.id])
    #expect(movedSecond.map(\.id) == [second.id])
    #expect(try store.versions(sourcePath: oldDirectory + "/甲.md").isEmpty)
    #expect(try store.versions(sourcePath: oldDirectory + "/子目录/乙.md").isEmpty)
    #expect(try store.versions(sourcePath: siblingPath).map(\.id) == [sibling.id])
}

@Test("预备迁移先在新旧两边保留完整历史并在完成后清理旧记录")
func preparesThenCompletesRelocation() throws {
    let root = try makeVersionStoreRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VersionStore(rootURL: root)
    let oldPath = "/tmp/项目/旧名.md"
    let newPath = "/tmp/项目/新名.md"
    let first = try store.create(
        sourcePath: oldPath,
        text: "one",
        revision: 1,
        reason: .periodic,
        now: Date(timeIntervalSince1970: 10)
    )
    let second = try store.create(
        sourcePath: oldPath,
        text: "two",
        revision: 2,
        reason: .beforeMove,
        now: Date(timeIntervalSince1970: 20)
    )

    let plan = try store.prepareRelocation(
        sourcePath: oldPath,
        to: newPath,
        scope: .file
    )

    #expect(plan.versionCount == 2)
    #expect(Set(try store.versions(sourcePath: oldPath).map(\.id)) == Set([first.id, second.id]))
    #expect(Set(try store.versions(sourcePath: newPath).map(\.id)) == Set([first.id, second.id]))

    #expect(try store.completeRelocation(plan) == 2)
    #expect(try store.versions(sourcePath: oldPath).isEmpty)
    #expect(Set(try store.versions(sourcePath: newPath).map(\.id)) == Set([first.id, second.id]))
}

@Test("完成迁移前若目标副本丢失则保留旧历史")
func completionKeepsSourceWhenPreparedDestinationDisappears() throws {
    let root = try makeVersionStoreRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VersionStore(rootURL: root)
    let oldPath = "/tmp/项目/旧名.md"
    let newPath = "/tmp/项目/新名.md"
    let incoming = try store.create(
        sourcePath: oldPath,
        text: "safe",
        revision: 1,
        reason: .beforeMove
    )
    let plan = try store.prepareRelocation(
        sourcePath: oldPath,
        to: newPath,
        scope: .file
    )
    try FileManager.default.removeItem(
        at: rawVersionURL(id: incoming.id, sourcePath: newPath, rootURL: root)
    )

    #expect(throws: VersionRelocationError.preparedDestinationUnavailable) {
        try store.completeRelocation(plan)
    }
    #expect(try store.versions(sourcePath: oldPath).map(\.id) == [incoming.id])
}

@Test("取消迁移只删除本次新建副本而不伤及目标既有历史")
func cancellationPreservesExistingDestinationHistory() throws {
    let root = try makeVersionStoreRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VersionStore(rootURL: root)
    let oldPath = "/tmp/项目/旧名.md"
    let newPath = "/tmp/项目/新名.md"
    let incoming = try store.create(
        sourcePath: oldPath,
        text: "incoming",
        revision: 1,
        reason: .beforeMove,
        now: Date(timeIntervalSince1970: 10)
    )
    let existing = try store.create(
        sourcePath: newPath,
        text: "existing",
        revision: 2,
        reason: .manual,
        now: Date(timeIntervalSince1970: 20)
    )

    let plan = try store.prepareRelocation(
        sourcePath: oldPath,
        to: newPath,
        scope: .file
    )
    #expect(Set(try store.versions(sourcePath: newPath).map(\.id)) == Set([incoming.id, existing.id]))

    try store.cancelRelocation(plan)

    #expect(try store.versions(sourcePath: oldPath).map(\.id) == [incoming.id])
    #expect(try store.versions(sourcePath: newPath).map(\.id) == [existing.id])
}

@Test("单文件迁移不扫描版本库根目录")
func fileRelocationDoesNotScanUnrelatedDirectories() throws {
    let root = try makeVersionStoreRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let fileManager = RootScanRejectingFileManager(rejectedURL: root)
    let store = VersionStore(rootURL: root, fileManager: fileManager)
    let oldPath = "/tmp/项目/旧名.md"
    let newPath = "/tmp/项目/新名.md"
    let incoming = try store.create(
        sourcePath: oldPath,
        text: "incoming",
        revision: 1,
        reason: .beforeMove
    )

    let plan = try store.prepareRelocation(
        sourcePath: oldPath,
        to: newPath,
        scope: .file
    )

    #expect(plan.versionCount == 1)
    #expect(try store.versions(sourcePath: newPath).map(\.id) == [incoming.id])
}

private func makeVersionStoreRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("KuaidaoVersionStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

private func writeRawVersion(_ version: DocumentVersion, rootURL: URL) throws {
    let destination = rawVersionURL(
        id: version.id,
        sourcePath: version.sourcePath,
        rootURL: rootURL
    )
    let directory = destination.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(version).write(
        to: destination,
        options: .atomic
    )
}

private func rawVersionURL(id: UUID, sourcePath: String, rootURL: URL) -> URL {
    let digest = SHA256.hash(data: Data(sourcePath.utf8))
        .map { String(format: "%02x", $0) }
        .joined()
    return rootURL
        .appendingPathComponent(digest, isDirectory: true)
        .appendingPathComponent(id.uuidString)
        .appendingPathExtension("json")
}

private final class RootScanRejectingFileManager: FileManager, @unchecked Sendable {
    private let rejectedURL: URL

    init(rejectedURL: URL) {
        self.rejectedURL = rejectedURL.standardizedFileURL
        super.init()
    }

    override func contentsOfDirectory(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions = []
    ) throws -> [URL] {
        guard url.standardizedFileURL != rejectedURL else {
            throw CocoaError(.fileReadNoPermission)
        }
        return try super.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: mask
        )
    }
}
