import Foundation
import Testing
@testable import KuaidaoCore

private struct ExpectedSaveWriteFailure: Error {}

@Test("指纹未变时正常保存并返回新指纹")
func savesWhenFingerprintStillMatches() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeSaveCoordinatorTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("document.md")
    try Data("before".utf8).write(to: destinationURL)
    let expected = try DiskFingerprint.make(for: destinationURL)

    let result = SaveCoordinator().save(
        Data("after".utf8),
        to: destinationURL,
        expectedFingerprint: expected
    )

    #expect(try Data(contentsOf: destinationURL) == Data("after".utf8))
    #expect(result == .saved(try DiskFingerprint.make(for: destinationURL)))
}

@Test("保存前外部已修改时返回冲突")
func reportsConflictWhenFileWasAlreadyModified() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeSaveCoordinatorTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("document.md")
    try Data("opened version".utf8).write(to: destinationURL)
    let expected = try DiskFingerprint.make(for: destinationURL)
    let external = Data("external version".utf8)
    try external.write(to: destinationURL)
    let externalFingerprint = try DiskFingerprint.make(for: destinationURL)

    let result = SaveCoordinator().save(
        Data("editor version".utf8),
        to: destinationURL,
        expectedFingerprint: expected
    )

    #expect(result == .conflict(externalFingerprint))
    #expect(try Data(contentsOf: destinationURL) == external)
}

@Test("保存前外部已删除时返回文件缺失")
func reportsMissingWhenFileWasDeleted() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeSaveCoordinatorTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("document.md")
    try Data("opened version".utf8).write(to: destinationURL)
    let expected = try DiskFingerprint.make(for: destinationURL)
    try fileManager.removeItem(at: destinationURL)

    let result = SaveCoordinator().save(
        Data("editor version".utf8),
        to: destinationURL,
        expectedFingerprint: expected
    )

    #expect(result == .missing)
    #expect(!fileManager.fileExists(atPath: destinationURL.path))
}

@Test("临时写入期间发生外部修改时二次校验拦截覆盖")
func reportsConflictForChangeDuringTemporaryWrite() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeSaveCoordinatorTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("document.md")
    try Data("opened version".utf8).write(to: destinationURL)
    let expected = try DiskFingerprint.make(for: destinationURL)
    let external = Data("late external version".utf8)
    let coordinator = SaveCoordinator(fileManager: fileManager) { data, temporaryURL in
        try data.write(to: temporaryURL, options: .withoutOverwriting)
        try external.write(to: destinationURL)
    }

    let result = coordinator.save(
        Data("editor version".utf8),
        to: destinationURL,
        expectedFingerprint: expected
    )

    #expect(result == .conflict(try DiskFingerprint.make(for: destinationURL)))
    #expect(try Data(contentsOf: destinationURL) == external)
}

@Test("最终校验后提交前外部写入不会被覆盖")
func reportsConflictForChangeAfterFinalValidationBeforeCommit() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeSaveCoordinatorTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("document.md")
    try Data("opened version".utf8).write(to: destinationURL)
    let expected = try DiskFingerprint.make(for: destinationURL)
    let external = Data("external C".utf8)
    let mine = Data("editor version".utf8)
    let coordinator = SaveCoordinator(
        fileManager: fileManager,
        afterFinalValidationBeforeCommit: { url, _ in
            try external.write(to: url)
        }
    )

    let result = coordinator.save(
        mine,
        to: destinationURL,
        expectedFingerprint: expected
    )

    let externalFingerprint = try DiskFingerprint.make(for: destinationURL)
    #expect(result == .conflict(externalFingerprint))
    #expect(try Data(contentsOf: destinationURL) == external)
    #expect(try fileManager.contentsOfDirectory(atPath: directoryURL.path) == ["document.md"])
}

