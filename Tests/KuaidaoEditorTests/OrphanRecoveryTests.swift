import CryptoKit
import Foundation
import KuaidaoCore
import Testing
@testable import KuaidaoEditor

@Suite("恢复中心与丢稿拦截", .serialized)
@MainActor
struct OrphanRecoveryTests {
    @Test("后台检查只清理未打开且与磁盘一致的旧恢复稿")
    func startupPrunesOnlyUnopenedMatches() async throws {
        let environment = try RecoveryTestEnvironment()
        defer { environment.cleanUp() }
        let store = RecoveryStore(rootURL: environment.recoveryURL)
        let closed = try environment.createMarkdownFile(named: "closed.md", text: "一样")
        let opened = try environment.createMarkdownFile(named: "opened.md", text: "一样")
        let changed = try environment.createMarkdownFile(named: "changed.md", text: "另一版")
        for url in [closed, opened, changed] {
            try store.save(RecoveryDraft(
                sourcePath: url.path, text: "一样", revision: 1, updatedAt: Date(timeIntervalSinceNow: -60)
            ))
        }
        let model = environment.makeModel()
        model.openFile(WorkspaceFile(url: opened))
        for _ in 0..<200 {
            if try store.load(sourcePath: closed.path) == nil, model.orphanRecoveryDraftCount == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try store.load(sourcePath: closed.path) == nil)
        #expect(try store.load(sourcePath: opened.path)?.text == "一样")
        #expect(try store.load(sourcePath: changed.path)?.text == "一样")
        #expect(model.orphanRecoveryDraftCount == 1)
        let old = try #require(try store.load(sourcePath: changed.path))
        try store.save(RecoveryDraft(sourcePath: changed.path, text: "最新一笔", revision: 2, updatedAt: Date()))
        store.enqueueRemovalIfUnchanged(old)
        #expect(try store.load(sourcePath: changed.path)?.text == "最新一笔")
    }

