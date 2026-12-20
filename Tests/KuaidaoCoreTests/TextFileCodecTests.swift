import Foundation
import Testing
@testable import KuaidaoCore

@Test("UTF-8 LF 往返保持字节")
func utf8LFRoundTrip() throws {
    let original = Data("# 标题\n\n正文\n".utf8)
    let decoded = try TextFileCodec.decode(original)

    #expect(decoded.format == TextFileFormat(
        hasUTF8BOM: false,
        lineEnding: .lf,
        hasFinalNewline: true,
        originalLineEndings: [.lf, .lf, .lf],
        originalLines: ["# 标题", "", "正文", ""]
    ))
    #expect(TextFileCodec.encode(decoded.text, preserving: decoded.format) == original)
}

@Test("UTF-8 BOM 和 CRLF 往返保持字节")
func utf8BOMCRLFRoundTrip() throws {
    var original = Data([0xEF, 0xBB, 0xBF])
    original.append(Data("# 标题\r\n\r\n正文\r\n".utf8))
    let decoded = try TextFileCodec.decode(original)

    #expect(decoded.text == "# 标题\n\n正文\n")
    #expect(decoded.format == TextFileFormat(
        hasUTF8BOM: true,
        lineEnding: .crlf,
        hasFinalNewline: true,
        originalLineEndings: [.crlf, .crlf, .crlf],
        originalLines: ["# 标题", "", "正文", ""]
    ))
    #expect(TextFileCodec.encode(decoded.text, preserving: decoded.format) == original)
}

@Test("不自动接受非 UTF-8 文件")
func rejectsUnsupportedEncoding() {
    let invalidUTF8 = Data([0xFF, 0xFE, 0x00, 0x61])

    #expect(throws: TextFileCodecError.unsupportedEncoding) {
        try TextFileCodec.decode(invalidUTF8)
    }
}

@Test("混合换行时只改一个字不会重写其他行")
func mixedLineEndingsSurviveSingleCharacterEdit() throws {
    let original = Data("# 标题\r\n第一行\n第二行\r\n第三行\r".utf8)
    let decoded = try TextFileCodec.decode(original)

    #expect(decoded.text == "# 标题\n第一行\n第二行\n第三行\n")
    #expect(decoded.format.originalLineEndings == [.crlf, .lf, .crlf, .cr])

    let edited = decoded.text.replacingOccurrences(of: "第二", with: "第2")
    let encoded = TextFileCodec.encode(edited, preserving: decoded.format)
    #expect(encoded == Data("# 标题\r\n第一行\n第2行\r\n第三行\r".utf8))
}

@Test("修改非主导换行的原行也保留该 ending")
func editedLineKeepsItsAlignedNonPredominantEnding() throws {
    let decoded = try TextFileCodec.decode(Data("A\r\n罕见\rB\r\n".utf8))

    let encoded = TextFileCodec.encode(
        "A\n罕见已修改\nB\n",
        preserving: decoded.format
    )

    #expect(encoded == Data("A\r\n罕见已修改\rB\r\n".utf8))
}

@Test("用户可以明确增加或删除末尾换行")
func finalNewlineFollowsEditedText() throws {
    let withFinal = try TextFileCodec.decode(Data("正文\r\n".utf8))
    #expect(
        TextFileCodec.encode("正文", preserving: withFinal.format)
            == Data("正文".utf8)
    )

    let withoutFinal = try TextFileCodec.decode(Data("正文".utf8))
    #expect(
        TextFileCodec.encode("正文\n", preserving: withoutFinal.format)
            == Data("正文\n".utf8)
    )
}

@Test("混合换行在首中尾插入时跟随原行")
func mixedLineEndingsFollowUnchangedLinesAcrossInsertions() throws {
    let decoded = try TextFileCodec.decode(Data("A\r\nB\nC\r".utf8))

    let encoded = TextFileCodec.encode(
        "新首\nA\nB\n新中\nC\n新尾\n",
        preserving: decoded.format
    )

    #expect(encoded == Data("新首\r\nA\r\nB\n新中\r\nC\r新尾\r\n".utf8))
}

@Test("混合换行在首中尾删除时不会错位")
func mixedLineEndingsFollowUnchangedLinesAcrossDeletions() throws {
    let decoded = try TextFileCodec.decode(Data("删首\r\nA\n删中\rB\r\n删尾\n".utf8))

    let encoded = TextFileCodec.encode("A\nB\n", preserving: decoded.format)

    #expect(encoded == Data("A\nB\r\n".utf8))
}

@Test("重复行通过前后文对齐各自的换行")
func duplicateLinesKeepTheirAlignedEndings() throws {
    let original = Data("top\r\nrepeat\nA\rrepeat\r\nB\nrepeat\rbottom\r\n".utf8)
    let decoded = try TextFileCodec.decode(original)

    let encoded = TextFileCodec.encode(
        "top\nrepeat\ninserted\nA\nrepeat\nrepeat\nbottom\n",
        preserving: decoded.format
    )

    #expect(encoded == Data(
        "top\r\nrepeat\ninserted\r\nA\rrepeat\r\nrepeat\rbottom\r\n".utf8
    ))
}

