import Foundation

public struct TextRange: Sendable, Equatable {
    public var lowerBound: Int
    public var upperBound: Int

    public init(lowerBound: Int, upperBound: Int) {
        self.lowerBound = lowerBound
        self.upperBound = upperBound
    }
}

public struct EditProposal: Sendable, Equatable {
    public var expectedRevision: UInt64
    public var range: TextRange
    public var replacement: String

    public init(expectedRevision: UInt64, range: TextRange, replacement: String) {
        self.expectedRevision = expectedRevision
        self.range = range
        self.replacement = replacement
    }
}

public enum EditProposalError: Error, Equatable {
    case staleRevision(expected: UInt64, actual: UInt64)
    case invalidRange
}

public struct RevisionedText: Sendable, Equatable {
    public private(set) var text: String
    public private(set) var revision: UInt64

    public init(text: String, revision: UInt64 = 0) {
        self.text = text
        self.revision = revision
    }

    @discardableResult
    public mutating func replaceAll(with newText: String) -> Bool {
        // 先比长度，常规增删无需扫描全文。相同长度也要按编辑器的 UTF-16 偏移比对。
        guard newText.utf16.count != text.utf16.count || !newText.utf16.elementsEqual(text.utf16) else {
            return false
        }
        text = newText
        revision &+= 1
        return true
    }

    public mutating func apply(_ proposal: EditProposal) throws {
        guard proposal.expectedRevision == revision else {
            throw EditProposalError.staleRevision(
                expected: proposal.expectedRevision,
                actual: revision
            )
        }

        let utf16 = text.utf16
        guard
            proposal.range.lowerBound >= 0,
            proposal.range.upperBound >= proposal.range.lowerBound,
            proposal.range.upperBound <= utf16.count,
            let lowerUTF16 = utf16.index(
                utf16.startIndex,
                offsetBy: proposal.range.lowerBound,
                limitedBy: utf16.endIndex
            ),
            let upperUTF16 = utf16.index(
                utf16.startIndex,
                offsetBy: proposal.range.upperBound,
                limitedBy: utf16.endIndex
            ),
            let lower = String.Index(lowerUTF16, within: text),
            let upper = String.Index(upperUTF16, within: text)
        else {
            throw EditProposalError.invalidRange
        }

        text.replaceSubrange(lower..<upper, with: proposal.replacement)
        revision &+= 1
    }
}

