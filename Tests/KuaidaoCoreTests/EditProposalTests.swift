import Testing
@testable import KuaidaoCore

@Test("替换正文跳过相同内容，保留等长改字和不同 UTF-16 编码")
func replacementTracksExactEdits() {
    var document = RevisionedText(text: "甲é")
    let unchanged = document.replaceAll(with: "甲é")
    let edited = document.replaceAll(with: "乙é")
    let decomposed = document.replaceAll(with: "乙e\u{301}")
    #expect(!unchanged && edited && decomposed)
    #expect(document.text.utf16.count == 3 && document.revision == 2)
}

@Test("修改只应用到指定 UTF-16 范围")
func appliesProposalToExactRange() throws {
    var document = RevisionedText(text: "你好 Markdown")
    let proposal = EditProposal(
        expectedRevision: 0,
        range: TextRange(lowerBound: 3, upperBound: 11),
        replacement: "快刀"
    )

    try document.apply(proposal)

    #expect(document.text == "你好 快刀")
    #expect(document.revision == 1)
}

@Test("过期 revision 不得覆盖新文本")
func rejectsStaleProposal() throws {
    var document = RevisionedText(text: "初稿")
    document.replaceAll(with: "新稿")

    let proposal = EditProposal(
        expectedRevision: 0,
        range: TextRange(lowerBound: 0, upperBound: 2),
        replacement: "AI 稿"
    )

    #expect(throws: EditProposalError.staleRevision(expected: 0, actual: 1)) {
        try document.apply(proposal)
    }
    #expect(document.text == "新稿")
}

@Test("不允许在 emoji 的 UTF-16 代理对中间切分")
func rejectsRangeInsideSurrogatePair() {
    var document = RevisionedText(text: "A🚀B")
    let proposal = EditProposal(
        expectedRevision: 0,
        range: TextRange(lowerBound: 2, upperBound: 3),
        replacement: "X"
    )

    #expect(throws: EditProposalError.invalidRange) {
        try document.apply(proposal)
    }
}

