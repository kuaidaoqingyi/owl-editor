import Combine
import Foundation
import KuaidaoCore
import Testing
@testable import KuaidaoEditor

@Suite("文件打开与另存为", .serialized)
@MainActor
struct FileOpeningAndSaveAsTests {
    @Test("首个标签缺少目录权限不影响后续稿件全部保存和快速退出")
    func blockedFirstTabDoesNotSkipFollowingSaves() throws {
        let environment = try FileOpeningTestEnvironment()
        defer { environment.cleanUp() }
        let blocked = try environment.createFile(at: "Elsewhere/外部.md", text: "外部原稿")
        let writable = try environment.createFile(at: "Workspace/日更.md", text: "日更原稿")
        let client = WorkspaceBookmarkClient(
            create: { url in
                if url == blocked.deletingLastPathComponent() { throw CocoaError(.fileReadNoPermission) }
                return Data()
            },
            resolve: { _ in (environment.workspaceURL, false) },
            startAccessing: { _ in false },
            stopAccessing: { _ in }
        )
        let model = environment.makeModel(bookmarkClient: client)
        #expect(model.openWorkspace(environment.workspaceURL))
        model.handleOpenURL(blocked)
        let first = try #require(model.selectedTabID)
        #expect(model.selectedFileNeedsFolderAccess)
        model.updateText("外部修改", for: first)
        model.handleOpenURL(writable)
        let second = try #require(model.selectedTabID)
        model.updateText("第一次日更修改", for: second)
        model.saveAllNow()
        #expect(try String(contentsOf: writable, encoding: .utf8) == "第一次日更修改")
        #expect(model.tabs[0].isDirty && !model.tabs[1].isDirty)
        model.updateText("退出前最后一句", for: second)
        #expect(model.prepareForTermination())
        #expect(try String(contentsOf: writable, encoding: .utf8) == "退出前最后一句")
        #expect(try String(contentsOf: blocked, encoding: .utf8) == "外部原稿")
        #expect(try environment.recoveryStore.load(sourcePath: blocked.path)?.text == "外部修改")
    }

    @Test("高频修改后立刻退出，恢复稿和正式稿均为最新版本")
    func rapidEditsKeepLastRevision() throws {
        let environment = try FileOpeningTestEnvironment()
        defer { environment.cleanUp() }
        let file = try environment.createFile(at: "Workspace/长稿.md", text: "初稿")
        let model = environment.makeModel()
        model.openFile(WorkspaceFile(url: file))
        let id = try #require(model.selectedTabID)
        for n in 1...80 { model.updateText("第\(n)版", for: id) }
        #expect(model.prepareForTermination())
        let draft = try #require(try environment.recoveryStore.load(sourcePath: file.path))
        #expect(draft.revision == 80 && draft.text == "第80版")
        #expect(try String(contentsOf: file, encoding: .utf8) == "第80版")
    }

    @Test("连续输入同步文稿，首次变脏和选区有无变化立即通知界面")
    func typingOnlyPublishesVisibleStateChanges() throws {
        let environment = try FileOpeningTestEnvironment()
        defer { environment.cleanUp() }
        let file = try environment.createFile(at: "Workspace/稿件.md", text: "甲")
        let model = environment.makeModel()
        model.openFile(WorkspaceFile(url: file))
        let id = try #require(model.selectedTabID)
        var notifications = 0
        let subscription = model.objectWillChange.sink { _ in notifications += 1 }
        defer { subscription.cancel() }

        model.updateText("甲乙", for: id)
        #expect(notifications == 1)
        model.updateText("甲乙丙", for: id)
        model.updateSelection(NSRange(location: 3, length: 0), for: id)
        #expect(model.text(for: id) == "甲乙丙")
        #expect(model.selection(for: id).location == 3)
        #expect(notifications == 1)
        model.updateSelection(NSRange(location: 1, length: 2), for: id)
        #expect(model.hasPolishSelection && notifications == 2)
        model.updateSelection(NSRange(location: 1, length: 0), for: id)
        #expect(!model.hasPolishSelection && notifications == 3)
        #expect(model.prepareForTermination())
        #expect(try String(contentsOf: file, encoding: .utf8) == "甲乙丙")
    }