    @Test("源文件丢失后可枚举并无覆盖导出，原恢复稿保留")
    func missingSourceCanBeRecoveredWithoutDeletingDraft() throws {
        let environment = try RecoveryTestEnvironment()
        defer { environment.cleanUp() }

        let sourceURL = try environment.createMarkdownFile(named: "missing.md", text: "disk")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: sourceURL))
        let tabID = try #require(model.selectedTabID)
        model.updateText("我的未保存恢复稿", for: tabID)
        try FileManager.default.removeItem(at: sourceURL)
        #expect(model.prepareForTermination())

        let relaunched = environment.makeModel()
        let draft = try #require(relaunched.orphanRecoveryDrafts().first {
            $0.sourcePath == sourceURL.path
        })
        #expect(draft.text == "我的未保存恢复稿")

        let exportedURL = environment.workspaceURL.appendingPathComponent("救回的稿件.md")
        #expect(relaunched.exportRecoveryDraft(draft, to: exportedURL))
        #expect(try String(contentsOf: exportedURL, encoding: .utf8) == draft.text)
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: sourceURL.path)?.text == draft.text)

        try Data("不可覆盖".utf8).write(to: exportedURL, options: .atomic)
        #expect(!relaunched.exportRecoveryDraft(draft, to: exportedURL))
        #expect(try String(contentsOf: exportedURL, encoding: .utf8) == "不可覆盖")
    }

    @Test("丢失源文件另存后接续版本记录与恢复稿")
    func saveAsMissingSourceRelocatesSafetyRecords() throws {
        let environment = try RecoveryTestEnvironment()
        defer { environment.cleanUp() }

        let sourceURL = try environment.createMarkdownFile(named: "missing-save-as.md", text: "磁盘原稿")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: sourceURL))
        let tabID = try #require(model.selectedTabID)
        model.createManualVersion()
        model.updateText("救回后的正文", for: tabID)
        try FileManager.default.removeItem(at: sourceURL)

        let destination = environment.workspaceURL.appendingPathComponent("救回.md")
        #expect(model.saveTabAs(tabID: tabID, to: destination))

        #expect(try String(contentsOf: destination, encoding: .utf8) == "救回后的正文")
        #expect(model.tabs.first(where: { $0.id == tabID })?.url == destination)
        let recoveryStore = RecoveryStore(rootURL: environment.recoveryURL)
        #expect(try recoveryStore.load(sourcePath: sourceURL.path) == nil)
        #expect(try recoveryStore.load(sourcePath: destination.path)?.text == "救回后的正文")

        let versionStore = VersionStore(rootURL: environment.versionsURL)
        #expect(try versionStore.versions(sourcePath: sourceURL.path).isEmpty)
        let versions = try versionStore.versions(sourcePath: destination.path)
        #expect(versions.contains { $0.reason == .manual && $0.text == "磁盘原稿" })
        #expect(versions.contains { $0.reason == .beforeMove && $0.text == "救回后的正文" })
    }

    @Test("丢失源文件另存准备失败时不创建目标且保留安全记录")
    func saveAsMissingSourcePreservesSafetyRecordsWhenVersionPreparationFails() throws {
        let environment = try RecoveryTestEnvironment()
        defer { environment.cleanUp() }

        let sourceURL = try environment.createMarkdownFile(
            named: "missing-prepare-failure.md",
            text: "磁盘原稿"
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: sourceURL))
        let tabID = try #require(model.selectedTabID)
        model.createManualVersion()
        model.updateText("不能丢的恢复稿", for: tabID)

        let recoveryStore = RecoveryStore(rootURL: environment.recoveryURL)
        let versionStore = VersionStore(rootURL: environment.versionsURL)
        let storedRecovery = try recoveryStore.load(sourcePath: sourceURL.path)
        let recoveryBeforeSaveAs = try #require(storedRecovery)
        let versionsBeforeSaveAs = try versionStore.versions(sourcePath: sourceURL.path)
        #expect(versionsBeforeSaveAs.contains {
            $0.reason == .manual && $0.text == "磁盘原稿"
        })

        let destination = environment.workspaceURL.appendingPathComponent("救回失败.md")
        let destinationHash = SHA256.hash(data: Data(destination.standardizedFileURL.path.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let blockedVersionDirectory = environment.versionsURL
            .appendingPathComponent(destinationHash, isDirectory: true)
        try Data("不是目录".utf8).write(to: blockedVersionDirectory)
        try FileManager.default.removeItem(at: sourceURL)

        #expect(!model.saveTabAs(tabID: tabID, to: destination))

        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(model.tabs.first(where: { $0.id == tabID })?.url == sourceURL)
        #expect(try recoveryStore.load(sourcePath: sourceURL.path) == recoveryBeforeSaveAs)
        #expect(try versionStore.versions(sourcePath: sourceURL.path) == versionsBeforeSaveAs)
    }

    @Test("另存目标若有孤立恢复稿则拒绝且不改任何一边")
    func saveAsRefusesDestinationWithOrphanRecovery() throws {
        let environment = try RecoveryTestEnvironment()
        defer { environment.cleanUp() }

        let sourceURL = try environment.createMarkdownFile(named: "source.md", text: "新稿")
        let destination = environment.workspaceURL.appendingPathComponent("救命.md")
        let recoveryStore = RecoveryStore(rootURL: environment.recoveryURL)
        try recoveryStore.save(RecoveryDraft(
            sourcePath: destination.path,
            text: "唯一旧恢复稿",
            revision: 9,
            updatedAt: Date()
        ))
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: sourceURL))
        let tabID = try #require(model.selectedTabID)

        #expect(!model.saveTabAs(tabID: tabID, to: destination))

        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try recoveryStore.load(sourcePath: destination.path)?.text == "唯一旧恢复稿")
        #expect(model.tabs.first(where: { $0.id == tabID })?.url == sourceURL)
    }

    @Test("恢复冲突选择磁盘版本前保留我的版本")
    func loadingDiskVersionPreservesRecoveredTextInHistory() throws {
        let environment = try RecoveryTestEnvironment()
        defer { environment.cleanUp() }

        let sourceURL = try environment.createMarkdownFile(named: "conflict.md", text: "磁盘版本")
        try RecoveryStore(rootURL: environment.recoveryURL).save(RecoveryDraft(
            sourcePath: sourceURL.path,
            text: "我的恢复版本",
            revision: 7,
            updatedAt: Date()
        ))

        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: sourceURL))
        let conflict = try #require(model.conflict)
        #expect(conflict.myText == "我的恢复版本")

        model.reloadExternalVersion(conflictID: conflict.id)

        #expect(model.conflict == nil)
        #expect(model.text(for: conflict.tabID) == "磁盘版本")
        let versions = try VersionStore(rootURL: environment.versionsURL)
            .versions(sourcePath: sourceURL.path)
        #expect(versions.contains {
            $0.reason == .beforeConflict && $0.text == "我的恢复版本"
        })
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: sourceURL.path)?.text == "磁盘版本")
    }

    @Test("载入磁盘版本后再被外部改写仍可取回载入内容")
    func reloadedExternalVersionSurvivesLateWriteAndClose() throws {
        let environment = try RecoveryTestEnvironment()
        defer { environment.cleanUp() }

        let sourceURL = try environment.createMarkdownFile(named: "late-after-reload.md", text: "A")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: sourceURL))
        let tabID = try #require(model.selectedTabID)
        model.updateText("本地 L", for: tabID)
        try Data("磁盘 C".utf8).write(to: sourceURL, options: .atomic)
        model.saveAllNow()
        let conflict = try #require(model.conflict)
        model.reloadExternalVersion(conflictID: conflict.id)
        #expect(model.text(for: tabID) == "磁盘 C")
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: sourceURL.path)?.text == "磁盘 C")

        try Data("更晚的磁盘 D".utf8).write(to: sourceURL, options: .atomic)
        model.closeTab(tabID)

        let relaunched = environment.makeModel()
        let draft = try #require(relaunched.orphanRecoveryDrafts().first {
            $0.sourcePath == sourceURL.path
        })
        #expect(draft.text == "磁盘 C")
        #expect(try String(contentsOf: sourceURL, encoding: .utf8) == "更晚的磁盘 D")
    }

    @Test("删除磁盘文件后恢复稿仍从恢复中心可达")
    func deletingOpenFileKeepsRecoveryReachable() throws {
        let environment = try RecoveryTestEnvironment()
        defer { environment.cleanUp() }

        let sourceURL = try environment.createMarkdownFile(named: "delete.md", text: "要保留的正文")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: sourceURL))
        let tabID = try #require(model.selectedTabID)
        model.updateText("删除前最后版本", for: tabID)
        model.saveSelectedNow()
        #expect(model.prepareTabsForRelocation(root: sourceURL))

        try FileManager.default.removeItem(at: sourceURL)
        model.finishDeletion(root: sourceURL)

        #expect(model.tabs.isEmpty)
        model.showRecoveryCenter()
        let draft = try #require(model.recoveryPresentation?.drafts.first {
            $0.sourcePath == sourceURL.path
        })
        #expect(draft.text == "删除前最后版本")
    }

    @Test("关稿保留显示相同但编码不同的恢复稿")
    func closingTabKeepsDistinctUnicodeDraft() throws {
        let environment = try RecoveryTestEnvironment()
        defer { environment.cleanUp() }
        let file = try environment.createMarkdownFile(named: "unicode.md", text: "é")
        let model = environment.makeModel()
        model.openFile(WorkspaceFile(url: file))
        let id = try #require(model.selectedTabID)
        let store = RecoveryStore(rootURL: environment.recoveryURL)
        let alternate = "e\u{301}"
        try store.save(RecoveryDraft(sourcePath: file.path, text: alternate, revision: 1, updatedAt: Date()))
        model.closeTab(id)
        #expect(model.tabs.isEmpty)
        let draft = try #require(try store.load(sourcePath: file.path))
        #expect(draft.text.utf8.elementsEqual(alternate.utf8))
    }

    @Test("干净地关掉标签后不再留下冗余恢复稿")
    func closingCleanTabRemovesRedundantDraft() throws {
        let environment = try RecoveryTestEnvironment()
        defer { environment.cleanUp() }

        let sourceURL = try environment.createMarkdownFile(named: "clean-close.md", text: "原稿")
        let recoveryStore = RecoveryStore(rootURL: environment.recoveryURL)
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: sourceURL))
        let tabID = try #require(model.selectedTabID)
        model.updateText("写了一点", for: tabID)
        model.saveSelectedNow()
        #expect(try recoveryStore.load(sourcePath: sourceURL.path)?.text == "写了一点")

        model.closeTab(tabID)

        // 改动前草稿一直留着：Recovery 目录只增不减，每次按键要扫的草稿越来越多，
        // 而且下次外部改过这个文件再打开就会被当成冲突。
        #expect(model.tabs.isEmpty)
        #expect(try recoveryStore.load(sourcePath: sourceURL.path) == nil)
        #expect(try String(contentsOf: sourceURL, encoding: .utf8) == "写了一点")
    }

    @Test("无法写删除前快照时拒绝继续")
    func deletionPreparationStopsWhenVersionSnapshotFails() throws {
        let environment = try RecoveryTestEnvironment(blockVersionStore: true)
        defer { environment.cleanUp() }

        let sourceURL = try environment.createMarkdownFile(named: "blocked-delete.md", text: "不能丢")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: sourceURL))

        #expect(!model.prepareTabsForRelocation(root: sourceURL))
        #expect(FileManager.default.fileExists(atPath: sourceURL.path))
        #expect(model.tabs.count == 1)
    }

    @Test("无法保留我的版本时拒绝载入磁盘版本")
    func snapshotFailurePreventsDiscardingRecoveredText() throws {
        let environment = try RecoveryTestEnvironment(blockVersionStore: true)
        defer { environment.cleanUp() }

        let sourceURL = try environment.createMarkdownFile(named: "blocked.md", text: "磁盘版本")
        let recoveryStore = RecoveryStore(rootURL: environment.recoveryURL)
        try recoveryStore.save(RecoveryDraft(
            sourcePath: sourceURL.path,
            text: "不能丢的恢复稿",
            revision: 3,
            updatedAt: Date()
        ))

        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: sourceURL))
        let conflict = try #require(model.conflict)

        model.reloadExternalVersion(conflictID: conflict.id)

        #expect(model.conflict?.id == conflict.id)
        #expect(model.text(for: conflict.tabID) == "不能丢的恢复稿")
        #expect(model.tabs.first(where: { $0.id == conflict.tabID })?.isDirty == true)
        #expect(try recoveryStore.load(sourcePath: sourceURL.path)?.text == "不能丢的恢复稿")
        #expect(try String(contentsOf: sourceURL, encoding: .utf8) == "磁盘版本")
    }
}

