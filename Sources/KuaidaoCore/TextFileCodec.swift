import Foundation

public enum TextFileCodecError: Error, Equatable {
    case unsupportedEncoding
}

public enum LineEnding: String, Sendable, Equatable {
    case lf
    case crlf
    case cr
}

public struct TextFileFormat: Sendable, Equatable {
    public var hasUTF8BOM: Bool
    public var lineEnding: LineEnding
    public var hasFinalNewline: Bool
    public var originalLineEndings: [LineEnding]
    public var originalLines: [String]

    public init(
        hasUTF8BOM: Bool,
        lineEnding: LineEnding,
        hasFinalNewline: Bool,
        originalLineEndings: [LineEnding] = [],
        originalLines: [String] = []
    ) {
        self.hasUTF8BOM = hasUTF8BOM
        self.lineEnding = lineEnding
        self.hasFinalNewline = hasFinalNewline
        self.originalLineEndings = originalLineEndings
        self.originalLines = originalLines
    }
}

public struct DecodedTextFile: Sendable, Equatable {
    public var text: String
    public var format: TextFileFormat

    public init(text: String, format: TextFileFormat) {
        self.text = text
        self.format = format
    }
}

public enum TextFileCodec {
    private static let utf8BOM = Data([0xEF, 0xBB, 0xBF])
    private static let exactDifferenceProductLimit = 1_000_000

    public static func decode(_ data: Data) throws -> DecodedTextFile {
        let hasBOM = data.starts(with: utf8BOM)
        let body = hasBOM ? data.dropFirst(utf8BOM.count) : data[...]

        guard let sourceText = String(data: body, encoding: .utf8) else {
            throw TextFileCodecError.unsupportedEncoding
        }

        let parsed = parseLineEndings(in: sourceText)
        let lineEnding = predominantLineEnding(in: parsed.endings)
        let hasFinalNewline = body.last == 0x0A || body.last == 0x0D

        return DecodedTextFile(
            text: parsed.text,
            format: TextFileFormat(
                hasUTF8BOM: hasBOM,
                lineEnding: lineEnding,
                hasFinalNewline: hasFinalNewline,
                originalLineEndings: parsed.endings,
                originalLines: splitLines(parsed.text)
            )
        )
    }

    public static func encode(_ text: String, preserving format: TextFileFormat) -> Data {
        let parsed = parseLineEndings(in: text)
        let normalized = parsed.text
        let lineEndings = alignedLineEndings(
            for: splitLines(normalized),
            newlineCount: parsed.endings.count,
            preserving: format
        )
        var rendered = ""
        var endingIndex = 0
        for scalar in normalized.unicodeScalars {
            guard scalar.value == 0x0A else {
                rendered.unicodeScalars.append(scalar)
                continue
            }

            let ending = lineEndings[endingIndex]
            switch ending {
            case .lf:
                rendered.append("\n")
            case .crlf:
                rendered.append("\r\n")
            case .cr:
                rendered.append("\r")
            }
            endingIndex += 1
        }

        var data = Data()
        if format.hasUTF8BOM {
            data.append(utf8BOM)
        }
        data.append(rendered.data(using: .utf8) ?? Data())
        return data
    }

    private static func alignedLineEndings(
        for editedLines: [String],
        newlineCount: Int,
        preserving format: TextFileFormat
    ) -> [LineEnding] {
        var result = Array(repeating: format.lineEnding, count: newlineCount)
        guard newlineCount > 0 else { return result }

        guard !format.originalLines.isEmpty else {
            for index in 0..<min(newlineCount, format.originalLineEndings.count) {
                result[index] = format.originalLineEndings[index]
            }
            return result
        }

        let matches = alignedLineMatches(
            originalLines: format.originalLines,
            editedLines: editedLines
        )
        for match in matches {
            let originalIndex = match.original
            let editedIndex = match.edited
            if editedIndex < newlineCount,
               originalIndex < format.originalLineEndings.count {
                result[editedIndex] = format.originalLineEndings[originalIndex]
            }
        }

        var previousMatch = (original: -1, edited: -1)
        for nextMatch in matches + [(
            original: format.originalLines.count,
            edited: editedLines.count
        )] {
            let originalGapCount = nextMatch.original - previousMatch.original - 1
            let editedGapCount = nextMatch.edited - previousMatch.edited - 1
            let replacementCount = min(originalGapCount, editedGapCount)
            if replacementCount > 0, replacementCount <= 8 {
                for offset in 1...replacementCount {
                    let replacementOriginal = nextMatch.original - offset
                    let replacementEdited = nextMatch.edited - offset
                    if replacementEdited < newlineCount,
                       replacementOriginal < format.originalLineEndings.count {
                        result[replacementEdited] = format.originalLineEndings[replacementOriginal]
                    }
                }
            }
            previousMatch = nextMatch
        }
        return result
    }