@Test("增删末尾换行保持对齐行的 ending")
func mixedFinalNewlineChangesPreserveAlignedEnding() throws {
    let withoutFinal = try TextFileCodec.decode(Data("A\r\nB".utf8))
    #expect(
        TextFileCodec.encode("A\nB\n", preserving: withoutFinal.format)
            == Data("A\r\nB\r\n".utf8)
    )

    let withFinal = try TextFileCodec.decode(Data("A\rB\n".utf8))
    #expect(
        TextFileCodec.encode("A\nB", preserving: withFinal.format)
            == Data("A\rB".utf8)
    )
}

@Test("BOM 与纯 CR、LF、CRLF 在结构编辑后保持")
func uniformLineEndingsAndBOMSurviveStructuralEdits() throws {
    let cases: [(source: Data, edited: String, expected: Data)] = [
        (
            source: Data("A\rB\r".utf8),
            edited: "X\nA\nB\n",
            expected: Data("X\rA\rB\r".utf8)
        ),
        (
            source: Data("A\nB\n".utf8),
            edited: "X\nA\nB\n",
            expected: Data("X\nA\nB\n".utf8)
        ),
        (
            source: Data("A\r\nB\r\n".utf8),
            edited: "X\nA\nB\n",
            expected: Data("X\r\nA\r\nB\r\n".utf8)
        )
    ]

    for testCase in cases {
        let decoded = try TextFileCodec.decode(testCase.source)
        #expect(TextFileCodec.encode(testCase.edited, preserving: decoded.format) == testCase.expected)
    }

    var bomSource = Data([0xEF, 0xBB, 0xBF])
    bomSource.append(Data("A\r\nB\r\n".utf8))
    let decodedBOM = try TextFileCodec.decode(bomSource)
    var expectedBOM = Data([0xEF, 0xBB, 0xBF])
    expectedBOM.append(Data("X\r\nA\r\nB\r\n".utf8))
    #expect(
        TextFileCodec.encode("X\nA\nB\n", preserving: decodedBOM.format)
            == expectedBOM
    )
}

@Test("长文整段替换使用主导换行且不走二次方对齐")
func largeReplacementUsesPredominantLineEnding() throws {
    let lineCount = 10_000
    let original = (0..<lineCount).map { index in
        "old-\(index)" + (index % 3 == 2 ? "\n" : "\r\n")
    }.joined()
    let edited = (0..<lineCount).map { "new-\($0)\n" }.joined()
    let expected = (0..<lineCount).map { "new-\($0)\r\n" }.joined()
    let decoded = try TextFileCodec.decode(Data(original.utf8))

    let encoded = TextFileCodec.encode(edited, preserving: decoded.format)

    #expect(encoded == Data(expected.utf8))
}

@Test("长文末行移到开头仍保留最大有序未改行的 ending")
func largeMovePreservesMaximumOrderedUnchangedLineEndings() throws {
    let lineCount = 1_201
    let lines = (0..<lineCount).map { "line-\($0)" }
    let originalEndings: [LineEnding] = (0..<lineCount).map { index in
        switch index % 3 {
        case 0: .crlf
        case 1: .lf
        default: .cr
        }
    }
    let source = zip(lines, originalEndings).map { line, ending in
        switch ending {
        case .lf: line + "\n"
        case .crlf: line + "\r\n"
        case .cr: line + "\r"
        }
    }.joined()
    let decoded = try TextFileCodec.decode(Data(source.utf8))
    let editedLines = [lines.last!] + lines.dropLast()
    let edited = editedLines.joined(separator: "\n") + "\n"

    let encoded = TextFileCodec.encode(edited, preserving: decoded.format)
    let result = try TextFileCodec.decode(encoded)

    #expect(result.text == edited)
    for originalIndex in 0..<(lineCount - 1) {
        #expect(
            result.format.originalLineEndings[originalIndex + 1]
                == decoded.format.originalLineEndings[originalIndex]
        )
    }
}

@Test("长文重复行移动不被单个唯一行锚点锁死")
func largeDuplicateRunChoosesLargerBackwardAlignment() throws {
    let repeatedACount = 6_000
    let repeatedBCount = 6_000
    var source = ""
    for index in 0..<repeatedACount {
        source += "repeat-a"
        switch index % 3 {
        case 0: source += "\r\n"
        case 1: source += "\n"
        default: source += "\r"
        }
    }
    source += Array(repeating: "repeat-b\r\n", count: repeatedBCount).joined()
    let decoded = try TextFileCodec.decode(Data(source.utf8))
    let editedLines = ["repeat-b"]
        + Array(repeating: "repeat-a", count: repeatedACount)
        + Array(repeating: "repeat-b", count: repeatedBCount - 1)
    let edited = editedLines.joined(separator: "\n") + "\n"

    let encoded = TextFileCodec.encode(edited, preserving: decoded.format)
    let result = try TextFileCodec.decode(encoded)

    #expect(result.text == edited)
    for originalIndex in 0..<repeatedACount {
        #expect(
            result.format.originalLineEndings[originalIndex + 1]
                == decoded.format.originalLineEndings[originalIndex]
        )
    }
}