private struct RecoveryTestEnvironment {
    let rootURL: URL
    let workspaceURL: URL
    let applicationSupportURL: URL
    let recoveryURL: URL
    let versionsURL: URL
    let defaultsSuiteName: String
    let userDefaults: UserDefaults

    init(blockVersionStore: Bool = false) throws {
        let identifier = UUID().uuidString
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("KuaidaoRecoveryTests-\(identifier)", isDirectory: true)
        workspaceURL = rootURL.appendingPathComponent("Workspace", isDirectory: true)
        applicationSupportURL = rootURL.appendingPathComponent("ApplicationSupport", isDirectory: true)
        recoveryURL = applicationSupportURL.appendingPathComponent("Recovery", isDirectory: true)
        versionsURL = applicationSupportURL.appendingPathComponent("Versions", isDirectory: true)
        defaultsSuiteName = "KuaidaoRecoveryTests.\(identifier)"
        userDefaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
        try FileManager.default.createDirectory(at: workspaceURL, withIntermediateDirectories: true)
        if blockVersionStore {
            try FileManager.default.createDirectory(
                at: applicationSupportURL,
                withIntermediateDirectories: true
            )
            try Data("not a directory".utf8).write(to: versionsURL)
        }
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

    func createMarkdownFile(named name: String, text: String) throws -> URL {
        let url = workspaceURL.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    func cleanUp() {
        userDefaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: rootURL)
    }
}
