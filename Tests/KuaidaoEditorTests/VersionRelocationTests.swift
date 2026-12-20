import Foundation
import KuaidaoCore
import Testing
@testable import KuaidaoEditor

@Suite("版本历史迁移回归", .serialized)
@MainActor
struct VersionRelocationTests {
    @Test("关闭的单文件重命名后仍能从新路径查看原历史")
    func relocatesHistoryForClosedFile() throws {
        let environment = try VersionRelocationTestEnvironment()
        defer { environment.cleanUp() }

        let oldURL = try environment.createMarkdownFile(at: "旧名.md", text: "正文")
        let newURL = environment.workspaceURL.appendingPathComponent("新名.md")
        let original = try environment.versionStore.create(
            sourcePath: oldURL.path,
            text: "旧版本",
            revision: 1,
            reason: .manual
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        #expect(model.tabs.isEmpty)

        #expect(model.prepareRelocation(from: oldURL, to: newURL, scope: .file))
        try FileManager.default.moveItem(at: oldURL, to: newURL)
        model.finishRelocation(from: oldURL, to: newURL)

        #expect(model.tabs.isEmpty)
        #expect(try environment.versionStore.versions(sourcePath: oldURL.path).isEmpty)
        let versions = try environment.versionStore.versions(sourcePath: newURL.path)
        #expect(versions.map(\.id) == [original.id])
        #expect(versions.allSatisfy { $0.sourcePath == newURL.path })
    }

    @Test("打开的单文件重命名后标签和历史一起迁移")
    func relocatesOpenTabAndHistoryForFile() throws {
        let environment = try VersionRelocationTestEnvironment()
        defer { environment.cleanUp() }

        let oldURL = try environment.createMarkdownFile(at: "打开中.md", text: "正文")
        let newURL = environment.workspaceURL.appendingPathComponent("已重命名.md")
        let original = try environment.versionStore.create(
            sourcePath: oldURL.path,
            text: "旧版本",
            revision: 2,
            reason: .beforeMove
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: oldURL))

        #expect(model.prepareRelocation(from: oldURL, to: newURL, scope: .file))
        try FileManager.default.moveItem(at: oldURL, to: newURL)
        model.finishRelocation(from: oldURL, to: newURL)

        #expect(model.tabs.map { $0.url.standardizedFileURL } == [newURL.standardizedFileURL])
        #expect(try environment.versionStore.versions(sourcePath: oldURL.path).isEmpty)
        let versions = try environment.versionStore.versions(sourcePath: newURL.path)
        #expect(versions.map(\.id) == [original.id])
        #expect(versions.allSatisfy { $0.sourcePath == newURL.path })
    }

    @Test("目录移动后打开与关闭稿件的历史都迁移")
    func relocatesDirectoryTabsAndHistory() throws {
        let environment = try VersionRelocationTestEnvironment()
        defer { environment.cleanUp() }

        let oldDirectory = environment.workspaceURL.appendingPathComponent("草稿", isDirectory: true)
        let newParent = environment.workspaceURL.appendingPathComponent("已发布", isDirectory: true)
        let newDirectory = newParent.appendingPathComponent("草稿", isDirectory: true)
        let openOldURL = try environment.createMarkdownFile(at: "草稿/打开.md", text: "打开")
        let closedOldURL = try environment.createMarkdownFile(at: "草稿/子目录/关闭.md", text: "关闭")
        let openVersion = try environment.versionStore.create(
            sourcePath: openOldURL.path,
            text: "打开旧版本",
            revision: 3,
            reason: .periodic
        )
        let closedVersion = try environment.versionStore.create(
            sourcePath: closedOldURL.path,
            text: "关闭旧版本",
            revision: 4,
            reason: .manual
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: openOldURL))

