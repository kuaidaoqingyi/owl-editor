import Foundation

public enum MarkdownSyntaxType: Sendable, Equatable {
    case heading(level: Int)
    case bold
    case italic
    case unorderedList
    case orderedList
    case blockquote
    case inlineCode
    case fencedCode
    case thematicBreak
    case link
    case image
}

public struct MarkdownSpan: Sendable, Equatable {
    public var type: MarkdownSyntaxType
    public var range: NSRange
    public var markerRanges: [NSRange]

    public init(
        type: MarkdownSyntaxType,
        range: NSRange,
        markerRanges: [NSRange]
    ) {
        self.type = type
        self.range = range
        self.markerRanges = markerRanges
    }
}

public enum MarkdownProjection {
    public static func parse(_ source: String) -> [MarkdownSpan] {
        let scanner = Scanner(source: source)
        return scanner.parse()
    }

    /// previousSpans 必须对应 previousSource。返回新正文中的整行范围，nil 表示需重新应用全部样式。
    public static func updating(
        _ source: String,
        previousSource: String,
        previousSpans: [MarkdownSpan]
    ) -> (spans: [MarkdownSpan], changedRange: NSRange?) {
        let scanner = Scanner(source: source)
        let previous = Array(previousSource.utf16)
        let range = scanner.changedLines(from: previous)
        let delta = scanner.length - previous.count
        if range.length == 0, delta == 0 { return (previousSpans, range) }
        if range.length == scanner.length { return (scanner.parse(), nil) }
        let previousEnd = NSMaxRange(range) - delta

        // 只有围栏代码可以跨行。未闭合的围栏也会影响末尾新插入的行。
        for span in previousSpans {
            guard span.range.location < previousEnd else { break }
            if span.type == .fencedCode,
               NSMaxRange(span.range) > range.location || span.markerRanges.count == 1 {
                return (scanner.parse(), nil)
            }
        }
        let changed = scanner.parse(in: range)
        if changed.contains(where: { $0.type == .fencedCode }) {
            return (scanner.parse(), nil)
        }

        var spans = [MarkdownSpan]()
        spans.reserveCapacity(previousSpans.count + changed.count)
        spans.append(contentsOf: previousSpans.prefix { $0.range.location < range.location })
        spans.append(contentsOf: changed)
        for var span in previousSpans.drop(while: { $0.range.location < previousEnd }) {
            if delta != 0 {
                span.range.location += delta
                for index in span.markerRanges.indices {
                    span.markerRanges[index].location += delta
                }
            }
            spans.append(span)
        }
        return (spans, range)
    }
}

private struct Scanner {
    private struct Line {
        var range: NSRange
        var contentRange: NSRange
    }

    let source: String
    let text: NSString
    let length: Int

    init(source: String) {
        self.source = source
        text = source as NSString
        length = text.length
    }

    func changedLines(from previous: [UInt16]) -> NSRange {
        // 逐 UTF-16 单元比较。等价的 Unicode 字形也可能占用不同长度。
        let units = Array(source.utf16)
        let limit = min(previous.count, length)
        var prefix = 0
        while prefix < limit, previous[prefix] == units[prefix] {
            prefix += 1
        }
        if prefix == length, length == previous.count { return NSRange(location: 0, length: 0) }

        // 相同的行被插入或删除时，前后缀可能重叠，需包含所有可能的插入点。
        var suffix = 0
        while suffix < limit, previous[previous.count - suffix - 1] == units[length - suffix - 1] {
            suffix += 1
        }
        var start = min(prefix, limit - suffix)
        var end = length - min(suffix, limit - prefix)
        if start > 0, units[start - 1] == 0x0D { start -= 1 }
        while start > 0 {
            let character = units[start - 1]
            if character == 0x0A || character == 0x0D { break }
            start -= 1
        }
        while end < length {
            let character = units[end]
            end += 1
            if character == 0x0A { break }
            if character == 0x0D {
                if end < length, units[end] == 0x0A { end += 1 }
                break
            }
        }
        return NSRange(location: start, length: end - start)
    }