    @Test("打开工作区子目录稿件不切换工作区或关闭当前稿件")
    func openingNestedFilePreservesWorkspaceAndTabs() throws {
        let environment = try FileOpeningTestEnvironment()
        defer { environment.cleanUp() }
        let first = try environment.createFile(at: "Workspace/当前.md", text: "磁盘原稿")
        let nested = try environment.createFile(at: "Workspace/子目录/另一篇.md", text: "另一篇")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: first))
        let firstTabID = try #require(model.selectedTabID)
        model.updateText("当前未保存修改", for: firstTabID)

        model.handleOpenURL(nested)

        #expect(model.workspaceURL == environment.workspaceURL)
        #expect(model.tabs.map(\.url) == [first, nested])
        #expect(model.text(for: firstTabID) == "当前未保存修改")
        #expect(model.tabs.first { $0.id == firstTabID }?.isDirty == true)
        #expect(!model.selectedFileNeedsFolderAccess)
        #expect(try String(contentsOf: first, encoding: .utf8) == "磁盘原稿")
    }

    @Test("打开外部单文件保留工作区，缺少父目录权限时可明确授权保存")
    func openingExternalFileKeepsWorkspaceAndOffersFolderAuthorization() throws {
        let environment = try FileOpeningTestEnvironment()
        defer { environment.cleanUp() }
        let first = try environment.createFile(at: "Workspace/当前.md", text: "当前稿件")
        let external = try environment.createFile(at: "Elsewhere/单文件.md", text: "单文件原稿")
        var externalFolderAccessible = false
        let bookmarkClient = WorkspaceBookmarkClient(
            create: { url in
                if url == external.deletingLastPathComponent(), !externalFolderAccessible {
                    throw CocoaError(.fileReadNoPermission)
                }
                return Data("test-bookmark".utf8)
            },
            resolve: { _ in (url: environment.workspaceURL, isStale: false) },
            startAccessing: { _ in true },
            stopAccessing: { _ in }
        )
        let model = environment.makeModel(bookmarkClient: bookmarkClient)
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: first))
        let firstTabID = try #require(model.selectedTabID)

        model.handleOpenURL(external)
        let externalTabID = try #require(model.selectedTabID)
        #expect(model.workspaceURL == environment.workspaceURL)
        #expect(model.tabs.map(\.id).contains(firstTabID))
        #expect(model.selectedFileNeedsFolderAccess)
        model.updateText("授权后保存的稿件", for: externalTabID)
        model.saveAllNow()
        #expect(try String(contentsOf: external, encoding: .utf8) == "单文件原稿")
        #expect(try environment.recoveryStore.load(sourcePath: external.path)?.text == "授权后保存的稿件")
        #expect(!model.authorizeFileFolder(environment.workspaceURL, for: externalTabID))
        #expect(model.selectedFileNeedsFolderAccess)
        #expect(!model.authorizeFileFolder(external.deletingLastPathComponent(), for: externalTabID))
        #expect(model.selectedFileNeedsFolderAccess)
        #expect(model.tabs.first { $0.id == externalTabID }?.isDirty == true)
        #expect(model.text(for: externalTabID) == "授权后保存的稿件")
        #expect(try environment.recoveryStore.load(sourcePath: external.path)?.text == "授权后保存的稿件")

        externalFolderAccessible = true
        #expect(model.authorizeFileFolder(external.deletingLastPathComponent(), for: externalTabID))

        #expect(!model.selectedFileNeedsFolderAccess)
        #expect(model.workspaceURL == environment.workspaceURL)
        #expect(model.tabs.map(\.id).contains(firstTabID))
        #expect(try String(contentsOf: external, encoding: .utf8) == "授权后保存的稿件")
        #expect(model.tabs.first { $0.id == externalTabID }?.isDirty == false)
    }

    @Test("没有工作区的单文件可以另存，原文件和新路径恢复稿都保持明确")
    func standaloneDocumentCanSaveAsWithoutWorkspace() throws {
        let environment = try FileOpeningTestEnvironment()
        defer { environment.cleanUp() }
        let original = try environment.createFile(at: "Standalone/原稿.md", text: "原稿")
        let destination = environment.rootURL.appendingPathComponent("新稿.md")
        let model = environment.makeModel()
        model.handleOpenURL(original)
        #expect(model.workspaceURL == nil)
        let tabID = try #require(model.selectedTabID)
        model.updateText("单文件另存正文", for: tabID)

        #expect(model.saveTabAs(tabID: tabID, to: destination))

        #expect(model.workspaceURL == nil)
        #expect(model.tabs.first { $0.id == tabID }?.url == destination)
        #expect(try String(contentsOf: original, encoding: .utf8) == "原稿")
        #expect(try String(contentsOf: destination, encoding: .utf8) == "单文件另存正文")
        #expect(try environment.recoveryStore.load(sourcePath: original.path) == nil)
        #expect(try environment.recoveryStore.load(sourcePath: destination.path)?.text == "单文件另存正文")
        #expect(!model.selectedFileNeedsFolderAccess)
    }

    @Test("跨目录另存保留正文相对路径和原历史，且不会向旧工作区误写图片")
    func crossDirectorySaveAsPreservesSourceAndSafetyRecords() throws {
        let environment = try FileOpeningTestEnvironment()
        defer { environment.cleanUp() }
        let originalText = "# 原稿\n\n![图片](assets/photo.png)"
        let original = try environment.createFile(at: "Workspace/原稿.md", text: originalText)
        let destination = environment.rootURL.appendingPathComponent("Elsewhere/另存.md")
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: original))
        let tabID = try #require(model.selectedTabID)
        model.createManualVersion()
        let copiedText = originalText + "\n\n新段落"
        model.updateText(copiedText, for: tabID)

        #expect(model.saveTabAs(tabID: tabID, to: destination))

        #expect(model.workspaceURL == environment.workspaceURL)
        #expect(try String(contentsOf: original, encoding: .utf8) == originalText)
        #expect(try String(contentsOf: destination, encoding: .utf8) == copiedText)
        #expect(try environment.versionStore.versions(sourcePath: original.path).contains {
            $0.reason == .manual && $0.text == originalText
        })
        #expect(try environment.versionStore.versions(sourcePath: destination.path).contains {
            $0.reason == .beforeMove && $0.text == copiedText
        })
        #expect(try environment.recoveryStore.load(sourcePath: original.path) == nil)
        #expect(try environment.recoveryStore.load(sourcePath: destination.path)?.text == copiedText)
        #expect(!model.selectedFileIsInWorkspace)
        #expect(model.archiveImportedImage(.file(environment.rootURL.appendingPathComponent("image.png")), for: tabID) == nil)
        #expect(model.alertMessage == "请先打开这篇稿件所在的文件夹，再插入图片。")
        #expect(!FileManager.default.fileExists(atPath: environment.workspaceURL.appendingPathComponent("assets").path))
    }

    @Test("单文件另存不覆盖已存在文件，失败时保留当前标签和恢复稿")
    func standaloneSaveAsRefusesExistingDestination() throws {
        let environment = try FileOpeningTestEnvironment()
        defer { environment.cleanUp() }
        let original = try environment.createFile(at: "Standalone/原稿.md", text: "原稿")
        let existing = try environment.createFile(at: "Elsewhere/已有.md", text: "不能覆盖")
        let model = environment.makeModel()
        model.handleOpenURL(original)
        let tabID = try #require(model.selectedTabID)
        model.updateText("未保存稿件", for: tabID)

        #expect(!model.saveTabAs(tabID: tabID, to: existing))

        #expect(model.alertMessage == "目标文件已存在，没有覆盖。")
        #expect(model.tabs.first { $0.id == tabID }?.url == original)
        #expect(model.tabs.first { $0.id == tabID }?.isDirty == true)
        #expect(try String(contentsOf: existing, encoding: .utf8) == "不能覆盖")
        #expect(try environment.recoveryStore.load(sourcePath: original.path)?.text == "未保存稿件")
    }

    @Test("跨目录另存失去目标写权限时保留旧标签、正文和恢复稿")
    func crossDirectorySaveAsPreservesDraftWhenDestinationIsReadOnly() throws {
        let environment = try FileOpeningTestEnvironment()
        defer { environment.cleanUp() }
        let original = try environment.createFile(at: "Workspace/原稿.md", text: "磁盘原稿")
        let destinationDirectory = environment.rootURL.appendingPathComponent("ReadOnly", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: destinationDirectory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destinationDirectory.path)
        }
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: original))
        let tabID = try #require(model.selectedTabID)
        model.updateText("不能丢失的未保存正文", for: tabID)
        let destination = destinationDirectory.appendingPathComponent("另存.md")

        #expect(!model.saveTabAs(tabID: tabID, to: destination))

        #expect(model.alertMessage == "无法另存稿件，本地恢复稿仍保留。")
        #expect(model.tabs.first { $0.id == tabID }?.url == original)
        #expect(model.tabs.first { $0.id == tabID }?.isDirty == true)
        #expect(model.text(for: tabID) == "不能丢失的未保存正文")
        #expect(try environment.recoveryStore.load(sourcePath: original.path)?.text == "不能丢失的未保存正文")
        #expect(try String(contentsOf: original, encoding: .utf8) == "磁盘原稿")
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("已编辑单文件打开其父目录时先使用本次授权保存")
    func openingStandaloneParentFolderUsesNewAuthorizationBeforeSaving() throws {
        let environment = try FileOpeningTestEnvironment()
        defer { environment.cleanUp() }
        let original = try environment.createFile(at: "Standalone/原稿.md", text: "磁盘原稿")
        let parent = original.deletingLastPathComponent()
        var folderAccessible = false
        var accessBalance = 0
        let bookmarkClient = WorkspaceBookmarkClient(
            create: { _ in
                guard folderAccessible else { throw CocoaError(.fileReadNoPermission) }
                return Data("test-bookmark".utf8)
            },
            resolve: { _ in (url: parent, isStale: false) },
            startAccessing: { _ in
                folderAccessible = true
                accessBalance += 1
                return true
            },
            stopAccessing: { _ in accessBalance -= 1 }
        )
        let model = environment.makeModel(bookmarkClient: bookmarkClient)
        model.handleOpenURL(original)
        let tabID = try #require(model.selectedTabID)
        model.updateText("本次授权后保存的正文", for: tabID)
        #expect(model.selectedFileNeedsFolderAccess)

        #expect(model.openWorkspace(parent))

        #expect(model.workspaceURL == parent)
        #expect(model.fileFolderAuthorizationRequiredPaths.isEmpty)
        #expect(model.alertMessage == nil)
        #expect(try String(contentsOf: original, encoding: .utf8) == "本次授权后保存的正文")
        #expect(try environment.recoveryStore.load(sourcePath: original.path)?.text == "本次授权后保存的正文")
        #expect(accessBalance == 1)
    }

    @Test("取消冲突副本目标目录授权时保留冲突、正文、磁盘与安全记录")
    func cancellingConflictCopyFolderAuthorizationChangesNothing() throws {
        let environment = try FileOpeningTestEnvironment()
        defer { environment.cleanUp() }
        let original = try environment.createFile(at: "Workspace/冲突.md", text: "原稿")
        let destination = environment.rootURL.appendingPathComponent("Elsewhere/冲突副本.md")
        let destinationFolder = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        var requestedFolder: URL?
        let bookmarkClient = WorkspaceBookmarkClient(
            create: { url in
                if url == destinationFolder { throw CocoaError(.fileReadNoPermission) }
                return Data("test-bookmark".utf8)
            },
            resolve: { _ in (url: environment.workspaceURL, isStale: false) },
            startAccessing: { _ in true },
            stopAccessing: { _ in }
        )
        let model = environment.makeModel(bookmarkClient: bookmarkClient, folderAccessPrompt: { directory in
            requestedFolder = directory
            return nil
        })
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: original))
        let tabID = try #require(model.selectedTabID)
        model.updateText("我的稿件", for: tabID)
        try Data("外部稿件".utf8).write(to: original, options: .atomic)
        model.saveSelectedNow()
        let conflict = try #require(model.conflict)
        let recoveryBefore = try environment.recoveryStore.load(sourcePath: original.path)
        let versionsBefore = try environment.versionStore.versions(sourcePath: original.path)

        #expect(!model.saveMyVersionAs(conflictID: conflict.id, to: destination))

        #expect(requestedFolder == destinationFolder)
        #expect(model.conflict?.id == conflict.id)
        #expect(model.tabs.first { $0.id == tabID }?.isDirty == true)
        #expect(model.text(for: tabID) == "我的稿件")
        #expect(try String(contentsOf: original, encoding: .utf8) == "外部稿件")
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try environment.recoveryStore.load(sourcePath: original.path) == recoveryBefore)
        #expect(try environment.versionStore.versions(sourcePath: original.path) == versionsBefore)
    }

    @Test("冲突副本先授权目标父目录再原子另存，完成后释放临时访问")
    func conflictCopyUsesDestinationFolderAuthorization() throws {
        let environment = try FileOpeningTestEnvironment()
        defer { environment.cleanUp() }
        let original = try environment.createFile(at: "Workspace/冲突.md", text: "原稿")
        let destination = environment.rootURL.appendingPathComponent("Elsewhere/冲突副本.md")
        let destinationFolder = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        var destinationAccessible = false
        var destinationAccessBalance = 0
        let bookmarkClient = WorkspaceBookmarkClient(
            create: { url in
                if url == destinationFolder, !destinationAccessible { throw CocoaError(.fileReadNoPermission) }
                return Data("test-bookmark".utf8)
            },
            resolve: { _ in (url: environment.workspaceURL, isStale: false) },
            startAccessing: { url in
                if url == destinationFolder {
                    destinationAccessible = true
                    destinationAccessBalance += 1
                }
                return true
            },
            stopAccessing: { url in
                if url == destinationFolder { destinationAccessBalance -= 1 }
            }
        )
        let model = environment.makeModel(bookmarkClient: bookmarkClient, folderAccessPrompt: { $0 })
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: original))
        let tabID = try #require(model.selectedTabID)
        model.updateText("我的稿件", for: tabID)
        try Data("外部稿件".utf8).write(to: original, options: .atomic)
        model.saveSelectedNow()
        let conflict = try #require(model.conflict)

        #expect(model.saveMyVersionAs(conflictID: conflict.id, to: destination))

        #expect(try String(contentsOf: destination, encoding: .utf8) == "我的稿件")
        #expect(try String(contentsOf: original, encoding: .utf8) == "外部稿件")
        #expect(model.conflict == nil)
        #expect(model.text(for: tabID) == "外部稿件")
        #expect(destinationAccessBalance == 0)
    }
}