    private static func alignedLineMatches(
        originalLines: [String],
        editedLines: [String]
    ) -> [(original: Int, edited: Int)] {
        var prefixCount = 0
        while prefixCount < originalLines.count,
              prefixCount < editedLines.count,
              originalLines[prefixCount] == editedLines[prefixCount] {
            prefixCount += 1
        }

        var suffixCount = 0
        while suffixCount < originalLines.count - prefixCount,
              suffixCount < editedLines.count - prefixCount,
              originalLines[originalLines.count - suffixCount - 1]
                == editedLines[editedLines.count - suffixCount - 1] {
            suffixCount += 1
        }

        var matches = (0..<prefixCount).map { (original: $0, edited: $0) }
        let originalMiddle = prefixCount..<(originalLines.count - suffixCount)
        let editedMiddle = prefixCount..<(editedLines.count - suffixCount)
        if !originalMiddle.isEmpty, !editedMiddle.isEmpty {
            let usesExactDifference = originalMiddle.count
                <= exactDifferenceProductLimit / max(1, editedMiddle.count)
            if usesExactDifference {
                matches.append(contentsOf: differenceMatches(
                    originalLines: Array(originalLines[originalMiddle]),
                    editedLines: Array(editedLines[editedMiddle]),
                    originalOffset: originalMiddle.lowerBound,
                    editedOffset: editedMiddle.lowerBound
                ))
            } else {
                matches.append(contentsOf: scalableMatches(
                    originalLines: originalLines,
                    editedLines: editedLines,
                    originalRange: originalMiddle,
                    editedRange: editedMiddle
                ))
            }
        }

        if suffixCount > 0 {
            for offset in stride(from: suffixCount, through: 1, by: -1) {
                matches.append((
                    original: originalLines.count - offset,
                    edited: editedLines.count - offset
                ))
            }
        }
        return matches
    }

    private static func scalableMatches(
        originalLines: [String],
        editedLines: [String],
        originalRange: Range<Int>,
        editedRange: Range<Int>
    ) -> [(original: Int, edited: Int)] {
        // A moved unique line can be a misleading patience anchor when the
        // surrounding document contains duplicates, so retain the largest
        // ordered match from all three near-linear strategies.
        let forward = greedyMatches(
            originalLines: originalLines,
            editedLines: editedLines,
            originalRange: originalRange,
            editedRange: editedRange
        )
        let backward = backwardGreedyMatches(
            originalLines: originalLines,
            editedLines: editedLines,
            originalRange: originalRange,
            editedRange: editedRange
        )
        let patience = patienceMatches(
            originalLines: originalLines,
            editedLines: editedLines,
            originalRange: originalRange,
            editedRange: editedRange
        )

        return [forward, backward, patience].dropFirst().reduce(forward) {
            betterMatches(
                $0,
                than: $1,
                originalOffset: originalRange.lowerBound,
                editedOffset: editedRange.lowerBound
            ) ? $0 : $1
        }
    }

    private static func patienceMatches(
        originalLines: [String],
        editedLines: [String],
        originalRange: Range<Int>,
        editedRange: Range<Int>
    ) -> [(original: Int, edited: Int)] {
        var originalPositions: [String: Int] = [:]
        var duplicateOriginalLines = Set<String>()
        for index in originalRange {
            let line = originalLines[index]
            if originalPositions.updateValue(index, forKey: line) != nil {
                duplicateOriginalLines.insert(line)
            }
        }

        var editedPositions: [String: Int] = [:]
        var duplicateEditedLines = Set<String>()
        for index in editedRange {
            let line = editedLines[index]
            if editedPositions.updateValue(index, forKey: line) != nil {
                duplicateEditedLines.insert(line)
            }
        }

        let candidates = editedRange.compactMap { editedIndex
            -> (original: Int, edited: Int)? in
            let line = editedLines[editedIndex]
            guard !duplicateOriginalLines.contains(line),
                  !duplicateEditedLines.contains(line),
                  let originalIndex = originalPositions[line] else {
                return nil
            }
            return (original: originalIndex, edited: editedIndex)
        }
        let anchors = longestIncreasingMatches(candidates)
        guard !anchors.isEmpty else { return [] }

        // Keep all exact sub-diffs under one shared cap instead of allowing
        // many individually-small gaps to add up to quadratic work.
        var remainingExactBudget = exactDifferenceProductLimit
        var matches: [(original: Int, edited: Int)] = []
        var originalStart = originalRange.lowerBound
        var editedStart = editedRange.lowerBound

        for anchor in anchors {
            let originalGap = originalStart..<anchor.original
            let editedGap = editedStart..<anchor.edited
            matches.append(contentsOf: gapMatches(
                originalLines: originalLines,
                editedLines: editedLines,
                originalRange: originalGap,
                editedRange: editedGap,
                remainingExactBudget: &remainingExactBudget
            ))
            matches.append(anchor)
            originalStart = anchor.original + 1
            editedStart = anchor.edited + 1
        }

        matches.append(contentsOf: gapMatches(
            originalLines: originalLines,
            editedLines: editedLines,
            originalRange: originalStart..<originalRange.upperBound,
            editedRange: editedStart..<editedRange.upperBound,
            remainingExactBudget: &remainingExactBudget
        ))
        return matches
    }

