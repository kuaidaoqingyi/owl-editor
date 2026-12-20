import Foundation
import Testing
@testable import KuaidaoEditor

@Suite("侧栏稿名和搜索")
struct ManuscriptNameTests {
    private func file(_ name: String) -> WorkspaceFile {
        WorkspaceFile(url: URL(fileURLWithPath: "/稿件/" + name, isDirectory: false))
    }

    @Test("广播站稿名分离期号，保留原始文件名和标题中的标点")
    func broadcastIssue() {
        let original = "广播站 1219-写完这篇稿子，AI-2.0 呢？.md"
        let item = file(original)
        #expect(item.issueNumber == "1219")
        #expect(item.displayTitle == "写完这篇稿子，AI-2.0 呢？")
        #expect(item.name == original)
        let variant = file("快刀广播站 0308 — 旧收音机.MARKDOWN")
        #expect(variant.issueNumber == "0308")
        #expect(variant.displayTitle == "旧收音机")
    }

    @Test("普通数字标题或缺少标题的稿件不拆期号")
    func keepOtherTitles() {
        for title in ["2026-年度总结", "广播站 1004", "广播站 10045-新稿", "直播 1219-提纲"] {
            let item = file(title + ".md")
            #expect(item.issueNumber == nil)
            #expect(item.displayTitle == title)
        }
    }

    @Test("按期号和多个关键词筛选同名文件，忽略大小写，保持原顺序")
    func searchByName() {
        let a = file("初稿/广播站 1219-春天与 AI.md")
        let b = file("广播站 1201-春天.md")
        let c = file("备份/广播站 1219-春天与 AI.md")
        let files = [c, b, a]
        #expect(WorkspaceFile.search(" ai  1219　春天 ", in: files) == [c, a])
        #expect(WorkspaceFile.search("1201", in: files) == [b])
        #expect(WorkspaceFile.search("备份", in: files).isEmpty)
        #expect(WorkspaceFile.search("  ", in: files) == files)
    }
}
