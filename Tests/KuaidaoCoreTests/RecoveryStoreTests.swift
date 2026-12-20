import Foundation
import Testing
@testable import KuaidaoCore

@Test("恢复草稿使用路径隔离并可移除")
func recoveryDraftLifecycle() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = RecoveryStore(rootURL: root)
    let draft = RecoveryDraft(
        sourcePath: "/tmp/中文稿.md",
        text: "尚未保存",
        revision: 7,
        updatedAt: Date(timeIntervalSince1970: 100)
    )

    try store.save(draft)
    #expect(try store.load(sourcePath: draft.sourcePath) == draft)
    #expect(try store.loadAll() == [draft])

    try store.remove(sourcePath: draft.sourcePath)
    #expect(try store.load(sourcePath: draft.sourcePath) == nil)
}

