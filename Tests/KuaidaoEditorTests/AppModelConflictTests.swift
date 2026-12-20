import Foundation
import KuaidaoCore
import Testing
@testable import KuaidaoEditor

@Suite("AppModel 冲突状态回归", .serialized)
@MainActor
struct AppModelConflictTests {
    @Test("打开时外部写入会重试为配对的正文和指纹")
    func openUsesStableDiskSnapshot() throws {
        let environment = try AppModelTestEnvironment()
        defer { environment.cleanUp() }

        let fileURL = try environment.createMarkdownFile(named: "open-race.md", text: "版本 A")
        var didReplace = false
        let model = environment.makeModel(afterDiskDataRead: { url in
            guard url == fileURL, !didReplace else { return }
            didReplace = true
            try? Data("版本 B".utf8).write(to: url, options: .atomic)
        })
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))

        let tab = try #require(model.tabs.first)
        #expect(didReplace)
        #expect(tab.buffer.text == "版本 B")
        #expect(tab.diskFingerprint == (try DiskFingerprint.make(for: fileURL)))

        model.updateText("版本 B 加一字", for: tab.id)
        model.saveSelectedNow()
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "版本 B 加一字")
    }

    @Test("清洁标签载入外部更新前保留当前正文")
    func cleanExternalReloadPreservesCurrentText() throws {
        let environment = try AppModelTestEnvironment()
        defer { environment.cleanUp() }

        let fileURL = try environment.createMarkdownFile(named: "clean-reload.md", text: "初稿")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)

        model.updateText("第一次保存", for: tabID)
        model.saveSelectedNow()
        model.updateText("必须保住的版本", for: tabID)
        model.saveSelectedNow()
        try Data("外部新版".utf8).write(to: fileURL, options: .atomic)

        model.pollExternalChanges()

        #expect(model.text(for: tabID) == "外部新版")
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == false)
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path)?.text == "外部新版")
        let versions = try VersionStore(rootURL: environment.versionsURL)
            .versions(sourcePath: fileURL.path)
        #expect(versions.contains {
            $0.reason == .beforeConflict && $0.text == "必须保住的版本"
        })

        model.updateText("外部新版加一字", for: tabID)
        #expect(try VersionStore(rootURL: environment.versionsURL)
            .versions(sourcePath: fileURL.path).contains {
                $0.text == "必须保住的版本"
            })
    }

    // Regression: ISSUE-006 — 清洁标签的磁盘源失效后可无安全副本关闭或退出。
    // Found by /qa on 2026-08-13.
    // Report: .gstack/qa-reports/qa-report-kuaidao-external-read-safety-2026-08-13.md
    @Test("清洁标签在磁盘外部删除后先写恢复稿再允许退出")
    func cleanExternalDeletionPersistsRecoveryBeforeExit() throws {
        let environment = try AppModelTestEnvironment()
        defer { environment.cleanUp() }

        let originalText = "唯一的内存正文"
        let fileURL = try environment.createMarkdownFile(
            named: "externally-deleted.md",
            text: originalText
        )
        let otherWorkspaceURL = environment.rootURL
            .appendingPathComponent("OtherWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(
            at: otherWorkspaceURL,
            withIntermediateDirectories: true
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        #expect(model.tabs.first { $0.id == tabID }?.isDirty == false)
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path) == nil)

        try FileManager.default.removeItem(at: fileURL)
        model.pollExternalChanges()

        #expect(model.text(for: tabID) == originalText)
        #expect(model.tabs.first { $0.id == tabID }?.isDirty == true)
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path)?.text == originalText)

        model.closeTab(tabID)
        #expect(model.tabs.contains { $0.id == tabID })
        #expect(!model.openWorkspace(otherWorkspaceURL))
        #expect(model.workspaceURL?.standardizedFileURL
            == environment.workspaceURL.standardizedFileURL)

        #expect(model.prepareForTermination())
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path)?.text == originalText)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test("清洁标签的磁盘变非 UTF-8 且恢复失败时禁止丢弃与退出")
    func cleanExternalInvalidUTF8WithoutRecoveryCannotBeDiscarded() throws {
        let environment = try AppModelTestEnvironment(blockRecoveryStore: true)
        defer { environment.cleanUp() }

        let originalText = "必须保留的已打开正文"
        let fileURL = try environment.createMarkdownFile(
            named: "externally-invalid.md",
            text: originalText
        )
        let otherWorkspaceURL = environment.rootURL
            .appendingPathComponent("OtherWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(
            at: otherWorkspaceURL,
            withIntermediateDirectories: true
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        let invalidUTF8 = Data([0xFF, 0xFE, 0x00, 0x61])

        try invalidUTF8.write(to: fileURL, options: .atomic)
        model.pollExternalChanges()

        #expect(model.text(for: tabID) == originalText)
        #expect(model.tabs.first { $0.id == tabID }?.isDirty == true)
        #expect(try Data(contentsOf: fileURL) == invalidUTF8)

        model.closeTab(tabID)
        #expect(model.tabs.contains { $0.id == tabID })
        #expect(!model.openWorkspace(otherWorkspaceURL))
        #expect(model.workspaceURL?.standardizedFileURL
            == environment.workspaceURL.standardizedFileURL)
        #expect(!model.prepareForTermination())
        #expect(model.tabs.contains { $0.id == tabID })
        #expect(model.text(for: tabID) == originalText)
        #expect(try Data(contentsOf: fileURL) == invalidUTF8)
    }

    // Regression: ISSUE-009 — 未分类的外部读取错误会让清洁标签无安全副本被丢弃。
    // Found by /qa on 2026-08-13.
    // Report: .gstack/qa-reports/qa-report-kuaidao-external-read-safety-2026-08-13.md
    @Test("清洁标签被同名目录替换后先写恢复稿再允许退出")
    func cleanExternalDirectoryReplacementPersistsRecoveryBeforeExit() throws {
        let environment = try AppModelTestEnvironment()
        defer { environment.cleanUp() }

        let originalText = "目录替换前唯一的内存正文"
        let fileURL = try environment.createMarkdownFile(
            named: "externally-replaced-by-directory.md",
            text: originalText
        )
        let otherWorkspaceURL = environment.rootURL
            .appendingPathComponent("OtherWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(
            at: otherWorkspaceURL,
            withIntermediateDirectories: true
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        #expect(model.tabs.first { $0.id == tabID }?.isDirty == false)
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path) == nil)

        try FileManager.default.removeItem(at: fileURL)
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: false)
        model.pollExternalChanges()

        #expect(model.text(for: tabID) == originalText)
        #expect(model.tabs.first { $0.id == tabID }?.isDirty == true)
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path)?.text == originalText)
        #expect(model.alertMessage?.contains("已放入恢复稿") == true)

        model.closeTab(tabID)
        #expect(model.tabs.contains { $0.id == tabID })
        #expect(!model.openWorkspace(otherWorkspaceURL))
        #expect(model.workspaceURL?.standardizedFileURL
            == environment.workspaceURL.standardizedFileURL)

        #expect(model.prepareForTermination())
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path)?.text == originalText)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
    }

    @Test("同名目录替换且恢复失败时禁止关闭、切换与退出")
    func cleanExternalDirectoryReplacementWithoutRecoveryCannotBeDiscarded() throws {
        let environment = try AppModelTestEnvironment(blockRecoveryStore: true)
        defer { environment.cleanUp() }

        let originalText = "没有恢复稿时必须留在内存"
        let fileURL = try environment.createMarkdownFile(
            named: "blocked-directory-replacement.md",
            text: originalText
        )
        let otherWorkspaceURL = environment.rootURL
            .appendingPathComponent("OtherWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(
            at: otherWorkspaceURL,
            withIntermediateDirectories: true
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)

        try FileManager.default.removeItem(at: fileURL)
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: false)
        model.pollExternalChanges()

        #expect(model.text(for: tabID) == originalText)
        #expect(model.tabs.first { $0.id == tabID }?.isDirty == true)
        #expect(model.alertMessage?.contains("无法写入恢复稿；已禁止丢弃") == true)
        model.closeTab(tabID)
        #expect(model.tabs.contains { $0.id == tabID })
        #expect(!model.openWorkspace(otherWorkspaceURL))
        #expect(model.workspaceURL?.standardizedFileURL
            == environment.workspaceURL.standardizedFileURL)
        #expect(!model.prepareForTermination())
        #expect(model.tabs.contains { $0.id == tabID })
        #expect(model.text(for: tabID) == originalText)
    }

    @Test("无法保留清洁标签时拒绝自动载入外部更新")
    func cleanExternalReloadStopsWhenVersionStoreFails() throws {
        let environment = try AppModelTestEnvironment(blockVersionStore: true)
        defer { environment.cleanUp() }

        let fileURL = try environment.createMarkdownFile(named: "blocked-reload.md", text: "当前正文")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        try Data("外部新版".utf8).write(to: fileURL, options: .atomic)

        model.pollExternalChanges()

        #expect(model.text(for: tabID) == "当前正文")
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == true)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "外部新版")
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path)?.text == "当前正文")
    }

    @Test("恢复稿无法写入时拒绝载入外部更新并取消退出")
    func cleanExternalReloadStopsWhenRecoveryStoreFails() throws {
        let environment = try AppModelTestEnvironment(blockRecoveryStore: true)
        defer { environment.cleanUp() }

        let fileURL = try environment.createMarkdownFile(
            named: "blocked-recovery-reload.md",
            text: "当前正文"
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == false)

        try Data("外部新版".utf8).write(to: fileURL, options: .atomic)
        model.pollExternalChanges()

        #expect(model.text(for: tabID) == "当前正文")
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == true)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "外部新版")
        let versions = try VersionStore(rootURL: environment.versionsURL)
            .versions(sourcePath: fileURL.path)
        #expect(versions.contains {
            $0.reason == .beforeConflict && $0.text == "当前正文"
        })

        #expect(model.prepareForTermination() == false)
        #expect(model.text(for: tabID) == "当前正文")
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "外部新版")
    }

    @Test("保存后无安全副本时拒绝关闭、切换工作区和退出")
    func cleanTabWithoutRecoveryCannotBeDiscarded() throws {
        let environment = try AppModelTestEnvironment(
            blockVersionStore: true,
            blockRecoveryStore: true
        )
        defer { environment.cleanUp() }

        let fileURL = try environment.createMarkdownFile(named: "no-safe-copy.md", text: "A")
        let otherWorkspaceURL = environment.rootURL
            .appendingPathComponent("OtherWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(
            at: otherWorkspaceURL,
            withIntermediateDirectories: true
        )
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)

        model.updateText("B", for: tabID)
        model.saveSelectedNow()

        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "B")
        #expect(model.text(for: tabID) == "B")
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == false)
        var recoveryIsDirectory = ObjCBool(false)
        #expect(FileManager.default.fileExists(
            atPath: environment.recoveryURL.path,
            isDirectory: &recoveryIsDirectory
        ))
        #expect(recoveryIsDirectory.boolValue == false)
        var versionsIsDirectory = ObjCBool(false)
        #expect(FileManager.default.fileExists(
            atPath: environment.versionsURL.path,
            isDirectory: &versionsIsDirectory
        ))
        #expect(versionsIsDirectory.boolValue == false)

        try Data("C".utf8).write(to: fileURL, options: .atomic)

        model.closeTab(tabID)
        #expect(model.tabs.contains(where: { $0.id == tabID }))
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == false)
        #expect(model.text(for: tabID) == "B")
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "C")

        #expect(model.openWorkspace(otherWorkspaceURL) == false)
        #expect(model.workspaceURL?.standardizedFileURL == environment.workspaceURL.standardizedFileURL)
        #expect(model.tabs.contains(where: { $0.id == tabID }))
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == false)
        #expect(model.text(for: tabID) == "B")
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "C")

        #expect(model.prepareForTermination() == false)
        #expect(model.tabs.contains(where: { $0.id == tabID }))
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == false)
        #expect(model.text(for: tabID) == "B")
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "C")
    }

    @Test("连续保存用最近落盘文本作为混合换行基线")
    func consecutiveSavesRefreshLineEndingBaseline() throws {
        let environment = try AppModelTestEnvironment()
        defer { environment.cleanUp() }

        let fileURL = environment.workspaceURL.appendingPathComponent("mixed.md")
        try Data("A\r\nB\rC\r\nD".utf8).write(to: fileURL)
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)

        model.updateText("A\nB改\nC\nD", for: tabID)
        model.saveSelectedNow()
        #expect(try Data(contentsOf: fileURL) == Data("A\r\nB改\rC\r\nD".utf8))

        model.updateText("A\nB改\n新增\nC\nD", for: tabID)
        model.saveSelectedNow()
        #expect(try Data(contentsOf: fileURL) == Data("A\r\nB改\r新增\r\nC\r\nD".utf8))
    }

    // Regression: ISSUE-007 — 连续编辑时旧自动保存计时器不应提前落盘。
    // Found by /qa on 2026-08-13.
    // Report: .gstack/qa-reports/qa-report-kuaidao-autosave-debounce-2026-08-13.md
    @Test("自动保存从末次编辑重新计算 750ms 防抖")
    func autosaveDebounceRestartsFromLatestUpdate() async throws {
        let environment = try AppModelTestEnvironment()
        defer { environment.cleanUp() }

        let originalText = "磁盘原文"
        let finalText = "第三次编辑的末版"
        let fileURL = try environment.createMarkdownFile(
            named: "autosave-debounce.md",
            text: originalText
        )
        let originalData = try Data(contentsOf: fileURL)
        let originalFingerprint = try DiskFingerprint.make(for: fileURL)
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)

        let clock = ContinuousClock()
        let firstUpdateAt = clock.now
        model.updateText("第一次编辑", for: tabID)
        try await clock.sleep(until: firstUpdateAt.advanced(by: .milliseconds(250)))
        let secondUpdateAt = clock.now
        model.updateText("第二次编辑", for: tabID)
        try await clock.sleep(until: secondUpdateAt.advanced(by: .milliseconds(250)))
        let lastUpdateAt = clock.now
        model.updateText(finalText, for: tabID)

        #expect(firstUpdateAt.duration(to: secondUpdateAt) < .milliseconds(750))
        #expect(secondUpdateAt.duration(to: lastUpdateAt) < .milliseconds(750))
        let loadedImmediateRecovery = try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path)
        let immediateRecovery = try #require(loadedImmediateRecovery)
        #expect(immediateRecovery.text == finalText)
        #expect(model.tabs.first { $0.id == tabID }?.isDirty == true)

        try await clock.sleep(until: firstUpdateAt.advanced(by: .milliseconds(850)))
        let beforeLastDebounceExpires = clock.now
        #expect(firstUpdateAt.duration(to: beforeLastDebounceExpires) >= .milliseconds(750))
        #expect(lastUpdateAt.duration(to: beforeLastDebounceExpires) < .milliseconds(750))
        #expect(try Data(contentsOf: fileURL) == originalData)
        #expect(try DiskFingerprint.make(for: fileURL) == originalFingerprint)
        #expect(model.tabs.first { $0.id == tabID }?.diskFingerprint == originalFingerprint)
        #expect(model.tabs.first { $0.id == tabID }?.isDirty == true)
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path)?.text == finalText)

        try await clock.sleep(until: lastUpdateAt.advanced(by: .milliseconds(850)))
        let savedFingerprint = try DiskFingerprint.make(for: fileURL)
        let savedTab = try #require(model.tabs.first { $0.id == tabID })
        let loadedSavedRecovery = try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path)
        let savedRecovery = try #require(loadedSavedRecovery)
        #expect(try Data(contentsOf: fileURL) == Data(finalText.utf8))
        #expect(savedFingerprint != originalFingerprint)
        #expect(savedTab.diskFingerprint == savedFingerprint)
        #expect(savedTab.buffer.text == finalText)
        #expect(savedTab.isDirty == false)
        #expect(savedRecovery.text == finalText)
        #expect(savedRecovery.revision == savedTab.buffer.revision)
    }

    @Test("冲突展示后磁盘再变更，首次覆盖只刷新确认，二次才保存并留下版本")
    func overwriteRequiresFreshConfirmationAndPreservesLatestExternalVersion() throws {
        let environment = try AppModelTestEnvironment()
        defer { environment.cleanUp() }

        let fileURL = try environment.createMarkdownFile(named: "draft.md", text: "A")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))

        let tabID = try #require(model.selectedTabID)
        model.updateText("mine", for: tabID)
        try Data("B".utf8).write(to: fileURL, options: .atomic)
        model.saveAllNow()

        let firstConflict = try #require(model.conflict)
        #expect(firstConflict.tabID == tabID)
        #expect(firstConflict.externalText == "B")
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "B")

        try Data("C".utf8).write(to: fileURL, options: .atomic)
        model.requestOverwriteWithMyVersion(conflictID: firstConflict.id)
        let firstConfirmation = try #require(model.overwriteConfirmation)
        model.confirmOverwriteWithMyVersion(
            confirmationID: firstConfirmation.id,
            conflictID: firstConflict.id,
            typedFilename: firstConflict.filename
        )

        let refreshedConflict = try #require(model.conflict)
        #expect(refreshedConflict.tabID == tabID)
        #expect(refreshedConflict.externalText == "C")
        #expect(refreshedConflict.myText == "mine")
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "C")
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == true)

        model.requestOverwriteWithMyVersion(conflictID: refreshedConflict.id)
        let refreshedConfirmation = try #require(model.overwriteConfirmation)
        model.confirmOverwriteWithMyVersion(
            confirmationID: refreshedConfirmation.id,
            conflictID: refreshedConflict.id,
            typedFilename: refreshedConflict.filename
        )

        #expect(model.conflict == nil)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "mine")
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == false)

        let versions = try VersionStore(rootURL: environment.versionsURL)
            .versions(sourcePath: fileURL.path)
        #expect(versions.contains { $0.reason == .beforeConflict && $0.text == "C" })
    }

    @Test("多标签同时冲突时保留当前对话，解决后按队列展示下一个")
    func concurrentTabConflictsArePresentedSequentially() throws {
        let environment = try AppModelTestEnvironment()
        defer { environment.cleanUp() }

        let firstURL = try environment.createMarkdownFile(named: "first.md", text: "first A")
        let secondURL = try environment.createMarkdownFile(named: "second.md", text: "second A")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))

        model.openFile(WorkspaceFile(url: firstURL))
        let firstTabID = try #require(model.selectedTabID)
        model.openFile(WorkspaceFile(url: secondURL))
        let secondTabID = try #require(model.selectedTabID)

        model.updateText("first mine", for: firstTabID)
        model.updateText("second mine", for: secondTabID)
        try Data("first external".utf8).write(to: firstURL, options: .atomic)
        try Data("second external".utf8).write(to: secondURL, options: .atomic)

        model.selectedTabID = firstTabID
        model.saveSelectedNow()
        let activeConflict = try #require(model.conflict)
        #expect(activeConflict.tabID == firstTabID)
        #expect(activeConflict.externalText == "first external")

        model.selectedTabID = secondTabID
        model.saveSelectedNow()

        #expect(model.conflict?.tabID == firstTabID)
        #expect(model.conflict?.externalText == "first external")
        #expect(try String(contentsOf: secondURL, encoding: .utf8) == "second external")

        model.reloadExternalVersion(conflictID: activeConflict.id)

        let queuedConflict = try #require(model.conflict)
        #expect(queuedConflict.tabID == secondTabID)
        #expect(queuedConflict.externalText == "second external")
        #expect(queuedConflict.myText == "second mine")
        #expect(model.tabs.first(where: { $0.id == firstTabID })?.isDirty == false)
        #expect(model.tabs.first(where: { $0.id == secondTabID })?.isDirty == true)
        #expect(try String(contentsOf: firstURL, encoding: .utf8) == "first external")
        #expect(try String(contentsOf: secondURL, encoding: .utf8) == "second external")
    }

    @Test("保存成功后才到达的外部写入仍可从恢复稿找回我的版本")
    func recoveryDraftSurvivesExternalWriteAfterSuccessfulSave() throws {
        let environment = try AppModelTestEnvironment()
        defer { environment.cleanUp() }

        let fileURL = try environment.createMarkdownFile(named: "late.md", text: "opened")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))

        let tabID = try #require(model.selectedTabID)
        model.updateText("mine", for: tabID)
        model.saveAllNow()
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == false)
        #expect(try RecoveryStore(rootURL: environment.recoveryURL)
            .load(sourcePath: fileURL.path)?.text == "mine")

        try Data("external after save".utf8).write(to: fileURL, options: .atomic)

        let relaunched = environment.makeModel()
        #expect(relaunched.openWorkspace(environment.workspaceURL))
        relaunched.openFile(WorkspaceFile(url: fileURL))

        let conflict = try #require(relaunched.conflict)
        #expect(conflict.myText == "mine")
        #expect(conflict.externalText == "external after save")
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "external after save")
    }

    @Test("恢复冲突在输入完整文件名前永不写磁盘")
    func recoveredConflictRequiresFreshTwoStepOverwriteAuthorization() async throws {
        let environment = try AppModelTestEnvironment()
        defer { environment.cleanUp() }

        let diskText = "磁盘原稿"
        let recoveredText = "强杀前未保存的恢复稿"
        let fileURL = try environment.createMarkdownFile(
            named: "recovered-conflict.md",
            text: diskText
        )
        try RecoveryStore(rootURL: environment.recoveryURL).save(RecoveryDraft(
            sourcePath: fileURL.path,
            text: recoveredText,
            revision: 7,
            updatedAt: Date()
        ))

        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        let originalConflict = try #require(model.conflict)
        let originalData = try Data(contentsOf: fileURL)
        let originalFingerprint = try DiskFingerprint.make(for: fileURL)

        model.saveSelectedNow()
        model.saveAllNow()
        model.pollExternalChanges()
        try await Task.sleep(for: .milliseconds(900))

        #expect(try Data(contentsOf: fileURL) == originalData)
        #expect(try DiskFingerprint.make(for: fileURL) == originalFingerprint)
        #expect(model.conflict?.id == originalConflict.id)
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == true)
        #expect(model.tabs.first(where: { $0.id == tabID })?.requiresRecoveryDecision == true)
        #expect(try VersionStore(rootURL: environment.versionsURL)
            .versions(sourcePath: fileURL.path).contains { $0.reason == .periodic } == false)

        model.requestOverwriteWithMyVersion(conflictID: originalConflict.id)
        let firstRequest = try #require(model.overwriteConfirmation)
        #expect(try Data(contentsOf: fileURL) == originalData)

        model.confirmOverwriteWithMyVersion(
            confirmationID: UUID(),
            conflictID: originalConflict.id,
            typedFilename: originalConflict.filename
        )
        #expect(model.overwriteConfirmation?.id == firstRequest.id)
        #expect(try Data(contentsOf: fileURL) == originalData)

        model.cancelOverwriteWithMyVersion(confirmationID: firstRequest.id)
        #expect(model.overwriteConfirmation == nil)
        #expect(try Data(contentsOf: fileURL) == originalData)

        model.requestOverwriteWithMyVersion(conflictID: originalConflict.id)
        let confirmedRequest = try #require(model.overwriteConfirmation)
        model.confirmOverwriteWithMyVersion(
            confirmationID: confirmedRequest.id,
            conflictID: UUID(),
            typedFilename: originalConflict.filename
        )
        #expect(model.overwriteConfirmation?.id == confirmedRequest.id)
        #expect(try Data(contentsOf: fileURL) == originalData)

        model.confirmOverwriteWithMyVersion(
            confirmationID: confirmedRequest.id,
            conflictID: originalConflict.id,
            typedFilename: "错误文件名.md"
        )
        #expect(model.overwriteConfirmation?.id == confirmedRequest.id)
        #expect(try Data(contentsOf: fileURL) == originalData)

        model.confirmOverwriteWithMyVersion(
            confirmationID: confirmedRequest.id,
            conflictID: originalConflict.id,
            typedFilename: originalConflict.filename
        )

        #expect(model.conflict == nil)
        #expect(model.overwriteConfirmation == nil)
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == false)
        #expect(model.tabs.first(where: { $0.id == tabID })?.requiresRecoveryDecision == false)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == recoveredText)

        let versionsBeforeReplay = try VersionStore(rootURL: environment.versionsURL)
            .versions(sourcePath: fileURL.path)
        model.confirmOverwriteWithMyVersion(
            confirmationID: confirmedRequest.id,
            conflictID: originalConflict.id,
            typedFilename: originalConflict.filename
        )
        #expect(try VersionStore(rootURL: environment.versionsURL)
            .versions(sourcePath: fileURL.path).count == versionsBeforeReplay.count)
    }

    @Test("覆盖请求后稿件又编辑必须废掉旧授权")
    func editingAfterOverwriteRequestInvalidatesAuthorization() throws {
        let environment = try AppModelTestEnvironment()
        defer { environment.cleanUp() }

        let fileURL = try environment.createMarkdownFile(named: "edited-after-request.md", text: "A")
        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        model.updateText("B", for: tabID)
        try Data("C".utf8).write(to: fileURL, options: .atomic)
        model.saveSelectedNow()

        let firstConflict = try #require(model.conflict)
        model.requestOverwriteWithMyVersion(conflictID: firstConflict.id)
        let request = try #require(model.overwriteConfirmation)
        model.updateText("B 继续编辑", for: tabID)

        model.confirmOverwriteWithMyVersion(
            confirmationID: request.id,
            conflictID: firstConflict.id,
            typedFilename: firstConflict.filename
        )

        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "C")
        #expect(model.overwriteConfirmation == nil)
        #expect(model.conflict?.id != firstConflict.id)
        #expect(model.conflict?.myText == "B 继续编辑")
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == true)
        #expect(model.tabs.first(where: { $0.id == tabID })?.requiresRecoveryDecision == true)
    }

    @Test("恢复冲突中不能用历史版本绕过决策门")
    func versionRestoreCannotBypassRecoveryDecision() async throws {
        let environment = try AppModelTestEnvironment()
        defer { environment.cleanUp() }

        let diskText = "磁盘原稿"
        let recoveredText = "强杀前的恢复稿"
        let fileURL = try environment.createMarkdownFile(named: "restore-gate.md", text: diskText)
        let versionStore = VersionStore(rootURL: environment.versionsURL)
        let recoveryStore = RecoveryStore(rootURL: environment.recoveryURL)
        let candidate = try versionStore.create(
            sourcePath: fileURL.path,
            text: "历史版本",
            revision: 1,
            reason: .manual
        )
        try recoveryStore.save(RecoveryDraft(
            sourcePath: fileURL.path,
            text: recoveredText,
            revision: 2,
            updatedAt: Date()
        ))

        let model = environment.makeModel()
        #expect(model.openWorkspace(environment.workspaceURL))
        model.openFile(WorkspaceFile(url: fileURL))
        let tabID = try #require(model.selectedTabID)
        let conflictID = try #require(model.conflict?.id)
        let originalData = try Data(contentsOf: fileURL)

        model.restoreVersion(candidate, tabID: tabID)
        try await Task.sleep(for: .milliseconds(900))

        #expect(model.text(for: tabID) == recoveredText)
        #expect(model.conflict?.id == conflictID)
        #expect(model.tabs.first(where: { $0.id == tabID })?.requiresRecoveryDecision == true)
        #expect(model.tabs.first(where: { $0.id == tabID })?.isDirty == true)
        #expect(try Data(contentsOf: fileURL) == originalData)
        #expect(try versionStore.versions(sourcePath: fileURL.path).contains {
            $0.reason == .periodic
        } == false)
    }
}

