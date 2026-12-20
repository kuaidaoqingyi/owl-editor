import AppKit
import Combine
import Foundation
import KuaidaoCore
import Testing
@testable import KuaidaoEditor

@Suite("工作流验收回归", .serialized)
@MainActor
struct WorkflowAcceptanceTests {
    @Test("恢复旧版本前保留当前版本，且可以反向再恢复")
    func restoredVersionCanBeSavedReopenedAndReversed() throws {
        let environment = try WorkflowAcceptanceEnvironment()
        defer { environment.cleanUp() }

        let fileURL = try environment.createMarkdownFile(named: "version.md", text: "初始版本")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)

        model.createManualVersion()
        let initialVersion = try #require(environment.versionStore
            .versions(sourcePath: fileURL.path)
            .first { $0.reason == .manual && $0.text == "初始版本" })
        model.updateText("当前版本", for: tabID)
        model.saveSelectedNow()

        model.restoreVersion(initialVersion, tabID: tabID)

        #expect(model.text(for: tabID) == "初始版本")
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == true)
        #expect(try environment.recoveryStore.load(sourcePath: fileURL.path)?.text == "初始版本")
        let versionBeforeRestore = try #require(environment.versionStore
            .versions(sourcePath: fileURL.path)
            .first { $0.reason == .beforeRestore && $0.text == "当前版本" })

        model.saveSelectedNow()
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "初始版本")

        let reopened = environment.makeModel()
        #expect(reopened.openWorkspace(environment.workspaceURL))
        reopened.openFile(WorkspaceFile(url: fileURL))
        let reopenedTabID = try #require(reopened.selectedTabID)
        #expect(reopened.text(for: reopenedTabID) == "初始版本")
        #expect(reopened.conflict == nil)

        reopened.restoreVersion(versionBeforeRestore, tabID: reopenedTabID)
        reopened.saveSelectedNow()
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "当前版本")
        #expect(try environment.versionStore.versions(sourcePath: fileURL.path).contains {
            $0.reason == .beforeRestore && $0.text == "初始版本"
        })

        let reopenedAgain = environment.makeModel()
        #expect(reopenedAgain.openWorkspace(environment.workspaceURL))
        reopenedAgain.openFile(WorkspaceFile(url: fileURL))
        let finalTabID = try #require(reopenedAgain.selectedTabID)
        #expect(reopenedAgain.text(for: finalTabID) == "当前版本")
        #expect(reopenedAgain.conflict == nil)
    }

    @Test("我的版本另存不覆盖任何原文，重启后两份都可重开")
    func conflictingVersionCanBeSavedAsWithoutOverwriting() throws {
        let environment = try WorkflowAcceptanceEnvironment()
        defer { environment.cleanUp() }

        let sourceURL = try environment.createMarkdownFile(named: "source.md", text: "磁盘 A")
        let occupiedURL = try environment.createMarkdownFile(named: "occupied.md", text: "不可覆盖")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: sourceURL))
        let tabID = try #require(model.selectedTabID)
        model.updateText("我的 B", for: tabID)
        try Data("外部 C".utf8).write(to: sourceURL, options: .atomic)
        model.saveSelectedNow()
        let initialConflict = try #require(model.conflict)

        #expect(!model.saveMyVersionAs(conflictID: initialConflict.id, to: occupiedURL))
        #expect(try String(contentsOf: occupiedURL, encoding: .utf8) == "不可覆盖")
        #expect(model.conflict?.id == initialConflict.id)
        #expect(model.text(for: tabID) == "我的 B")

        let copyURL = environment.workspaceURL.appendingPathComponent("source-冲突副本.md")
        #expect(model.saveMyVersionAs(conflictID: initialConflict.id, to: copyURL))

        #expect(try String(contentsOf: sourceURL, encoding: .utf8) == "外部 C")
        #expect(try String(contentsOf: copyURL, encoding: .utf8) == "我的 B")
        #expect(model.conflict == nil)
        #expect(model.text(for: tabID) == "外部 C")
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == false)
        #expect(try environment.recoveryStore.load(sourcePath: sourceURL.path)?.text == "外部 C")

        let relaunched = environment.makeModel()
        #expect(relaunched.openWorkspace(environment.workspaceURL))
        relaunched.openFile(WorkspaceFile(url: sourceURL))
        let sourceTabID = try #require(relaunched.selectedTabID)
        #expect(relaunched.text(for: sourceTabID) == "外部 C")
        #expect(relaunched.conflict == nil)
        relaunched.openFile(WorkspaceFile(url: copyURL))
        let copyTabID = try #require(relaunched.selectedTabID)
        #expect(relaunched.text(for: copyTabID) == "我的 B")
        #expect(relaunched.conflict == nil)
    }

    @Test("富文本复制同时写入纯文本和语义 HTML")
    func richTextClipboardContainsPlainTextAndHTML() throws {
        let environment = try WorkflowAcceptanceEnvironment()
        defer { environment.cleanUp() }

        let markdown = """
        # 标题

        正文 **粗体** 和 [链接](https://example.com?a=1&b=2)。

        - 第一项
        - 第二项
        """
        let fileURL = try environment.createMarkdownFile(named: "clipboard.md", text: markdown)
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        model.copyRichTextToClipboard(pasteboard: pasteboard)

        #expect(pasteboard.types?.contains(.string) == true)
        #expect(pasteboard.types?.contains(.html) == true)
        let plainText = try #require(pasteboard.string(forType: .string))
        let htmlData = try #require(pasteboard.data(forType: .html))
        let html = try #require(String(data: htmlData, encoding: .utf8))
        #expect(plainText.contains("标题"))
        #expect(plainText.contains("粗体"))
        #expect(plainText.contains("• 第一项"))
        #expect(plainText.contains("链接"))
        #expect(html.contains("<h1>标题</h1>"))
        #expect(html.contains("<strong>粗体</strong>"))
        #expect(html.contains("<ul><li>"))
        #expect(html.contains("href=\"https://example.com?a=1&amp;b=2\""))
    }

    // Regression: ISSUE-008 — 测试重建模型时曾手动重开工作区，绕过生产书签恢复入口。
    // Found by /qa on 2026-08-13.
    // Report: .gstack/qa-reports/qa-report-kuaidao-workspace-bookmark-2026-08-13.md
    @Test("重建工作区会恢复多标签、选中标签和各自光标")
    func workspaceSessionRestoresTabsSelectionAndCursors() async throws {
        let environment = try WorkflowAcceptanceEnvironment()
        defer { environment.cleanUp() }

        let firstURL = try environment.createMarkdownFile(named: "a.md", text: "abcdef")
        let secondURL = try environment.createMarkdownFile(named: "b.md", text: "123456789")
        let bookmarkData = Data("workspace-bookmark".utf8)
        let savingBookmarkClient = WorkspaceBookmarkClient(
            create: { _ in bookmarkData },
            resolve: { _ in (url: environment.workspaceURL, isStale: false) },
            startAccessing: { _ in false },
            stopAccessing: { _ in }
        )
        let model = environment.makeModel(workspaceBookmarkClient: savingBookmarkClient)
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: firstURL))
        let firstTabID = try #require(model.selectedTabID)
        model.updateSelection(NSRange(location: 2, length: 1), for: firstTabID)
        model.openFile(WorkspaceFile(url: secondURL))
        let secondTabID = try #require(model.selectedTabID)
        model.updateSelection(NSRange(location: 7, length: 0), for: secondTabID)
        #expect(await waitUntil {
            guard let data = environment.userDefaults.data(forKey: "lastWorkspaceSession") else { return false }
            return String(decoding: data, as: UTF8.self).contains("\"location\":7")
        })
        let sessionData = try #require(environment.userDefaults.data(forKey: "lastWorkspaceSession"))
        let sessionJSON = try #require(String(data: sessionData, encoding: .utf8))
        #expect(sessionJSON.contains("\"location\":2"))
        #expect(sessionJSON.contains("\"location\":7"))

        var restoredBookmarkData: Data?
        var startAccessCount = 0
        let restoringBookmarkClient = WorkspaceBookmarkClient(
            create: { _ in bookmarkData },
            resolve: { data in
                restoredBookmarkData = data
                return (url: environment.workspaceURL, isStale: false)
            },
            startAccessing: { _ in
                startAccessCount += 1
                return true
            },
            stopAccessing: { _ in }
        )
        let treeLoader = ControlledWorkspaceTreeLoader()
        let relaunched = environment.makeModel(
            restorePreviousWorkspace: true,
            workspaceBookmarkClient: restoringBookmarkClient,
            workspaceTreeLoader: WorkspaceTreeLoader { url in
                await treeLoader.load(url)
            }
        )

        #expect(restoredBookmarkData == bookmarkData)
        #expect(startAccessCount == 1)
        #expect(relaunched.workspaceURL?.standardizedFileURL == environment.workspaceURL.standardizedFileURL)
        #expect(relaunched.fileTree.isEmpty)
        #expect(relaunched.tabs.isEmpty)
        #expect(await waitUntil { relaunched.tabs.count == 2 })
        #expect(relaunched.tabs.map(\.url) == [firstURL, secondURL])
        let restoredFirst = try #require(relaunched.tabs.first {
            $0.url.standardizedFileURL == firstURL.standardizedFileURL
        })
        let restoredSecond = try #require(relaunched.tabs.first {
            $0.url.standardizedFileURL == secondURL.standardizedFileURL
        })
        #expect(restoredFirst.selection == NSRange(location: 2, length: 1))
        #expect(restoredSecond.selection == NSRange(location: 7, length: 0))
        #expect(relaunched.selectedTabID == restoredSecond.id)

        #expect(await waitUntil { await treeLoader.requestCount == 1 })
        let requestID = try #require(await treeLoader.pendingRequestIDs().first)
        await treeLoader.resume(
            requestID,
            with: workspaceSnapshot(markdownURLs: [firstURL, secondURL])
        )
        #expect(await waitUntil {
            relaunched.fileTree.contains { $0.url.standardizedFileURL == firstURL.standardizedFileURL }
                && relaunched.fileTree.contains {
                    $0.url.standardizedFileURL == secondURL.standardizedFileURL
                }
        })
    }

    @Test("过期工作区书签恢复后会重写")
    func staleWorkspaceBookmarkIsRewrittenAfterRestore() throws {
        let environment = try WorkflowAcceptanceEnvironment()
        defer { environment.cleanUp() }

        let staleData = Data("stale-workspace-bookmark".utf8)
        let refreshedData = Data("refreshed-workspace-bookmark".utf8)
        environment.userDefaults.set(staleData, forKey: "lastWorkspaceBookmark")
        var createdURL: URL?
        var startAccessCount = 0
        let bookmarkClient = WorkspaceBookmarkClient(
            create: { url in
                createdURL = url
                return refreshedData
            },
            resolve: { data in
                #expect(data == staleData)
                return (url: environment.workspaceURL, isStale: true)
            },
            startAccessing: { _ in
                startAccessCount += 1
                return true
            },
            stopAccessing: { _ in }
        )

        let restored = environment.makeModel(
            restorePreviousWorkspace: true,
            workspaceBookmarkClient: bookmarkClient
        )

        #expect(restored.workspaceURL?.standardizedFileURL == environment.workspaceURL.standardizedFileURL)
        #expect(createdURL?.standardizedFileURL == environment.workspaceURL.standardizedFileURL)
        #expect(environment.userDefaults.data(forKey: "lastWorkspaceBookmark") == refreshedData)
        #expect(startAccessCount == 1)
    }

    @Test("书签解析失败或授权失败时不恢复工作区")
    func failedWorkspaceBookmarkDoesNotRestoreWorkspace() throws {
        let environment = try WorkflowAcceptanceEnvironment()
        defer { environment.cleanUp() }

        let bookmarkData = Data("workspace-bookmark".utf8)
        environment.userDefaults.set(bookmarkData, forKey: "lastWorkspaceBookmark")
        let throwingClient = WorkspaceBookmarkClient(
            create: { _ in bookmarkData },
            resolve: { _ in throw CocoaError(.fileReadCorruptFile) },
            startAccessing: { _ in true },
            stopAccessing: { _ in }
        )

        let unresolved = environment.makeModel(
            restorePreviousWorkspace: true,
            workspaceBookmarkClient: throwingClient
        )

        #expect(unresolved.workspaceURL == nil)
        #expect(environment.userDefaults.data(forKey: "lastWorkspaceBookmark") == nil)

        environment.userDefaults.set(bookmarkData, forKey: "lastWorkspaceBookmark")
        var startAccessCount = 0
        let deniedClient = WorkspaceBookmarkClient(
            create: { _ in bookmarkData },
            resolve: { _ in (url: environment.workspaceURL, isStale: false) },
            startAccessing: { _ in
                startAccessCount += 1
                return false
            },
            stopAccessing: { _ in }
        )

        let denied = environment.makeModel(
            restorePreviousWorkspace: true,
            workspaceBookmarkClient: deniedClient
        )

        #expect(startAccessCount == 1)
        #expect(denied.workspaceURL == nil)
        #expect(denied.fileTree.isEmpty)
        #expect(denied.tabs.isEmpty)
        #expect(environment.userDefaults.data(forKey: "lastWorkspaceBookmark") == bookmarkData)
    }

    @Test("资源管理器切换文件夹前先安全保存当前稿件")
    func resourceExplorerSavesBeforeSwitchingFolders() async throws {
        let environment = try WorkflowAcceptanceEnvironment()
        defer { environment.cleanUp() }

        let currentFile = try environment.createMarkdownFile(
            named: "current.md",
            text: "切换前"
        )
        let otherWorkspace = environment.rootURL
            .appendingPathComponent("OtherWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(
            at: otherWorkspace,
            withIntermediateDirectories: true
        )
        let otherFile = otherWorkspace.appendingPathComponent("found.md")
        try Data("电脑里的另一篇稿件".utf8).write(to: otherFile)

        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: currentFile))
        let tabID = try #require(model.selectedTabID)
        model.updateText("切换前已保存", for: tabID)

        #expect(model.openWorkspace(otherWorkspace))
        #expect(try String(contentsOf: currentFile, encoding: .utf8) == "切换前已保存")
        #expect(model.workspaceURL?.standardizedFileURL == otherWorkspace.standardizedFileURL)
        #expect(model.tabs.isEmpty)
        #expect(model.selectedTabID == nil)
        #expect(await waitUntil {
            model.fileTree.contains {
                $0.url.standardizedFileURL == otherFile.standardizedFileURL
                    && $0.kind == .markdown
            }
        })
        #expect(try environment.recoveryStore.load(sourcePath: currentFile.path)?.text
            == "切换前已保存")
    }

    @Test("资源树扫描等待时主线程仍可响应")
    func workspaceTreeScanDoesNotBlockMainActor() async throws {
        let environment = try WorkflowAcceptanceEnvironment()
        defer { environment.cleanUp() }
        let treeLoader = ControlledWorkspaceTreeLoader()
        let model = environment.makeModel(
            workspaceTreeLoader: WorkspaceTreeLoader { url in
                await treeLoader.load(url)
            }
        )

        #expect(model.openWorkspace(environment.workspaceURL))
        #expect(await waitUntil { await treeLoader.requestCount == 1 })
        #expect(model.fileTree.isEmpty)

        model.alertMessage = "MainActor 仍可响应"
        await Task.yield()
        #expect(model.alertMessage == "MainActor 仍可响应")

        let requestID = try #require(await treeLoader.pendingRequestIDs().first)
        await treeLoader.resume(requestID, with: workspaceSnapshot(markdownURLs: []))
        #expect(await waitUntil { await treeLoader.pendingRequestIDs().isEmpty })
    }

    @Test("切换工作区立即清空旧树且忽略迟到结果")
    func switchingWorkspaceClearsOldTreeAndIgnoresLateResult() async throws {
        let environment = try WorkflowAcceptanceEnvironment()
        defer { environment.cleanUp() }
        let firstURL = try environment.createMarkdownFile(named: "a.md", text: "A")
        let otherWorkspace = environment.rootURL.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: otherWorkspace, withIntermediateDirectories: true)
        let secondURL = otherWorkspace.appendingPathComponent("b.md")
        try Data("B".utf8).write(to: secondURL)

        let treeLoader = ControlledWorkspaceTreeLoader()
        let model = environment.makeModel(
            workspaceTreeLoader: WorkspaceTreeLoader { url in
                await treeLoader.load(url)
            }
        )

        #expect(model.openWorkspace(environment.workspaceURL))
        #expect(await waitUntil { await treeLoader.requestCount == 1 })
        let initialRequest = try #require(await treeLoader.pendingRequestIDs().first)
        await treeLoader.resume(initialRequest, with: workspaceSnapshot(markdownURLs: [firstURL]))
        #expect(await waitUntil { model.fileTree.map(\.url) == [firstURL] })

        model.reloadFileTree()
        #expect(await waitUntil { await treeLoader.requestCount == 2 })
        let staleRequest = try #require(await treeLoader.pendingRequestIDs(for: environment.workspaceURL).first)

        #expect(model.openWorkspace(otherWorkspace))
        #expect(model.workspaceURL?.standardizedFileURL == otherWorkspace.standardizedFileURL)
        #expect(model.files.isEmpty)
        #expect(model.fileTree.isEmpty)
        #expect(await waitUntil { await treeLoader.requestCount == 3 })

        await treeLoader.resume(staleRequest, with: workspaceSnapshot(markdownURLs: [firstURL]))
        await Task.yield()
        #expect(model.files.isEmpty)
        #expect(model.fileTree.isEmpty)

        let currentRequest = try #require(await treeLoader.pendingRequestIDs(for: otherWorkspace).first)
        await treeLoader.resume(currentRequest, with: workspaceSnapshot(markdownURLs: [secondURL]))
        #expect(await waitUntil { model.fileTree.map(\.url) == [secondURL] })
    }

    @Test("轮询会合并进行中扫描并受自动刷新节流")
    func pollingCoalescesPendingScanAndThrottlesRefresh() async throws {
        let environment = try WorkflowAcceptanceEnvironment()
        defer { environment.cleanUp() }
        let fileURL = try environment.createMarkdownFile(named: "a.md", text: "A")
        let treeLoader = ControlledWorkspaceTreeLoader()
        let model = environment.makeModel(
            workspaceTreeLoader: WorkspaceTreeLoader { url in
                await treeLoader.load(url)
            }
        )

        #expect(model.openWorkspace(environment.workspaceURL))
        #expect(await waitUntil { await treeLoader.requestCount == 1 })
        model.pollExternalChanges()
        model.pollExternalChanges()
        await Task.yield()
        #expect(await treeLoader.requestCount == 1)

        let initialRequest = try #require(await treeLoader.pendingRequestIDs().first)
        await treeLoader.resume(initialRequest, with: workspaceSnapshot(markdownURLs: [fileURL]))
        #expect(await waitUntil { model.fileTree.map(\.url) == [fileURL] })

        model.pollExternalChanges()
        model.pollExternalChanges()
        await Task.yield()
        #expect(await treeLoader.requestCount == 1)

        model.reloadFileTree()
        #expect(await waitUntil { await treeLoader.requestCount == 2 })
        model.reloadFileTree()
        model.reloadFileTree()
        model.pollExternalChanges()
        await Task.yield()
        #expect(await treeLoader.requestCount == 2)

        let forcedRequest = try #require(await treeLoader.pendingRequestIDs().first)
        await treeLoader.resume(forcedRequest, with: workspaceSnapshot(markdownURLs: [fileURL]))
        #expect(await waitUntil { await treeLoader.requestCount == 3 })
        #expect(await treeLoader.pendingRequestIDs().count == 1)
        let coalescedRequest = try #require(await treeLoader.pendingRequestIDs().first)
        await treeLoader.resume(coalescedRequest, with: workspaceSnapshot(markdownURLs: [fileURL]))
        #expect(await waitUntil { await treeLoader.pendingRequestIDs().isEmpty })
    }

    @Test("自动刷新节流从扫描完成时计算")
    func pollingThrottleStartsWhenScanCompletes() async throws {
        let environment = try WorkflowAcceptanceEnvironment()
        defer { environment.cleanUp() }
        let fileURL = try environment.createMarkdownFile(named: "a.md", text: "A")
        let treeLoader = ControlledWorkspaceTreeLoader()
        var currentDate = Date(timeIntervalSinceReferenceDate: 100)
        let model = environment.makeModel(
            workspaceTreeLoader: WorkspaceTreeLoader { url in
                await treeLoader.load(url)
            },
            workspaceTreeCurrentDate: { currentDate }
        )

        #expect(model.openWorkspace(environment.workspaceURL))
        #expect(await waitUntil { await treeLoader.requestCount == 1 })
        currentDate.addTimeInterval(31)

        let initialRequest = try #require(await treeLoader.pendingRequestIDs().first)
        await treeLoader.resume(initialRequest, with: workspaceSnapshot(markdownURLs: [fileURL]))
        #expect(await waitUntil { model.fileTree.map(\.url) == [fileURL] })

        model.pollExternalChanges()
        await Task.yield()
        #expect(await treeLoader.requestCount == 1)

        currentDate.addTimeInterval(30)
        model.pollExternalChanges()
        #expect(await waitUntil { await treeLoader.requestCount == 2 })
        let refreshedRequest = try #require(await treeLoader.pendingRequestIDs().first)
        await treeLoader.resume(refreshedRequest, with: workspaceSnapshot(markdownURLs: [fileURL]))
        #expect(await waitUntil { await treeLoader.pendingRequestIDs().isEmpty })
    }

    @Test("相同签名的资源树不重复发布")
    func unchangedWorkspaceTreeSnapshotIsNotRepublished() async throws {
        let environment = try WorkflowAcceptanceEnvironment()
        defer { environment.cleanUp() }
        let fileURL = try environment.createMarkdownFile(named: "a.md", text: "A")
        let treeLoader = ControlledWorkspaceTreeLoader()
        let model = environment.makeModel(
            workspaceTreeLoader: WorkspaceTreeLoader { url in
                await treeLoader.load(url)
            }
        )
        var publicationCount = 0
        let cancellable = model.$fileTree.dropFirst().sink { _ in
            publicationCount += 1
        }
        defer { cancellable.cancel() }

        #expect(model.openWorkspace(environment.workspaceURL))
        #expect(await waitUntil { await treeLoader.requestCount == 1 })
        let initialRequest = try #require(await treeLoader.pendingRequestIDs().first)
        await treeLoader.resume(initialRequest, with: workspaceSnapshot(markdownURLs: [fileURL]))
        #expect(await waitUntil { model.fileTree.map(\.url) == [fileURL] })
        let initialPublicationCount = publicationCount

        model.reloadFileTree()
        #expect(await waitUntil { await treeLoader.requestCount == 2 })
        let unchangedRequest = try #require(await treeLoader.pendingRequestIDs().first)
        await treeLoader.resume(unchangedRequest, with: workspaceSnapshot(markdownURLs: [fileURL]))
        #expect(await waitUntil { await treeLoader.pendingRequestIDs().isEmpty })
        await Task.yield()

        #expect(publicationCount == initialPublicationCount)
    }
    @Test("外部同目录改名后跟随原文件，继续保留光标、历史和保存能力")
    func followsConfirmedLocalRename() async throws {
        let env = try WorkflowAcceptanceEnvironment()
        defer { env.cleanUp() }
        let old = try env.createMarkdownFile(named: "1219.md", text: "已经写到这里")
        let new = env.workspaceURL.appendingPathComponent("1219 新标题.md")
        let model = AppModel(applicationSupport: env.applicationSupportURL,
                             userDefaults: env.userDefaults, restorePreviousWorkspace: false)
        #expect(model.openWorkspace(env.workspaceURL))
        model.openFile(WorkspaceFile(url: old))
        let id = try #require(model.selectedTabID)
        model.updateSelection(NSRange(location: 4, length: 0), for: id)
        model.createManualVersion()
        try FileManager.default.moveItem(at: old, to: new)
        #expect(await waitUntil { model.tabs.first?.url == new })
        #expect(model.selectedTabID == id)
        #expect(model.selection(for: id).location == 4)
        #expect(try VersionStore(rootURL: env.versionsURL).versions(sourcePath: new.path).contains { $0.reason == .manual })
        model.updateText("改名后接着写", for: id)
        model.saveSelectedNow()
        #expect(try String(contentsOf: new, encoding: .utf8) == "改名后接着写")
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }

    @Test("连续两次外部原子替换都通知，中文组字期间延后检查")
    func eventMonitorReattachesAfterReplacement() async throws {
        let env = try WorkflowAcceptanceEnvironment()
        defer { env.cleanUp() }
        let file = try env.createMarkdownFile(named: "日更.md", text: "最初")
        let model = AppModel(applicationSupport: env.applicationSupportURL,
                             userDefaults: env.userDefaults, restorePreviousWorkspace: false)
        model.openFile(WorkspaceFile(url: file))
        let id = try #require(model.selectedTabID)
        try Data("改了一句".utf8).write(to: file, options: .atomic)
        #expect(await waitUntil { model.text(for: id) == "改了一句" })
        model.setComposition(true, for: id)
        try Data("又改一句".utf8).write(to: file, options: .atomic)
        try await Task.sleep(for: .milliseconds(180))
        #expect(model.text(for: id) == "改了一句")
        model.setComposition(false, for: id)
        #expect(await waitUntil { model.text(for: id) == "又改一句" })
        #expect(model.conflict == nil)
    }

    @Test("外部移到工作区以外时保留恢复稿，不跟随也不重复写")
    func unresolvedMoveDoesNotKeepWritingDraft() async throws {
        let env = try WorkflowAcceptanceEnvironment()
        defer { env.cleanUp() }
        let file = try env.createMarkdownFile(named: "在写.md", text: "草稿")
        let destination = env.rootURL.appendingPathComponent("外面.md")
        let model = AppModel(applicationSupport: env.applicationSupportURL,
                             userDefaults: env.userDefaults, restorePreviousWorkspace: false)
        #expect(model.openWorkspace(env.workspaceURL))
        model.openFile(WorkspaceFile(url: file))
        try FileManager.default.moveItem(at: file, to: destination)
        #expect(await waitUntil { model.tabs.first?.isDirty == true })
        #expect(model.tabs.first?.url == file)
        let draftFiles = try FileManager.default.contentsOfDirectory(at: env.recoveryURL, includingPropertiesForKeys: nil)
        let recovery = try #require(draftFiles.first { $0.pathExtension == "json" })
        let fingerprint = try DiskFingerprint.make(for: recovery)
        try await Task.sleep(for: .milliseconds(15))
        model.pollExternalChanges()
        #expect(try DiskFingerprint.make(for: recovery) == fingerprint)
        #expect(try String(contentsOf: destination, encoding: .utf8) == "草稿")
    }

    @Test("恢复时显式打开优先，切换目录后旧标签不会回来")
    func finderOpenWinsDuringRestoration() async throws {
        let env = try WorkflowAcceptanceEnvironment()
        defer { env.cleanUp() }
        let first = try env.createMarkdownFile(named: "一.md", text: "一")
        let second = try env.createMarkdownFile(named: "二.md", text: "二")
        let explicit = try env.createMarkdownFile(named: "目标.md", text: "目标")
        let client = WorkspaceBookmarkClient(create: { _ in Data("test".utf8) },
            resolve: { _ in (env.workspaceURL, false) }, startAccessing: { _ in true }, stopAccessing: { _ in })
        let original = env.makeModel(workspaceBookmarkClient: client)
        #expect(original.openWorkspace(env.workspaceURL))
        original.openFile(WorkspaceFile(url: first))
        original.openFile(WorkspaceFile(url: second))
        let model = env.makeModel(restorePreviousWorkspace: true, workspaceBookmarkClient: client)
        model.handleOpenURL(explicit)
        #expect(await waitUntil { model.tabs.count == 3 })
        #expect(model.tabs.first(where: { $0.id == model.selectedTabID })?.url == explicit)
        let relaunched = env.makeModel(restorePreviousWorkspace: true, workspaceBookmarkClient: client)
        let other = env.rootURL.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(relaunched.openWorkspace(other))
        try await Task.sleep(for: .milliseconds(80))
        #expect(relaunched.tabs.isEmpty)
        #expect(relaunched.workspaceURL == other)
    }

}