@Test("原子交换后外部再次写入不会被误报为保存成功")
func reportsConflictForChangeAfterCommitBeforeVerification() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeSaveCoordinatorTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("document.md")
    try Data("opened version".utf8).write(to: destinationURL)
    let expected = try DiskFingerprint.make(for: destinationURL)
    let external = Data("external after exchange".utf8)
    let mine = Data("editor version".utf8)
    let coordinator = SaveCoordinator(
        fileManager: fileManager,
        afterFinalValidationBeforeCommit: { _, _ in },
        afterCommitBeforeVerification: { url in
            try external.write(to: url, options: .atomic)
        }
    )

    let result = coordinator.save(
        mine,
        to: destinationURL,
        expectedFingerprint: expected
    )

    let externalFingerprint = try DiskFingerprint.make(for: destinationURL)
    #expect(result == .conflict(externalFingerprint))
    #expect(try Data(contentsOf: destinationURL) == external)
    #expect(try fileManager.contentsOfDirectory(atPath: directoryURL.path) == ["document.md"])
}

@Test("新建提交后外部再次写入不会被误报为保存成功")
func reportsConflictForChangeAfterCreateCommitBeforeVerification() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeSaveCoordinatorTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("new.md")
    let external = Data("external after create".utf8)
    let coordinator = SaveCoordinator(
        fileManager: fileManager,
        afterFinalValidationBeforeCommit: { _, _ in },
        afterCommitBeforeVerification: { url in
            try external.write(to: url, options: .atomic)
        }
    )

    let result = coordinator.save(
        Data("editor version".utf8),
        to: destinationURL,
        expectedFingerprint: nil
    )

    let externalFingerprint = try DiskFingerprint.make(for: destinationURL)
    #expect(result == .conflict(externalFingerprint))
    #expect(try Data(contentsOf: destinationURL) == external)
}

@Test("新建提交窗口中外部创建的文件不会被覆盖")
func reportsConflictWhenDestinationAppearsImmediatelyBeforeCreateCommit() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeSaveCoordinatorTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("new.md")
    let external = Data("external C".utf8)
    let coordinator = SaveCoordinator(
        fileManager: fileManager,
        afterFinalValidationBeforeCommit: { url, _ in
            try external.write(to: url)
        }
    )

    let result = coordinator.save(
        Data("editor version".utf8),
        to: destinationURL,
        expectedFingerprint: nil
    )

    let externalFingerprint = try DiskFingerprint.make(for: destinationURL)
    #expect(result == .conflict(externalFingerprint))
    #expect(try Data(contentsOf: destinationURL) == external)
    #expect(try fileManager.contentsOfDirectory(atPath: directoryURL.path) == ["new.md"])
}

@Test("写入失败时返回失败且原文件不变")
func reportsFailureWithoutChangingOriginal() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeSaveCoordinatorTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("document.md")
    let original = Data("original content".utf8)
    try original.write(to: destinationURL)
    let expected = try DiskFingerprint.make(for: destinationURL)
    let coordinator = SaveCoordinator(fileManager: fileManager) { _, temporaryURL in
        try Data("partial".utf8).write(to: temporaryURL)
        throw ExpectedSaveWriteFailure()
    }

    let result = coordinator.save(
        Data("replacement".utf8),
        to: destinationURL,
        expectedFingerprint: expected
    )

    #expect(result.isFailure)
    #expect(try Data(contentsOf: destinationURL) == original)
}

@Test("无预期指纹时只允许新建文件")
func nilFingerprintOnlyCreatesNewFile() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeSaveCoordinatorTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("new.md")
    let coordinator = SaveCoordinator()
    let created = coordinator.save(
        Data("first".utf8),
        to: destinationURL,
        expectedFingerprint: nil
    )
    let createdFingerprint = try DiskFingerprint.make(for: destinationURL)
    let rejected = coordinator.save(
        Data("second".utf8),
        to: destinationURL,
        expectedFingerprint: nil
    )

    #expect(created == .saved(createdFingerprint))
    #expect(rejected == .conflict(createdFingerprint))
    #expect(try Data(contentsOf: destinationURL) == Data("first".utf8))
}

private extension SaveResult {
    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}

private func makeSaveCoordinatorTestDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("KuaidaoSaveCoordinatorTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}