private struct AppModelTestEnvironment {
    let rootURL: URL
    let workspaceURL: URL
    let applicationSupportURL: URL
    let recoveryURL: URL
    let versionsURL: URL
    let defaultsSuiteName: String
    let userDefaults: UserDefaults

    init(blockVersionStore: Bool = false, blockRecoveryStore: Bool = false) throws {
        let identifier = UUID().uuidString
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("KuaidaoAppModelConflictTests-\(identifier)", isDirectory: true)
        workspaceURL = rootURL.appendingPathComponent("Workspace", isDirectory: true)
        applicationSupportURL = rootURL.appendingPathComponent("ApplicationSupport", isDirectory: true)
        recoveryURL = applicationSupportURL.appendingPathComponent("Recovery", isDirectory: true)
        versionsURL = applicationSupportURL.appendingPathComponent("Versions", isDirectory: true)
        defaultsSuiteName = "KuaidaoAppModelConflictTests.\(identifier)"
        userDefaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
        try FileManager.default.createDirectory(
            at: workspaceURL,
            withIntermediateDirectories: true
        )
        if blockVersionStore {
            try FileManager.default.createDirectory(
                at: applicationSupportURL,
                withIntermediateDirectories: true
            )
            try Data("not a directory".utf8).write(to: versionsURL)
        }
        if blockRecoveryStore {
            try FileManager.default.createDirectory(
                at: applicationSupportURL,
                withIntermediateDirectories: true
            )
            try Data("not a directory".utf8).write(to: recoveryURL)
        }
    }

    @MainActor
    func makeModel(afterDiskDataRead: ((URL) -> Void)? = nil) -> AppModel {
        AppModel(
            applicationSupport: applicationSupportURL,
            userDefaults: userDefaults,
            restorePreviousWorkspace: false,
            monitorExternalChanges: false,
            afterDiskDataRead: afterDiskDataRead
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
