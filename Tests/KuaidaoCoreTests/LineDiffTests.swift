import Testing
@testable import KuaidaoCore

@Test("行级差异区分新增、删除和未变")
func lineDiffReportsChanges() {
    let result = LineDiff.compare(
        old: "标题\n旧正文\n保留",
        new: "标题\n新正文\n保留\n新尾注"
    )

    #expect(result == [
        LineDiffEntry(
            kind: .unchanged,
            text: "标题",
            oldLineNumber: 1,
            newLineNumber: 1
        ),
        LineDiffEntry(
            kind: .removed,
            text: "旧正文",
            oldLineNumber: 2,
            newLineNumber: nil
        ),
        LineDiffEntry(
            kind: .added,
            text: "新正文",
            oldLineNumber: nil,
            newLineNumber: 2
        ),
        LineDiffEntry(
            kind: .unchanged,
            text: "保留",
            oldLineNumber: 3,
            newLineNumber: 3
        ),
        LineDiffEntry(
            kind: .added,
            text: "新尾注",
            oldLineNumber: nil,
            newLineNumber: 4
        )
    ])
}

@Test("空文档与末尾空行可比较")
func lineDiffHandlesEmptyDocuments() {
    #expect(LineDiff.compare(old: "", new: "").isEmpty)
    #expect(LineDiff.compare(old: "", new: "\n") == [
        LineDiffEntry(kind: .added, text: "", oldLineNumber: nil, newLineNumber: 1),
        LineDiffEntry(kind: .added, text: "", oldLineNumber: nil, newLineNumber: 2)
    ])
}

@Test("重复行不会造成越界或丢行")
func lineDiffHandlesDuplicateLines() {
    let result = LineDiff.compare(
        old: "A\nA\nB",
        new: "A\nB\nA"
    )

    #expect(result.filter { $0.kind == .unchanged }.count == 2)
    #expect(result.filter { $0.kind == .removed }.count == 1)
    #expect(result.filter { $0.kind == .added }.count == 1)
}