    private static func longestIncreasingMatches(
        _ candidates: [(original: Int, edited: Int)]
    ) -> [(original: Int, edited: Int)] {
        guard !candidates.isEmpty else { return [] }

        var tailOriginalIndices: [Int] = []
        var tailCandidateIndices: [Int] = []
        var predecessors = Array(repeating: -1, count: candidates.count)

        for candidateIndex in candidates.indices {
            let originalIndex = candidates[candidateIndex].original
            var lower = 0
            var upper = tailOriginalIndices.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if tailOriginalIndices[middle] < originalIndex {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }

            if lower > 0 {
                predecessors[candidateIndex] = tailCandidateIndices[lower - 1]
            }
            if lower == tailOriginalIndices.count {
                tailOriginalIndices.append(originalIndex)
                tailCandidateIndices.append(candidateIndex)
            } else {
                tailOriginalIndices[lower] = originalIndex
                tailCandidateIndices[lower] = candidateIndex
            }
        }

        var result: [(original: Int, edited: Int)] = []
        var candidateIndex = tailCandidateIndices.last ?? -1
        while candidateIndex >= 0 {
            result.append(candidates[candidateIndex])
            candidateIndex = predecessors[candidateIndex]
        }
        return result.reversed()
    }

    private static func gapMatches(
        originalLines: [String],
        editedLines: [String],
        originalRange: Range<Int>,
        editedRange: Range<Int>,
        remainingExactBudget: inout Int
    ) -> [(original: Int, edited: Int)] {
        guard !originalRange.isEmpty, !editedRange.isEmpty else { return [] }

        let canUseExactDifference = originalRange.count
            <= remainingExactBudget / max(1, editedRange.count)
        if canUseExactDifference {
            remainingExactBudget -= originalRange.count * editedRange.count
            return differenceMatches(
                originalLines: Array(originalLines[originalRange]),
                editedLines: Array(editedLines[editedRange]),
                originalOffset: originalRange.lowerBound,
                editedOffset: editedRange.lowerBound
            )
        }

        let forward = greedyMatches(
            originalLines: originalLines,
            editedLines: editedLines,
            originalRange: originalRange,
            editedRange: editedRange
        )
        let backward = backwardGreedyMatches(
            originalLines: originalLines,
            editedLines: editedLines,
            originalRange: originalRange,
            editedRange: editedRange
        )
        return betterMatches(
            forward,
            than: backward,
            originalOffset: originalRange.lowerBound,
            editedOffset: editedRange.lowerBound
        ) ? forward : backward
    }

    private static func differenceMatches(
        originalLines: [String],
        editedLines: [String],
        originalOffset: Int,
        editedOffset: Int
    ) -> [(original: Int, edited: Int)] {
        let difference = editedLines.difference(from: originalLines)
        var removedOffsets = Set<Int>()
        var insertedOffsets = Set<Int>()
        for change in difference {
            switch change {
            case let .remove(offset, _, _):
                removedOffsets.insert(offset)
            case let .insert(offset, _, _):
                insertedOffsets.insert(offset)
            }
        }

        var originalIndex = 0
        var editedIndex = 0
        var matches: [(original: Int, edited: Int)] = []
        while originalIndex < originalLines.count || editedIndex < editedLines.count {
            if originalIndex < originalLines.count,
               removedOffsets.contains(originalIndex) {
                originalIndex += 1
                continue
            }
            if editedIndex < editedLines.count,
               insertedOffsets.contains(editedIndex) {
                editedIndex += 1
                continue
            }
            guard originalIndex < originalLines.count,
                  editedIndex < editedLines.count else { break }
            matches.append((
                original: originalIndex + originalOffset,
                edited: editedIndex + editedOffset
            ))
            originalIndex += 1
            editedIndex += 1
        }
        return matches
    }

