import Foundation

extension WorkspaceFile {
    private var manuscriptStem: String {
        switch url.pathExtension.lowercased() {
        case "md", "markdown": url.deletingPathExtension().lastPathComponent
        default: name
        }
    }

    var manuscriptParts: (issue: String?, title: String) {
        let stem = manuscriptStem
        guard let match = stem.wholeMatch(
            of: /(?:快刀)?广播站[\s_-]*([0-9]{4})[\s_－—–：:-]+(\S.*)/
        ) else { return (nil, stem) }
        return (String(match.1), String(match.2))
    }

    var issueNumber: String? { manuscriptParts.issue }
    var displayTitle: String { manuscriptParts.title }

    static func search(_ query: String, in files: [WorkspaceFile]) -> [WorkspaceFile] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return files }
        return files.filter { file in
            let stem = file.manuscriptStem
            return terms.allSatisfy { stem.localizedStandardContains($0) }
        }
    }
}