        try FileManager.default.createDirectory(at: newParent, withIntermediateDirectories: true)
        #expect(model.prepareRelocation(
            from: oldDirectory,
            to: newDirectory,
            scope: .directory
        ))
        try FileManager.default.moveItem(at: oldDirectory, to: newDirectory)
        model.finishRelocation(from: oldDirectory, to: newDirectory)

        let openNewURL = newDirectory.appendingPathComponent("打开.md")
        let closedNewURL = newDirectory.appendingPathComponent("子目录/关闭.md")
        #expect(model.tabs.map { $0.url.standardizedFileURL } == [openNewURL.standardizedFileURL])
        #expect(try environment.versionStore.versions(sourcePath: openOldURL.path).isEmpty)
        #expect(try environment.versionStore.versions(sourcePath: closedOldURL.path).isEmpty)
        #expect(try environment.versionStore.versions(sourcePath: openNewURL.path).map(\.id) == [openVersion.id])
        #expect(try environment.versionStore.versions(sourcePath: closedNewURL.path).map(\.id) == [closedVersion.id])
    }

    @Test("目标路径有孤立恢复稿时拒绝移动")
    func relocationRefusesOrphanRecoveryCollision() throws {
        let environment = try VersionRelocationTestEnvironment()
        defer { environment.cleanUp() }

        let oldURL = try environment.createMarkdownFile(at: "旧名.md", text: "当前正文")
        let newURL = environment.workspaceURL.appendingPathComponent("新名.md")
        try RecoveryStore(rootURL: environment.recoveryURL).save(RecoveryDraft(
            sourcePath: newURL.path,
            text: "目标唯一恢复稿",
            revision: 5,
            updatedAt: Date()
        ))
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: oldURL))

        #expect(model.prepareTabsForRelocation(root: oldURL))
        #expect(!model.prepareRelocation(from: oldURL, to: newURL, scope: .file))

        #expect(FileManager.default.fileExists(atPath: oldURL.path))
        #expect(!FileManager.default.fileExists(atPath: newURL.path))
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: newURL.path)?.text == "目标唯一恢复稿")
    }

    @Test("移动校验后外部写入会进入冲突而不绑定旧正文")
    func externalWriteAfterPreparationCreatesConflict() throws {
        let environment = try VersionRelocationTestEnvironment()
        defer { environment.cleanUp() }

        let oldURL = try environment.createMarkdownFile(at: "竞态.md", text: "本地 B")
        let newURL = environment.workspaceURL.appendingPathComponent("已移动.md")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: oldURL))
        let tabID = try #require(model.selectedTabID)

        #expect(model.prepareTabsForRelocation(root: oldURL))
        #expect(model.prepareRelocation(from: oldURL, to: newURL, scope: .file))
        try Data("外部 C".utf8).write(to: oldURL, options: .atomic)
        try FileManager.default.moveItem(at: oldURL, to: newURL)
        model.finishRelocation(from: oldURL, to: newURL)

        #expect(model.tabs.first(where: { $0.id == tabID })?.url == newURL)
        #expect(model.text(for: tabID) == "本地 B")
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == true)
        #expect(model.conflict?.tabID == tabID)
        #expect(model.conflict?.externalText == "外部 C")
        #expect(try String(contentsOf: newURL, encoding: .utf8) == "外部 C")

        model.updateText("本地 B+", for: tabID)
        model.saveSelectedNow()
        #expect(try String(contentsOf: newURL, encoding: .utf8) == "外部 C")
        #expect(model.conflict != nil)
    }
}

private struct VersionRelocationTestEnvironment {
    let rootURL: URL
    let workspaceURL: URL
    let applicationSupportURL: URL
    let recoveryURL: URL
    let versionsURL: URL
    let defaultsSuiteName: String
    let userDefaults: UserDefaults

    init() throws {
        let identifier = UUID().uuidString
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("KuaidaoVersionRelocationTests-\(identifier)", isDirectory: true)
        workspaceURL = rootURL.appendingPathComponent("Workspace", isDirectory: true)
        applicationSupportURL = rootURL.appendingPathComponent("ApplicationSupport", isDirectory: true)
        recoveryURL = applicationSupportURL.appendingPathComponent("Recovery", isDirectory: true)
        versionsURL = applicationSupportURL.appendingPathComponent("Versions", isDirectory: true)
        defaultsSuiteName = "KuaidaoVersionRelocationTests.\(identifier)"
        userDefaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
        try FileManager.default.createDirectory(
            at: workspaceURL,
            withIntermediateDirectories: true
        )
    }

    var versionStore: VersionStore {
        VersionStore(rootURL: versionsURL)
    }

    @MainActor
    func makeModel() -> AppModel {
        AppModel(
            applicationSupport: applicationSupportURL,
            userDefaults: userDefaults,
            restorePreviousWorkspace: false,
            monitorExternalChanges: false
        )
    }

    func createMarkdownFile(at relativePath: String, text: String) throws -> URL {
        let url = workspaceURL.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: url)
        return url
    }

    func cleanUp() {
        userDefaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: rootURL)
    }
}