private struct FileOpeningTestEnvironment {
    let rootURL: URL
    let workspaceURL: URL
    let applicationSupportURL: URL
    let defaultsSuiteName: String
    let userDefaults: UserDefaults

    init() throws {
        let identifier = UUID().uuidString
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("KuaidaoFileOpeningTests-\(identifier)", isDirectory: true)
        workspaceURL = rootURL.appendingPathComponent("Workspace", isDirectory: true)
        applicationSupportURL = rootURL.appendingPathComponent("ApplicationSupport", isDirectory: true)
        defaultsSuiteName = "KuaidaoFileOpeningTests.\(identifier)"
        userDefaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
        try FileManager.default.createDirectory(at: workspaceURL, withIntermediateDirectories: true)
    }

    var recoveryStore: RecoveryStore {
        RecoveryStore(rootURL: applicationSupportURL.appendingPathComponent("Recovery", isDirectory: true))
    }

    var versionStore: VersionStore {
        VersionStore(rootURL: applicationSupportURL.appendingPathComponent("Versions", isDirectory: true))
    }

    @MainActor
    func makeModel(
        bookmarkClient: WorkspaceBookmarkClient = .live,
        folderAccessPrompt: ((URL) -> URL?)? = nil
    ) -> AppModel {
        AppModel(
            applicationSupport: applicationSupportURL,
            userDefaults: userDefaults,
            restorePreviousWorkspace: false,
            monitorExternalChanges: false,
            workspaceBookmarkClient: bookmarkClient,
            documentFolderAccessPrompt: folderAccessPrompt
        )
    }

    func createFile(at relativePath: String, text: String) throws -> URL {
        let url = rootURL.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func cleanUp() {
        userDefaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: rootURL)
    }
}