    private static func greedyMatches(
        originalLines: [String],
        editedLines: [String],
        originalRange: Range<Int>,
        editedRange: Range<Int>
    ) -> [(original: Int, edited: Int)] {
        var positionsByLine: [String: [Int]] = [:]
        for index in originalRange {
            positionsByLine[originalLines[index], default: []].append(index)
        }

        var positionCursors: [String: Int] = [:]
        var lastOriginalIndex = originalRange.lowerBound - 1
        var matches: [(original: Int, edited: Int)] = []
        for editedIndex in editedRange {
            let line = editedLines[editedIndex]
            guard let positions = positionsByLine[line] else { continue }
            var cursor = positionCursors[line, default: 0]
            while cursor < positions.count, positions[cursor] <= lastOriginalIndex {
                cursor += 1
            }
            positionCursors[line] = cursor
            guard cursor < positions.count else { continue }
            let originalIndex = positions[cursor]
            positionCursors[line] = cursor + 1
            lastOriginalIndex = originalIndex
            matches.append((original: originalIndex, edited: editedIndex))
        }
        return matches
    }

    private static func backwardGreedyMatches(
        originalLines: [String],
        editedLines: [String],
        originalRange: Range<Int>,
        editedRange: Range<Int>
    ) -> [(original: Int, edited: Int)] {
        var positionsByLine: [String: [Int]] = [:]
        for index in originalRange {
            positionsByLine[originalLines[index], default: []].append(index)
        }

        var positionCursors: [String: Int] = [:]
        var nextOriginalIndex = originalRange.upperBound
        var matches: [(original: Int, edited: Int)] = []
        for editedIndex in editedRange.reversed() {
            let line = editedLines[editedIndex]
            guard let positions = positionsByLine[line] else { continue }
            var cursor = positionCursors[line] ?? (positions.count - 1)
            while cursor >= 0, positions[cursor] >= nextOriginalIndex {
                cursor -= 1
            }
            positionCursors[line] = cursor
            guard cursor >= 0 else { continue }
            let originalIndex = positions[cursor]
            positionCursors[line] = cursor - 1
            nextOriginalIndex = originalIndex
            matches.append((original: originalIndex, edited: editedIndex))
        }
        return matches.reversed()
    }

    private static func betterMatches(
        _ lhs: [(original: Int, edited: Int)],
        than rhs: [(original: Int, edited: Int)],
        originalOffset: Int,
        editedOffset: Int
    ) -> Bool {
        guard lhs.count == rhs.count else { return lhs.count > rhs.count }
        return totalDisplacement(
            lhs,
            originalOffset: originalOffset,
            editedOffset: editedOffset
        ) <= totalDisplacement(
            rhs,
            originalOffset: originalOffset,
            editedOffset: editedOffset
        )
    }

    private static func totalDisplacement(
        _ matches: [(original: Int, edited: Int)],
        originalOffset: Int,
        editedOffset: Int
    ) -> Int64 {
        matches.reduce(into: Int64(0)) { result, match in
            let original = Int64(match.original - originalOffset)
            let edited = Int64(match.edited - editedOffset)
            result += abs(original - edited)
        }
    }

    private static func splitLines(_ normalizedText: String) -> [String] {
        normalizedText.components(separatedBy: "\n")
    }

    private static func parseLineEndings(
        in text: String
    ) -> (text: String, endings: [LineEnding]) {
        var normalized = ""
        var endings: [LineEnding] = []
        let scalars = text.unicodeScalars
        var index = scalars.startIndex

        while index < scalars.endIndex {
            let scalar = scalars[index]
            if scalar.value == 0x0D {
                let next = scalars.index(after: index)
                if next < scalars.endIndex, scalars[next].value == 0x0A {
                    endings.append(.crlf)
                    index = scalars.index(after: next)
                } else {
                    endings.append(.cr)
                    index = next
                }
                normalized.append("\n")
            } else if scalar.value == 0x0A {
                endings.append(.lf)
                normalized.append("\n")
                index = scalars.index(after: index)
            } else {
                normalized.unicodeScalars.append(scalar)
                index = scalars.index(after: index)
            }
        }

        return (normalized, endings)
    }

    private static func predominantLineEnding(in endings: [LineEnding]) -> LineEnding {
        guard let first = endings.first else { return .lf }
        let counts = Dictionary(grouping: endings, by: { $0 }).mapValues(\.count)
        return endings.reduce(first) { best, candidate in
            (counts[candidate] ?? 0) > (counts[best] ?? 0) ? candidate : best
        }
    }
}