    func parse(in range: NSRange? = nil) -> [MarkdownSpan] {
        let range = range ?? NSRange(location: 0, length: length)
        guard range.length > 0 else { return [] }

        let lines = lines(in: range)
        let fenced = fencedCodeSpans(in: lines)
        var spans = fenced.spans

        for (index, line) in lines.enumerated() where !fenced.lineIndexes.contains(index) {
            spans.append(contentsOf: blockSpans(in: line))
            spans.append(contentsOf: inlineSpans(in: line.contentRange))
        }

        return spans.sorted(by: spanSort)
    }

    private func lines(in range: NSRange) -> [Line] {
        var result: [Line] = []
        var start = range.location
        let length = NSMaxRange(range)

        while start < length {
            var end = start
            while end < length {
                let character = text.character(at: end)
                if character == 0x0A || character == 0x0D { break }
                end += 1
            }

            var next = end
            if next < length {
                if text.character(at: next) == 0x0D,
                   next + 1 < length,
                   text.character(at: next + 1) == 0x0A {
                    next += 2
                } else {
                    next += 1
                }
            }

            result.append(Line(
                range: NSRange(location: start, length: next - start),
                contentRange: NSRange(location: start, length: end - start)
            ))
            start = next
        }

        return result
    }

    private func fencedCodeSpans(in lines: [Line]) -> (
        spans: [MarkdownSpan],
        lineIndexes: Set<Int>
    ) {
        var spans: [MarkdownSpan] = []
        var coveredLines: Set<Int> = []
        var index = 0

        while index < lines.count {
            guard let opening = fenceMarker(in: lines[index].contentRange) else {
                index += 1
                continue
            }

            var closingIndex: Int?
            var closingRange: NSRange?
            var candidate = index + 1

            while candidate < lines.count {
                if let closing = fenceMarker(
                    in: lines[candidate].contentRange,
                    matching: opening.character,
                    minimumLength: opening.range.length,
                    closingOnly: true
                ) {
                    closingIndex = candidate
                    closingRange = closing.range
                    break
                }
                candidate += 1
            }

            let lastLineIndex = closingIndex ?? (lines.count - 1)
            let end = NSMaxRange(lines[lastLineIndex].contentRange)
            var markers = [opening.range]
            if let closingRange { markers.append(closingRange) }

            spans.append(MarkdownSpan(
                type: .fencedCode,
                range: NSRange(location: lines[index].contentRange.location, length: end - lines[index].contentRange.location),
                markerRanges: markers
            ))
            coveredLines.formUnion(index...lastLineIndex)
            index = lastLineIndex + 1
        }

        return (spans, coveredLines)
    }

    private func fenceMarker(
        in range: NSRange,
        matching expectedCharacter: unichar? = nil,
        minimumLength: Int = 3,
        closingOnly: Bool = false
    ) -> (character: unichar, range: NSRange)? {
        var cursor = range.location
        let end = NSMaxRange(range)
        var indentation = 0

        while cursor < end, text.character(at: cursor) == 0x20, indentation < 3 {
            cursor += 1
            indentation += 1
        }

        guard cursor < end else { return nil }
        let character = text.character(at: cursor)
        guard character == 0x60 || character == 0x7E else { return nil }
        if let expectedCharacter, character != expectedCharacter { return nil }

        let markerStart = cursor
        while cursor < end, text.character(at: cursor) == character {
            cursor += 1
        }
        guard cursor - markerStart >= minimumLength else { return nil }
        let markerEnd = cursor

        if closingOnly {
            while cursor < end, isSpaceOrTab(text.character(at: cursor)) {
                cursor += 1
            }
            guard cursor == end else { return nil }
        }

        return (
            character,
            NSRange(location: markerStart, length: markerEnd - markerStart)
        )
    }