private struct WorkflowAcceptanceEnvironment {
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
            .appendingPathComponent("KuaidaoWorkflowAcceptance-" + identifier, isDirectory: true)
        workspaceURL = rootURL.appendingPathComponent("Workspace", isDirectory: true)
        applicationSupportURL = rootURL.appendingPathComponent("ApplicationSupport", isDirectory: true)
        recoveryURL = applicationSupportURL.appendingPathComponent("Recovery", isDirectory: true)
        versionsURL = applicationSupportURL.appendingPathComponent("Versions", isDirectory: true)
        defaultsSuiteName = "KuaidaoWorkflowAcceptance." + identifier
        userDefaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
        try FileManager.default.createDirectory(
            at: workspaceURL,
            withIntermediateDirectories: true
        )
    }

    var recoveryStore: RecoveryStore {
        RecoveryStore(rootURL: recoveryURL)
    }

    var versionStore: VersionStore {
        VersionStore(rootURL: versionsURL)
    }

    @MainActor
    func makeModel(
        restorePreviousWorkspace: Bool = false,
        workspaceBookmarkClient: WorkspaceBookmarkClient = .live,
        workspaceTreeLoader: WorkspaceTreeLoader = .live,
        workspaceTreeCurrentDate: @escaping () -> Date = Date.init
    ) -> AppModel {
        AppModel(
            applicationSupport: applicationSupportURL,
            userDefaults: userDefaults,
            restorePreviousWorkspace: restorePreviousWorkspace,
            monitorExternalChanges: false,
            workspaceBookmarkClient: workspaceBookmarkClient,
            workspaceTreeLoader: workspaceTreeLoader,
            workspaceTreeCurrentDate: workspaceTreeCurrentDate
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

private actor ControlledWorkspaceTreeLoader {
    private struct Request {
        let id: Int
        let url: URL
        let continuation: CheckedContinuation<WorkspaceTreeSnapshot, Never>
    }

    private var requests: [Request] = []
    private(set) var requestCount = 0

    func load(_ url: URL) async -> WorkspaceTreeSnapshot {
        await withCheckedContinuation { continuation in
            requestCount += 1
            requests.append(Request(id: requestCount, url: url.standardizedFileURL, continuation: continuation))
        }
    }

    func pendingRequestIDs(for url: URL? = nil) -> [Int] {
        guard let url else { return requests.map(\.id) }
        let standardizedURL = url.standardizedFileURL
        return requests.filter { $0.url == standardizedURL }.map(\.id)
    }

    func resume(_ id: Int, with snapshot: WorkspaceTreeSnapshot) {
        guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
        let request = requests.remove(at: index)
        request.continuation.resume(returning: snapshot)
    }
}

@MainActor
private func waitUntil(_ condition: @escaping @MainActor () async -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(1))
    while clock.now < deadline {
        if await condition() { return true }
        try? await clock.sleep(for: .milliseconds(1))
    }
    return await condition()
}

private func workspaceSnapshot(markdownURLs: [URL]) -> WorkspaceTreeSnapshot {
    let sortedURLs = markdownURLs.sorted {
        $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
    }
    return WorkspaceTreeSnapshot(
        nodes: sortedURLs.map { WorkspaceNode(url: $0, kind: .markdown, children: nil) },
        files: sortedURLs.map(WorkspaceFile.init(url:))
    )
}
