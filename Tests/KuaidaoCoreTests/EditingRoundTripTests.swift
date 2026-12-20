import Foundation
import Testing
@testable import KuaidaoCore

@Test("端到端单字编辑只改变目标 UTF-8 字节")
func singleCharacterEditPreservesAllOtherBytes() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let url = directory.appendingPathComponent("稿件.md")
    var original = Data([0xEF, 0xBB, 0xBF])
    original.append(Data("# 标题\r\n\r\n第一行\r\n第二行 **重点**\r\n".utf8))
    try original.write(to: url)

    let decoded = try TextFileCodec.decode(original)
    var buffer = RevisionedText(text: decoded.text)
    let source = decoded.text as NSString
    let target = source.range(of: "二")
    try buffer.apply(EditProposal(
        expectedRevision: buffer.revision,
        range: TextRange(
            lowerBound: target.location,
            upperBound: NSMaxRange(target)
        ),
        replacement: "2"
    ))

    let coordinator = SaveCoordinator()
    let fingerprint = try DiskFingerprint.make(for: url)
    let encoded = TextFileCodec.encode(buffer.text, preserving: decoded.format)
    guard case .saved = coordinator.save(
        encoded,
        to: url,
        expectedFingerprint: fingerprint
    ) else {
        Issue.record("保存未成功")
        return
    }

    var expected = Data([0xEF, 0xBB, 0xBF])
    expected.append(Data("# 标题\r\n\r\n第一行\r\n第2行 **重点**\r\n".utf8))
    #expect(try Data(contentsOf: url) == expected)
}