    private func blockSpans(in line: Line) -> [MarkdownSpan] {
        let range = line.contentRange
        guard range.length > 0 else { return [] }

        var spans: [MarkdownSpan] = []
        var cursor = range.location
        let end = NSMaxRange(range)
        var indentation = 0

        while cursor < end, text.character(at: cursor) == 0x20, indentation < 3 {
            cursor += 1
            indentation += 1
        }
        guard cursor < end else { return [] }

        let contentStart = cursor

        if text.character(at: cursor) == 0x23 {
            let markerStart = cursor
            while cursor < end, text.character(at: cursor) == 0x23, cursor - markerStart < 7 {
                cursor += 1
            }
            let level = cursor - markerStart
            if level <= 6,
               cursor == end || isSpaceOrTab(text.character(at: cursor)) {
                spans.append(MarkdownSpan(
                    type: .heading(level: level),
                    range: NSRange(location: markerStart, length: end - markerStart),
                    markerRanges: [NSRange(location: markerStart, length: level)]
                ))
            }
        }

        if text.character(at: contentStart) == 0x3E,
           contentStart + 1 == end || isSpaceOrTab(text.character(at: contentStart + 1)) {
            spans.append(MarkdownSpan(
                type: .blockquote,
                range: NSRange(location: contentStart, length: end - contentStart),
                markerRanges: [NSRange(location: contentStart, length: 1)]
            ))
        }

        if isUnorderedListMarker(at: contentStart, end: end) {
            spans.append(MarkdownSpan(
                type: .unorderedList,
                range: NSRange(location: contentStart, length: end - contentStart),
                markerRanges: [NSRange(location: contentStart, length: 1)]
            ))
        } else if let orderedMarker = orderedListMarker(at: contentStart, end: end) {
            spans.append(MarkdownSpan(
                type: .orderedList,
                range: NSRange(location: contentStart, length: end - contentStart),
                markerRanges: [orderedMarker]
            ))
        }

        if let markerRanges = thematicBreakMarkers(in: NSRange(
            location: contentStart,
            length: end - contentStart
        )) {
            spans.append(MarkdownSpan(
                type: .thematicBreak,
                range: NSRange(location: contentStart, length: end - contentStart),
                markerRanges: markerRanges
            ))
        }

        return spans
    }

    private func isUnorderedListMarker(at location: Int, end: Int) -> Bool {
        guard location + 1 < end else { return false }
        let character = text.character(at: location)
        return (character == 0x2D || character == 0x2B || character == 0x2A)
            && isSpaceOrTab(text.character(at: location + 1))
    }

    private func orderedListMarker(at location: Int, end: Int) -> NSRange? {
        var cursor = location
        while cursor < end,
              cursor - location < 9,
              isASCIIDigit(text.character(at: cursor)) {
            cursor += 1
        }

        guard cursor > location,
              cursor < end,
              text.character(at: cursor) == 0x2E || text.character(at: cursor) == 0x29,
              cursor + 1 < end,
              isSpaceOrTab(text.character(at: cursor + 1)) else {
            return nil
        }

        return NSRange(location: location, length: cursor - location + 1)
    }

    private func thematicBreakMarkers(in range: NSRange) -> [NSRange]? {
        let end = NSMaxRange(range)
        var cursor = range.location
        var markerCharacter: unichar?
        var markers: [NSRange] = []

        while cursor < end {
            let character = text.character(at: cursor)
            if isSpaceOrTab(character) {
                cursor += 1
                continue
            }
            guard character == 0x2A || character == 0x2D || character == 0x5F else {
                return nil
            }
            if let markerCharacter, character != markerCharacter { return nil }
            markerCharacter = character
            markers.append(NSRange(location: cursor, length: 1))
            cursor += 1
        }

        return markers.count >= 3 ? markers : nil
    }

    private func inlineSpans(in range: NSRange) -> [MarkdownSpan] {
        var spans: [MarkdownSpan] = []
        var occupied: [NSRange] = []

        let codeSpans = inlineCodeSpans(in: range)
        spans.append(contentsOf: codeSpans)
        occupied.append(contentsOf: codeSpans.map(\.range))

        let destinations = linkAndImageSpans(in: range, excluding: occupied)
        spans.append(contentsOf: destinations)
        occupied.append(contentsOf: destinations.map(\.range))

        spans.append(contentsOf: emphasisSpans(in: range, excluding: occupied))
        return spans
    }

