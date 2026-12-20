import Combine
import Foundation
import Testing
@testable import KuaidaoEditor

@MainActor
@Suite("最近写过", .serialized)
struct RecentlyEditedTests {
    @MainActor
    private struct Fixture {
        let name = "OwlEdits." + UUID().uuidString
        let defaults: UserDefaults
        let root: URL
        let workspace: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true).standardizedFileURL
            workspace = root.appendingPathComponent("广播站", isDirectory: true)
            let suite = UserDefaults(suiteName: name)
            defaults = try #require(suite)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        }

        func model() -> AppModel {
            AppModel(applicationSupport: root.appendingPathComponent("Support"), userDefaults: defaults,
                     restorePreviousWorkspace: false, monitorExternalChanges: false)
        }

        func close() {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test("只记实际修改，排除当前稿和工作区外文件，连续输入不反复刷新")
    func editOrder() throws {
        let f = try Fixture()
        defer { f.close() }
        let model = f.model()
        let files = (1...7).map { WorkspaceFile(url: f.workspace.appendingPathComponent("\($0).md")) }
        for file in files { try Data("原稿".utf8).write(to: file.url) }
        try #require(model.openWorkspace(f.workspace))
        for file in files.prefix(6) {
            model.openFile(file)
            let id = try #require(model.selectedTabID)
            model.updateText("修改", for: id)
        }
        #expect(model.recentlyEditedFiles == [files[4], files[3], files[2], files[1]])
        model.openFile(files[6])
        let preview = try #require(model.selectedTabID)
        model.updateSelection(NSRange(location: 0, length: 1), for: preview)
        model.updateText("原稿", for: preview)
        model.saveAllNow()
        #expect(model.recentlyEditedFiles == [files[5], files[4], files[3], files[2]])

        model.openFile(files[2])
        let edited = try #require(model.selectedTabID)
        model.updateText("再次修改", for: edited)
        var notifications = 0
        let subscription = model.objectWillChange.sink { _ in notifications += 1 }
        for index in 1...12 { model.updateText("连打\(index)", for: edited) }
        subscription.cancel()
        #expect(notifications == 0)
        let outside = f.root.appendingPathComponent("单独打开.md")
        try Data().write(to: outside)
        model.openFile(WorkspaceFile(url: outside))
        let other = try #require(model.selectedTabID)
        model.updateText("外部", for: other)
        model.openFile(files[6])
        #expect(model.recentlyEditedFiles == [files[2], files[5], files[4], files[3]])
        #expect(model.prepareForTermination())
    }

    @Test("切换工作区及重开保留顺序，目录移动和删除同步更新列表")
    func persistenceAndRelocation() async throws {
        let f = try Fixture()
        defer { f.close() }
        let draft = f.workspace.appendingPathComponent("初稿", isDirectory: true)
        let published = f.workspace.appendingPathComponent("定稿", isDirectory: true)
        let other = f.root.appendingPathComponent("其他", isDirectory: true)
        for folder in [draft, other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let original = draft.appendingPathComponent("一.md")
        try Data().write(to: original)
        let model = f.model()
        try #require(model.openWorkspace(f.workspace))
        model.openFile(WorkspaceFile(url: original))
        let id = try #require(model.selectedTabID)
        model.updateText("更新", for: id)
        model.closeTab(id)
        try #require(model.openWorkspace(other))
        #expect(model.recentlyEditedFiles.isEmpty)
        try #require(model.openWorkspace(f.workspace))
        let deadline = ContinuousClock.now + .seconds(3)
        while model.files.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.recentlyEditedFiles.map(\.url) == [original])
        try FileManager.default.moveItem(at: draft, to: published)
        model.finishRelocation(from: draft, to: published)
        let destination = published.appendingPathComponent("一.md")
        #expect(model.recentlyEditedFiles.map(\.url) == [destination])
        let reopened = f.model()
        try #require(reopened.openWorkspace(f.workspace))
        while reopened.files.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(reopened.recentlyEditedFiles.map(\.url) == [destination])
        try FileManager.default.removeItem(at: destination)
        reopened.finishDeletion(root: published)
        #expect(reopened.recentlyEditedFiles.isEmpty)
    }
}
