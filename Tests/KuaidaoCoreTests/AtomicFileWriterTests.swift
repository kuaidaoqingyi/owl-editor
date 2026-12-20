import Foundation
import Testing
@testable import KuaidaoCore

private struct ExpectedTemporaryWriteFailure: Error, Equatable {}

@Test("原子替换使用目标文件同目录的临时文件")
func atomicReplacementUsesSameDirectory() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeAtomicWriterTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("document.md")
    try Data("before".utf8).write(to: destinationURL)
    var observedTemporaryURL: URL?
    let writer = AtomicFileWriter(fileManager: fileManager) { data, temporaryURL in
        observedTemporaryURL = temporaryURL
        try data.write(to: temporaryURL, options: .withoutOverwriting)
    }

    try writer.write(
        Data("after".utf8),
        to: destinationURL,
        mode: .replaceExisting
    )

    #expect(try Data(contentsOf: destinationURL) == Data("after".utf8))
    #expect(observedTemporaryURL?.deletingLastPathComponent() == directoryURL)
    #expect(observedTemporaryURL.map { !fileManager.fileExists(atPath: $0.path) } == true)
}

@Test("临时写入失败不会截断原文件")
func temporaryWriteFailureLeavesOriginalUntouched() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeAtomicWriterTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("document.md")
    let original = Data("original content".utf8)
    try original.write(to: destinationURL)
    var temporaryURL: URL?
    let writer = AtomicFileWriter(fileManager: fileManager) { _, url in
        temporaryURL = url
        try Data("partial".utf8).write(to: url)
        throw ExpectedTemporaryWriteFailure()
    }

    #expect(throws: ExpectedTemporaryWriteFailure()) {
        try writer.write(
            Data("replacement".utf8),
            to: destinationURL,
            mode: .replaceExisting
        )
    }

    #expect(try Data(contentsOf: destinationURL) == original)
    #expect(temporaryURL.map { !fileManager.fileExists(atPath: $0.path) } == true)
}

@Test("最终校验后的外部写入会被发现并原子恢复")
func restoresExternalWriteThatLandsImmediatelyBeforeCommit() throws {
    let fileManager = FileManager.default
    let directoryURL = try makeAtomicWriterTestDirectory()
    defer { try? fileManager.removeItem(at: directoryURL) }

    let destinationURL = directoryURL.appendingPathComponent("document.md")
    try Data("opened version".utf8).write(to: destinationURL)
    let external = Data("external C".utf8)
    let mine = Data("editor version".utf8)
    var finalValidationCompleted = false
    var interpositionRan = false
    let writer = AtomicFileWriter(
        fileManager: fileManager,
        afterFinalValidationBeforeCommit: { url, _ in
            #expect(finalValidationCompleted)
            interpositionRan = true
            try external.write(to: url)
        }
    )

    var detectedLateChange = false
    do {
        try writer.write(
            mine,
            to: destinationURL,
            mode: .replaceExisting,
            validateBeforeCommit: {
                finalValidationCompleted = true
            }
        )
    } catch {
        detectedLateChange = true
    }

    #expect(interpositionRan)
    #expect(detectedLateChange)
    #expect(try Data(contentsOf: destinationURL) == external)
    #expect(try fileManager.contentsOfDirectory(atPath: directoryURL.path) == ["document.md"])
}

private func makeAtomicWriterTestDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("KuaidaoAtomicWriterTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}