    private func inlineCodeSpans(in range: NSRange) -> [MarkdownSpan] {
        var spans: [MarkdownSpan] = []
        var cursor = range.location
        let end = NSMaxRange(range)

        while cursor < end {
            guard text.character(at: cursor) == 0x60,
                  !isEscaped(at: cursor, lowerBound: range.location) else {
                cursor += 1
                continue
            }

            let openingStart = cursor
            while cursor < end, text.character(at: cursor) == 0x60 {
                cursor += 1
            }
            let delimiterLength = cursor - openingStart
            var candidate = cursor
            var closingStart: Int?

            while candidate < end {
                guard text.character(at: candidate) == 0x60 else {
                    candidate += 1
                    continue
                }
                let runStart = candidate
                while candidate < end, text.character(at: candidate) == 0x60 {
                    candidate += 1
                }
                if candidate - runStart == delimiterLength {
                    closingStart = runStart
                    break
                }
            }

            guard let closingStart else {
                cursor = openingStart + delimiterLength
                continue
            }

            let closingEnd = closingStart + delimiterLength
            spans.append(MarkdownSpan(
                type: .inlineCode,
                range: NSRange(location: openingStart, length: closingEnd - openingStart),
                markerRanges: [
                    NSRange(location: openingStart, length: delimiterLength),
                    NSRange(location: closingStart, length: delimiterLength)
                ]
            ))
            cursor = closingEnd
        }

        return spans
    }

    private func linkAndImageSpans(
        in range: NSRange,
        excluding excluded: [NSRange]
    ) -> [MarkdownSpan] {
        var spans: [MarkdownSpan] = []
        var cursor = range.location
        let end = NSMaxRange(range)

        while cursor < end {
            if excluded.contains(where: { NSLocationInRange(cursor, $0) }) {
                cursor += 1
                continue
            }

            let isImage = text.character(at: cursor) == 0x21
                && cursor + 1 < end
                && text.character(at: cursor + 1) == 0x5B
                && !isEscaped(at: cursor, lowerBound: range.location)
            let isLink = text.character(at: cursor) == 0x5B
                && !isEscaped(at: cursor, lowerBound: range.location)

            guard isImage || isLink else {
                cursor += 1
                continue
            }

            let start = cursor
            let openingBracket = cursor + (isImage ? 1 : 0)
            guard let closingBracket = closingDelimiter(
                from: openingBracket,
                opening: 0x5B,
                closing: 0x5D,
                end: end
            ), closingBracket + 1 < end,
               text.character(at: closingBracket + 1) == 0x28,
               let closingParenthesis = closingDelimiter(
                   from: closingBracket + 1,
                   opening: 0x28,
                   closing: 0x29,
                   end: end
               ) else {
                cursor += isImage ? 2 : 1
                continue
            }

            let wholeRange = NSRange(
                location: start,
                length: closingParenthesis + 1 - start
            )
            guard !excluded.contains(where: { NSIntersectionRange($0, wholeRange).length > 0 }) else {
                cursor += 1
                continue
            }

            var markers: [NSRange] = []
            if isImage { markers.append(NSRange(location: start, length: 1)) }
            markers.append(NSRange(location: openingBracket, length: 1))
            markers.append(NSRange(location: closingBracket, length: 2))
            markers.append(NSRange(location: closingParenthesis, length: 1))

            spans.append(MarkdownSpan(
                type: isImage ? .image : .link,
                range: wholeRange,
                markerRanges: markers
            ))
            cursor = closingParenthesis + 1
        }

        return spans
    }

    private func closingDelimiter(
        from openingLocation: Int,
        opening: unichar,
        closing: unichar,
        end: Int
    ) -> Int? {
        var depth = 0
        var cursor = openingLocation

        while cursor < end {
            let character = text.character(at: cursor)
            if character == 0x5C {
                cursor += min(2, end - cursor)
                continue
            }
            if character == opening {
                depth += 1
            } else if character == closing {
                depth -= 1
                if depth == 0 { return cursor }
            }
            cursor += 1
        }

        return nil
    }

    private func emphasisSpans(
        in range: NSRange,
        excluding excluded: [NSRange]
    ) -> [MarkdownSpan] {
        let boldSpans = emphasisSpans(
            in: range,
            delimiterLength: 2,
            excluding: excluded
        )
        let boldMarkers = boldSpans.flatMap(\.markerRanges)
        let italicSpans = emphasisSpans(
            in: range,
            delimiterLength: 1,
            excluding: excluded + boldMarkers
        )
        return boldSpans + italicSpans
    }

