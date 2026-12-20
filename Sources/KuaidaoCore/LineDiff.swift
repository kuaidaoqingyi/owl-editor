import Foundation

public enum LineDiffKind: Sendable, Equatable {
    case unchanged
    case removed
    case added
}

public struct LineDiffEntry: Sendable, Equatable {
    public var kind: LineDiffKind
    public var text: String
    public var oldLineNumber: Int?
    public var newLineNumber: Int?

    public init(
        kind: LineDiffKind,
        text: String,
        oldLineNumber: Int?,
        newLineNumber: Int?
    ) {
        self.kind = kind
        self.text = text
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
    }
}

public enum LineDiff {
    public static func compare(old oldText: String, new newText: String) -> [LineDiffEntry] {
        let oldLines = splitLines(oldText)
        let newLines = splitLines(newText)
        let difference = newLines.difference(from: oldLines)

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

        var result: [LineDiffEntry] = []
        var oldIndex = 0
        var newIndex = 0

        while oldIndex < oldLines.count || newIndex < newLines.count {
            if oldIndex < oldLines.count, removedOffsets.contains(oldIndex) {
                result.append(LineDiffEntry(
                    kind: .removed,
                    text: oldLines[oldIndex],
                    oldLineNumber: oldIndex + 1,
                    newLineNumber: nil
                ))
                oldIndex += 1
                continue
            }

            if newIndex < newLines.count, insertedOffsets.contains(newIndex) {
                result.append(LineDiffEntry(
                    kind: .added,
                    text: newLines[newIndex],
                    oldLineNumber: nil,
                    newLineNumber: newIndex + 1
                ))
                newIndex += 1
                continue
            }

            if oldIndex < oldLines.count, newIndex < newLines.count {
                result.append(LineDiffEntry(
                    kind: .unchanged,
                    text: newLines[newIndex],
                    oldLineNumber: oldIndex + 1,
                    newLineNumber: newIndex + 1
                ))
                oldIndex += 1
                newIndex += 1
                continue
            }

            if oldIndex < oldLines.count {
                result.append(LineDiffEntry(
                    kind: .removed,
                    text: oldLines[oldIndex],
                    oldLineNumber: oldIndex + 1,
                    newLineNumber: nil
                ))
                oldIndex += 1
            } else if newIndex < newLines.count {
                result.append(LineDiffEntry(
                    kind: .added,
                    text: newLines[newIndex],
                    oldLineNumber: nil,
                    newLineNumber: newIndex + 1
                ))
                newIndex += 1
            }
        }

        return result
    }

    private static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
}