    private func emphasisSpans(
        in range: NSRange,
        delimiterLength: Int,
        excluding excluded: [NSRange]
    ) -> [MarkdownSpan] {
        var spans: [MarkdownSpan] = []
        var cursor = range.location
        let end = NSMaxRange(range)

        while cursor < end {
            if excluded.contains(where: { NSLocationInRange(cursor, $0) }) {
                cursor += 1
                continue
            }

            let character = text.character(at: cursor)
            guard (character == 0x2A || character == 0x5F),
                  !isEscaped(at: cursor, lowerBound: range.location) else {
                cursor += 1
                continue
            }

            var runLength = 1
            while cursor + runLength < end,
                  text.character(at: cursor + runLength) == character {
                runLength += 1
            }

            guard runLength >= delimiterLength else {
                cursor += runLength
                continue
            }
            let contentStart = cursor + delimiterLength
            guard contentStart < end,
                  !isWhitespace(text.character(at: contentStart)) else {
                cursor += runLength
                continue
            }

            var candidate = contentStart
            var closingStart: Int?
            while candidate + delimiterLength <= end {
                if excluded.contains(where: { NSLocationInRange(candidate, $0) }) {
                    candidate += 1
                    continue
                }
                if text.character(at: candidate) == character,
                   !isEscaped(at: candidate, lowerBound: range.location) {
                    var closingRunLength = 1
                    while candidate + closingRunLength < end,
                          text.character(at: candidate + closingRunLength) == character {
                        closingRunLength += 1
                    }
                    if closingRunLength >= delimiterLength {
                        let proposedStart = delimiterLength == 2
                            ? candidate + closingRunLength - delimiterLength
                            : candidate
                        if proposedStart > contentStart,
                           !isWhitespace(text.character(at: proposedStart - 1)) {
                            closingStart = proposedStart
                            break
                        }
                    }
                    candidate += closingRunLength
                    continue
                }
                candidate += 1
            }

            guard let closingStart else {
                cursor += runLength
                continue
            }

            let closingEnd = closingStart + delimiterLength
            let wholeRange = NSRange(location: cursor, length: closingEnd - cursor)
            guard !excluded.contains(where: { NSIntersectionRange($0, wholeRange).length > 0 }) else {
                cursor += runLength
                continue
            }

            spans.append(MarkdownSpan(
                type: delimiterLength == 2 ? .bold : .italic,
                range: wholeRange,
                markerRanges: [
                    NSRange(location: cursor, length: delimiterLength),
                    NSRange(location: closingStart, length: delimiterLength)
                ]
            ))
            cursor = delimiterLength == 2 ? closingEnd : cursor + delimiterLength
        }

        return spans
    }

    private func isEscaped(at location: Int, lowerBound: Int) -> Bool {
        var cursor = location
        var slashCount = 0
        while cursor > lowerBound, text.character(at: cursor - 1) == 0x5C {
            slashCount += 1
            cursor -= 1
        }
        return slashCount.isMultiple(of: 2) == false
    }

    private func isSpaceOrTab(_ character: unichar) -> Bool {
        character == 0x20 || character == 0x09
    }

    private func isWhitespace(_ character: unichar) -> Bool {
        character == 0x20 || character == 0x09
            || character == 0x0A || character == 0x0D
    }

    private func isASCIIDigit(_ character: unichar) -> Bool {
        character >= 0x30 && character <= 0x39
    }

    private func spanSort(_ lhs: MarkdownSpan, _ rhs: MarkdownSpan) -> Bool {
        if lhs.range.location != rhs.range.location {
            return lhs.range.location < rhs.range.location
        }
        if lhs.range.length != rhs.range.length {
            return lhs.range.length > rhs.range.length
        }
        return syntaxSortOrder(lhs.type) < syntaxSortOrder(rhs.type)
    }

    private func syntaxSortOrder(_ type: MarkdownSyntaxType) -> Int {
        switch type {
        case .fencedCode: 0
        case .heading: 1
        case .blockquote: 2
        case .unorderedList: 3
        case .orderedList: 4
        case .thematicBreak: 5
        case .image: 6
        case .link: 7
        case .inlineCode: 8
        case .bold: 9
        case .italic: 10
        }
    }
}
