import AppKit
import CryptoKit
import Foundation
import KuaidaoCore
import UniformTypeIdentifiers

struct WorkspaceFile: Identifiable, Hashable, Sendable {
    let url: URL
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

struct WorkspaceNode: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case directory
        case markdown
    }

    let url: URL
    let kind: Kind
    var children: [WorkspaceNode]?

    var id: URL { url }
    var name: String { url.lastPathComponent }
    var isDirectory: Bool { kind == .directory }
}

struct WorkspaceTreeSnapshot: Sendable {
    let nodes: [WorkspaceNode]
    let files: [WorkspaceFile]
    let signature: Data

    init(nodes: [WorkspaceNode], files: [WorkspaceFile]) {
        self.init(
            nodes: nodes,
            files: files,
            signature: Self.makeSignature(for: nodes, cancelWhenTaskCancelled: false)!
        )
    }

    fileprivate init?(cancellableNodes nodes: [WorkspaceNode], files: [WorkspaceFile]) {
        guard let signature = Self.makeSignature(
            for: nodes,
            cancelWhenTaskCancelled: true
        ) else { return nil }
        self.init(nodes: nodes, files: files, signature: signature)
    }

    private init(nodes: [WorkspaceNode], files: [WorkspaceFile], signature: Data) {
        self.nodes = nodes
        self.files = files
        self.signature = signature
    }

    static let empty = WorkspaceTreeSnapshot(nodes: [], files: [])

    private static func makeSignature(
        for nodes: [WorkspaceNode],
        cancelWhenTaskCancelled: Bool
    ) -> Data? {
        var hasher = SHA256()
        guard append(
            nodes,
            to: &hasher,
            cancelWhenTaskCancelled: cancelWhenTaskCancelled
        ), !cancelWhenTaskCancelled || !Task.isCancelled else { return nil }
        return Data(hasher.finalize())
    }

    private static func append(
        _ nodes: [WorkspaceNode],
        to hasher: inout SHA256,
        cancelWhenTaskCancelled: Bool
    ) -> Bool {
        guard !cancelWhenTaskCancelled || !Task.isCancelled else { return false }
        hasher.update(data: Data([0x5B]))
        for node in nodes {
            guard !cancelWhenTaskCancelled || !Task.isCancelled else { return false }
            hasher.update(data: Data([node.kind == .directory ? 0x44 : 0x4D]))
            append(node.url.standardizedFileURL.path, to: &hasher)
            if let children = node.children {
                guard append(
                    children,
                    to: &hasher,
                    cancelWhenTaskCancelled: cancelWhenTaskCancelled
                ) else { return false }
            } else {
                hasher.update(data: Data([0x4E]))
            }
        }
        hasher.update(data: Data([0x5D]))
        return true
    }

    private static func append(_ value: String, to hasher: inout SHA256) {
        let valueData = Data(value.utf8)
        var length = UInt64(valueData.count).bigEndian
        withUnsafeBytes(of: &length) { bytes in
            hasher.update(data: Data(bytes))
        }
        hasher.update(data: valueData)
    }
}

struct WorkspaceTreeLoader: Sendable {
    let load: @Sendable (URL) async -> WorkspaceTreeSnapshot

    static let live = WorkspaceTreeLoader { directory in
        let scanTask = Task.detached(priority: .utility) {
            guard let nodes = loadNodes(in: directory),
                  let files = flattenMarkdownFiles(in: nodes),
                  let snapshot = WorkspaceTreeSnapshot(
                    cancellableNodes: nodes,
                    files: files
                  ) else {
                return WorkspaceTreeSnapshot.empty
            }
            return snapshot
        }
        return await withTaskCancellationHandler {
            await scanTask.value
        } onCancel: {
            scanTask.cancel()
        }
    }

    private static func loadNodes(in directory: URL) -> [WorkspaceNode]? {
        guard !Task.isCancelled else { return nil }
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isHiddenKey,
            .isSymbolicLinkKey,
            .isPackageKey
        ]
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var nodes: [WorkspaceNode] = []
        for url in contents {
            guard !Task.isCancelled else { return nil }
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isHidden != true,
                  values.isSymbolicLink != true else { continue }
            if values.isDirectory == true, values.isPackage != true {
                guard let children = loadNodes(in: url) else { return nil }
                nodes.append(WorkspaceNode(url: url, kind: .directory, children: children))
            } else if values.isRegularFile == true,
                      ["md", "markdown"].contains(url.pathExtension.lowercased()) {
                nodes.append(WorkspaceNode(url: url, kind: .markdown, children: nil))
            }
        }
        return nodes.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func flattenMarkdownFiles(in nodes: [WorkspaceNode]) -> [WorkspaceFile]? {
        var files: [WorkspaceFile] = []
        for node in nodes {
            guard !Task.isCancelled else { return nil }
            if node.kind == .markdown {
                // 目录枚举可能使用 /private 前缀，和打开标签时采用同一标准路径。
                files.append(WorkspaceFile(url: node.url.standardizedFileURL))
            } else {
                guard let children = flattenMarkdownFiles(in: node.children ?? []) else { return nil }
                files.append(contentsOf: children)
            }
        }
        return files
    }
}

struct DocumentTab: Identifiable {
    let id: UUID
    var url: URL
    var buffer: RevisionedText
    var format: TextFileFormat
    var diskFingerprint: DiskFingerprint
    var isDirty: Bool
    var selection: NSRange
    var lastVersionAt: Date?
    var requiresRecoveryDecision: Bool

    var title: String { url.deletingPathExtension().lastPathComponent }
}

struct DocumentConflict: Identifiable {
    let id = UUID()
    let tabID: UUID
    let filename: String
    let myText: String
    let externalText: String
    let externalFingerprint: DiskFingerprint

    var diff: [LineDiffEntry] {
        LineDiff.compare(old: externalText, new: myText)
    }
}

struct OverwriteConfirmation: Identifiable, Equatable {
    let id = UUID()
    let conflictID: UUID
    let tabID: UUID
    let revision: UInt64
    let myText: String
    let filename: String
    var isCommitting = false
    var failureMessage: String?
}

struct VersionHistoryPresentation: Identifiable {
    let id = UUID()
    let tabID: UUID
    let filename: String
    let versions: [DocumentVersion]
}

struct RecoveryCenterPresentation: Identifiable {
    let id = UUID()
    let drafts: [RecoveryDraft]
}

@MainActor
struct WorkspaceBookmarkClient {
    let create: (URL) throws -> Data
    let resolve: (Data) throws -> (url: URL, isStale: Bool)
    let startAccessing: (URL) -> Bool
    let stopAccessing: (URL) -> Void

    static var live: WorkspaceBookmarkClient {
        WorkspaceBookmarkClient(
            create: { url in
                try url.bookmarkData(
                    options: [.withSecurityScope],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            },
            resolve: { data in
                var isStale = false
                let url = try URL(
                    resolvingBookmarkData: data,
                    options: [.withSecurityScope, .withoutUI],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                return (url, isStale)
            },
            startAccessing: { $0.startAccessingSecurityScopedResource() },
            stopAccessing: { $0.stopAccessingSecurityScopedResource() }
        )
    }
}

@MainActor
final class AppModel: ObservableObject {
    private static let themeKey = "editorTheme"
    @Published var theme: EditorTheme {
        didSet {
            if theme != oldValue { userDefaults.set(theme.rawValue, forKey: Self.themeKey) }
        }
    }
    @Published private(set) var workspaceURL: URL? {
        didSet {
            guard workspaceURL != oldValue, let key = recentEditsKey else { return }
            recentEditURLs = (userDefaults.stringArray(forKey: key) ?? []).prefix(5).map {
                URL(fileURLWithPath: $0, isDirectory: false)
            }
        }
    }
    @Published private var recentEditURLs: [URL] = []
    private var recentEditsKey: String? {
        workspaceURL.map { "recentEdits." + $0.standardizedFileURL.path }
    }
    @Published private(set) var files: [WorkspaceFile] = []
    @Published private(set) var fileTree: [WorkspaceNode] = []
    // 切稿、重载和外部修改立即刷新窗口。原生编辑器已显示的输入直接写入 storedTabs。
    private var storedTabs: [DocumentTab] = []
    var tabs: [DocumentTab] {
        get { storedTabs }
        set {
            objectWillChange.send()
            storedTabs = newValue
        }
    }
    @Published var selectedTabID: UUID? {
        didSet {
            if oldValue != selectedTabID {
                editorRefreshTask?.cancel()
                editorRefreshTask = nil
                cancelPolish()
                persistSession()
            }
        }
    }
    @Published var polishPresentation: PolishPresentation?
    @Published var showsWritingStyle = false
    var polishRequest: PolishRequest?
    var polishTask: Task<Void, Never>?
    var polisher: @MainActor (String, [String]) async throws -> String = { text, rules in
        try await PolishClient().run(selection: text, preferences: rules)
    }
    let writingStyle: WritingStyleStore
    @Published var alertMessage: String?
    @Published private(set) var overwriteConfirmation: OverwriteConfirmation?
    @Published var conflict: DocumentConflict? {
        didSet {
            if conflict != nil { cancelPolish() }
            if overwriteConfirmation?.conflictID != conflict?.id {
                overwriteConfirmation = nil
            }
        }
    }
    @Published var historyPresentation: VersionHistoryPresentation?
    @Published var recoveryPresentation: RecoveryCenterPresentation?
    @Published private(set) var statusMessage: String?
    @Published private(set) var orphanRecoveryDraftCount = 0
    @Published private(set) var fileFolderAuthorizationRequiredPaths: Set<String> = []

    private let bookmarkKey = "lastWorkspaceBookmark"
    private let sessionKey = "lastWorkspaceSession"
    private let saveCoordinator = SaveCoordinator()
    private let recoveryStore: RecoveryStore
    // 恢复稿的日期只精确到秒。同一秒内新写的稿件也不能进入本次启动清理。
    private let cleanupCutoff = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    private let versionStore: VersionStore
    private let userDefaults: UserDefaults
    private let workspaceBookmarkClient: WorkspaceBookmarkClient
    private let documentFolderAccessPrompt: ((URL) -> URL?)?
    private let workspaceTreeLoader: WorkspaceTreeLoader
    private let workspaceTreeCurrentDate: () -> Date
    private let afterDiskDataRead: ((URL) -> Void)?
    private var saveTasks: [UUID: Task<Void, Never>] = [:]
    private var autosaves: [UUID: AutosaveJob] = [:]
    private var recoveryWrites: [UUID: (token: UUID, work: DispatchWorkItem)] = [:]
    private var selectionSaveTask: Task<Void, Never>?
    private var editorRefreshTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var monitors: [UUID: DocumentMonitor] = [:]
    private var externalChecks: [UUID: Task<Void, Never>] = [:]
    private var deferredChecks: Set<UUID> = []
    private var orphanScan: Task<Void, Never>?
    private var fileTreeLoadTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var fileTreeLoadGeneration: UInt64 = 0
    private var fileTreeLoadWorkspaceURL: URL?
    private var pendingForcedFileTreeReload = false
    private var lastFileTreeScanCompletedAt: Date?
    private var lastOrphanRecoveryScanAt: Date?
    private var publishedFileTreeSignature = WorkspaceTreeSnapshot.empty.signature
    private var securityScopedWorkspaceURL: URL?
    private var securityScopedDocumentFolders: Set<URL> = []
    private var missingFileAlerts: Set<String> = []
    private var pendingConflictTabIDs: [UUID] = []
    private var isRestoringSession = false
    private var restorationTask: Task<Void, Never>?
    private var pendingSelections: [String: SelectionState] = [:]
    private var pendingSelectedPath: String?
    private var restorationOrder: [String] = []
    private var tabsWithoutRecoveryDraft: Set<UUID> = []
    private var composingTabIDs: Set<UUID> = []
    private var preparedRelocations: [String: VersionRelocationPlan] = [:]

    init(
        applicationSupport: URL? = nil,
        userDefaults: UserDefaults = .standard,
        restorePreviousWorkspace: Bool = true,
        monitorExternalChanges: Bool = true,
        workspaceBookmarkClient: WorkspaceBookmarkClient = .live,
        documentFolderAccessPrompt: ((URL) -> URL?)? = nil,
        workspaceTreeLoader: WorkspaceTreeLoader = .live,
        workspaceTreeCurrentDate: @escaping () -> Date = Date.init,
        afterDiskDataRead: ((URL) -> Void)? = nil
    ) {
        let resolvedApplicationSupport = applicationSupport
            ?? FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first?.appendingPathComponent("KuaidaoEditor", isDirectory: true)
            ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("KuaidaoEditor", isDirectory: true)
        self.userDefaults = userDefaults
        self.theme = userDefaults.string(forKey: Self.themeKey).flatMap(EditorTheme.init(rawValue:)) ?? .writing
        self.writingStyle = WritingStyleStore(root: resolvedApplicationSupport.appendingPathComponent("WritingStyle", isDirectory: true))
        self.workspaceBookmarkClient = workspaceBookmarkClient
        self.documentFolderAccessPrompt = documentFolderAccessPrompt
        self.workspaceTreeLoader = workspaceTreeLoader
        self.workspaceTreeCurrentDate = workspaceTreeCurrentDate
        self.afterDiskDataRead = afterDiskDataRead
        self.recoveryStore = RecoveryStore(
            rootURL: resolvedApplicationSupport.appendingPathComponent("Recovery", isDirectory: true)
        )
        self.versionStore = VersionStore(
            rootURL: resolvedApplicationSupport.appendingPathComponent("Versions", isDirectory: true)
        )
        if restorePreviousWorkspace { restoreWorkspace() }
        if restorationTask == nil { refreshOrphanRecoveryDraftCount() }
        if monitorExternalChanges { startMonitoring() }
    }

    var selectedTabIndex: Int? {
        guard let selectedTabID else { return nil }
        return tabs.firstIndex { $0.id == selectedTabID }
    }

    var recentlyEditedFiles: [WorkspaceFile] {
        let current = selectedTabIndex.map { tabs[$0].url }
        // 目录清单返回前，只展示本次已打开的文件，不直接使用偏好中可能过期的路径。
        return recentEditURLs.filter { url in
            url != current && (lastFileTreeScanCompletedAt != nil || tabs.contains { $0.url == url })
        }.prefix(4).map { WorkspaceFile(url: $0) }
    }

    private func recordEdit(to url: URL) {
        guard url != recentEditURLs.first, let workspaceURL, contains(url, in: workspaceURL),
              ["md", "markdown"].contains(url.pathExtension.lowercased()) else { return }
        setRecentEdits([url] + recentEditURLs.filter { $0 != url }.prefix(4))
    }

    private func setRecentEdits(_ urls: [URL]) {
        guard urls != recentEditURLs, let key = recentEditsKey else { return }
        recentEditURLs = urls
        userDefaults.set(urls.map(\.path), forKey: key)
    }

    var selectedFileNeedsFolderAccess: Bool {
        guard let index = selectedTabIndex else { return false }
        return fileFolderAuthorizationRequiredPaths.contains(tabs[index].url.path)
    }

    var selectedFileIsInWorkspace: Bool {
        guard let workspaceURL, let index = selectedTabIndex else { return false }
        return contains(tabs[index].url, in: workspaceURL)
    }

    func openMarkdownFile() {
        let panel = NSOpenPanel()
        panel.title = "打开 Markdown 文件"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { handleOpenURL(url) }
    }

    func chooseWorkspace() {
        let panel = NSOpenPanel()
        panel.title = "打开 Markdown 文件夹"
        panel.prompt = "打开文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        openWorkspace(url)
    }

    @discardableResult
    func openWorkspace(_ url: URL) -> Bool {
        let standardizedURL = url.standardizedFileURL
        let isSwitchingWorkspace = workspaceURL?.standardizedFileURL != standardizedURL
        if isSwitchingWorkspace {
            guard composingTabIDs.isEmpty else {
                alertMessage = "请先完成或取消当前中文输入，再切换文件夹。"
                return false
            }
            let coveredPaths = fileFolderAuthorizationRequiredPaths.filter {
                contains(URL(fileURLWithPath: $0), in: standardizedURL)
            }
            if !coveredPaths.isEmpty {
                let startedAccess = workspaceBookmarkClient.startAccessing(standardizedURL)
                if canAccessDocumentFolder(standardizedURL) {
                    if startedAccess, !securityScopedDocumentFolders.insert(standardizedURL).inserted {
                        workspaceBookmarkClient.stopAccessing(standardizedURL)
                    }
                    fileFolderAuthorizationRequiredPaths.subtract(coveredPaths)
                } else if startedAccess {
                    workspaceBookmarkClient.stopAccessing(standardizedURL)
                }
            }
            saveAllNow()
            guard tabs.allSatisfy({ !$0.isDirty }) else {
                releaseUnusedDocumentFolderAccess()
                alertMessage = "还有稿件未保存，请先完成保存或处理冲突，再打开文件夹。"
                return false
            }
            guard retryFailedRecoveryDrafts() else {
                alertMessage = "还有稿件没有可验证的安全副本，已取消切换文件夹，请先另存。"
                return false
            }
            if let securityScopedWorkspaceURL {
                workspaceBookmarkClient.stopAccessing(securityScopedWorkspaceURL)
            }
            securityScopedWorkspaceURL = workspaceBookmarkClient.startAccessing(standardizedURL)
                ? standardizedURL
                : nil
            restorationTask?.cancel()
            restorationTask = nil
            pendingSelections.removeAll()
            pendingSelectedPath = nil
            restorationOrder.removeAll()
            for id in tabs.map(\.id) { stopObserving(id) }
            composingTabIDs.removeAll()
            writingStyle.resetSessions()
            fileFolderAuthorizationRequiredPaths.removeAll()
            tabs.removeAll()
            releaseUnusedDocumentFolderAccess()
            selectedTabID = nil
            invalidateFileTreeLoad(clearCurrentTree: true)
        }

        workspaceURL = standardizedURL
        persistBookmark(for: standardizedURL)
        restoreSessionIfPossible()
        reloadFileTree()
        persistSession()
        return true
    }

    func handleOpenURL(_ url: URL) {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
        if values?.isDirectory == true {
            openWorkspace(url)
            return
        }

        guard ["md", "markdown"].contains(url.pathExtension.lowercased()) else {
            alertMessage = "猫头鹰编辑器 v1 只打开文件夹或 Markdown 文件。"
            return
        }
        openFile(WorkspaceFile(url: url))
        let standardizedURL = url.standardizedFileURL
        guard tabs.contains(where: { $0.url == standardizedURL }) else { return }
        let parent = standardizedURL.deletingLastPathComponent()
        if workspaceURL.map({ contains(standardizedURL, in: $0) }) != true,
           !canAccessDocumentFolder(parent) {
            fileFolderAuthorizationRequiredPaths.insert(standardizedURL.path)
            showStatus("已打开「\(url.lastPathComponent)」。允许访问所在文件夹后即可保存。")
        }
    }

    private func canAccessDocumentFolder(_ directory: URL) -> Bool {
        let standardized = directory.standardizedFileURL
        guard (try? FileManager.default.contentsOfDirectory(
            at: standardized,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) != nil else { return false }
        return (try? workspaceBookmarkClient.create(standardized)) != nil
    }

    func authorizeSelectedFileFolder() {
        guard let index = selectedTabIndex else { return }
        let tabID = tabs[index].id
        let directory = tabs[index].url.deletingLastPathComponent()
        guard requestDocumentFolderAccess(directory) else { return }
        _ = authorizeFileFolder(directory, for: tabID)
    }

    @discardableResult
    func authorizeFileFolder(_ directory: URL, for tabID: UUID) -> Bool {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return false }
        let directory = directory.standardizedFileURL
        guard directory == tabs[index].url.deletingLastPathComponent().standardizedFileURL else {
            alertMessage = "请选择这篇稿件所在的文件夹。"
            return false
        }
        guard canAccessDocumentFolder(directory) else {
            alertMessage = "仍无法访问这个文件夹，稿件已保留，请重新授权或另存为。"
            return false
        }
        for tab in tabs where tab.url.deletingLastPathComponent().standardizedFileURL == directory {
            fileFolderAuthorizationRequiredPaths.remove(tab.url.path)
            if tab.isDirty, tab.id != tabID { scheduleAutosave(for: tab.id) }
        }
        save(tabID: tabID)
        return true
    }

    private func requestDocumentFolderAccess(_ directory: URL) -> Bool {
        let directory = directory.standardizedFileURL
        let chosenURL: URL
        if let documentFolderAccessPrompt {
            guard let url = documentFolderAccessPrompt(directory) else { return false }
            chosenURL = url
        } else {
            let panel = NSOpenPanel()
            panel.title = "允许访问稿件所在文件夹"
            panel.message = "安全保存需要在同一文件夹内创建临时副本。请选择「\(directory.lastPathComponent)」；不会切换当前文件夹或关闭稿件。"
            panel.prompt = "允许访问"
            panel.directoryURL = directory
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let url = panel.url else { return false }
            chosenURL = url
        }
        guard chosenURL.standardizedFileURL == directory else {
            alertMessage = "请选择「\(directory.path)」，稿件尚未保存。"
            return false
        }
        let startedAccess = workspaceBookmarkClient.startAccessing(chosenURL)
        guard canAccessDocumentFolder(directory) else {
            if startedAccess { workspaceBookmarkClient.stopAccessing(chosenURL) }
            alertMessage = "无法访问所选文件夹，稿件已保留。"
            return false
        }
        if startedAccess, !securityScopedDocumentFolders.insert(chosenURL).inserted {
            workspaceBookmarkClient.stopAccessing(chosenURL)
        }
        return true
    }

    private func ensureDocumentFolderAccess(_ directory: URL) -> Bool {
        canAccessDocumentFolder(directory) || requestDocumentFolderAccess(directory)
    }

    private func releaseUnusedDocumentFolderAccess() {
        for directory in securityScopedDocumentFolders where !tabs.contains(where: {
            contains($0.url, in: directory)
        }) {
            workspaceBookmarkClient.stopAccessing(directory)
            securityScopedDocumentFolders.remove(directory)
        }
    }

    func reloadFileTree() {
        requestFileTreeReload(force: true)
    }

    private func requestFileTreeReload(force: Bool) {
        guard let workspaceURL else {
            invalidateFileTreeLoad(clearCurrentTree: true)
            return
        }
        let requestedWorkspace = workspaceURL.standardizedFileURL

        if fileTreeLoadTask != nil,
           fileTreeLoadWorkspaceURL?.standardizedFileURL == requestedWorkspace {
            if force { pendingForcedFileTreeReload = true }
            return
        }

        if !force,
           let lastFileTreeScanCompletedAt,
           workspaceTreeCurrentDate().timeIntervalSince(lastFileTreeScanCompletedAt) < 30 {
            return
        }

        fileTreeLoadTask?.cancel()
        fileTreeLoadGeneration &+= 1
        let generation = fileTreeLoadGeneration
        fileTreeLoadWorkspaceURL = requestedWorkspace
        pendingForcedFileTreeReload = false
        let loader = workspaceTreeLoader
        fileTreeLoadTask = Task { @MainActor [weak self] in
            let snapshot = await loader.load(requestedWorkspace)
            guard !Task.isCancelled else { return }
            self?.finishFileTreeLoad(
                snapshot,
                workspaceURL: requestedWorkspace,
                generation: generation
            )
        }
    }

    private func finishFileTreeLoad(
        _ snapshot: WorkspaceTreeSnapshot,
        workspaceURL loadedWorkspace: URL,
        generation: UInt64
    ) {
        guard generation == fileTreeLoadGeneration,
              fileTreeLoadWorkspaceURL?.standardizedFileURL == loadedWorkspace,
              workspaceURL?.standardizedFileURL == loadedWorkspace else { return }

        fileTreeLoadTask = nil
        fileTreeLoadWorkspaceURL = nil
        let checkHistory = lastFileTreeScanCompletedAt == nil || snapshot.signature != publishedFileTreeSignature
        lastFileTreeScanCompletedAt = workspaceTreeCurrentDate()
        if snapshot.signature != publishedFileTreeSignature {
            publishedFileTreeSignature = snapshot.signature
            fileTree = snapshot.nodes
            files = snapshot.files
        }

        let shouldReloadAgain = pendingForcedFileTreeReload
        if checkHistory, !shouldReloadAgain, !recentEditURLs.isEmpty {
            let available = Set(snapshot.files.map(\.url))
            setRecentEdits(recentEditURLs.filter { available.contains($0) })
        }
        pendingForcedFileTreeReload = false
        if shouldReloadAgain { requestFileTreeReload(force: true) }
    }

    private func invalidateFileTreeLoad(clearCurrentTree: Bool) {
        fileTreeLoadGeneration &+= 1
        fileTreeLoadTask?.cancel()
        fileTreeLoadTask = nil
        fileTreeLoadWorkspaceURL = nil
        pendingForcedFileTreeReload = false
        lastFileTreeScanCompletedAt = nil
        if clearCurrentTree {
            files = []
            fileTree = []
            publishedFileTreeSignature = WorkspaceTreeSnapshot.empty.signature
        }
    }

    func openFile(_ file: WorkspaceFile) {
        let fileURL = file.url.standardizedFileURL
        if let existing = tabs.first(where: { $0.url.standardizedFileURL == fileURL }) {
            selectedTabID = existing.id
            return
        }

        do {
            let snapshot = try readStableDiskSnapshot(at: fileURL)
            let recovery = try recoveryStore.load(sourcePath: fileURL.path)
            addDocument(at: fileURL, decoded: snapshot.decoded, fingerprint: snapshot.fingerprint, recovery: recovery)
        } catch TextFileCodecError.unsupportedEncoding {
            alertMessage = "这个文件不是 UTF-8，v1 不会擅自转换或覆盖它。"
        } catch {
            alertMessage = "无法打开文件：\(error.localizedDescription)"
        }
    }

    private func addDocument(
        at fileURL: URL,
        decoded: DecodedTextFile,
        fingerprint: DiskFingerprint,
        recovery: RecoveryDraft?
    ) {
        let path = try? relativePath(for: fileURL)
        let previousSelection = path.flatMap { pendingSelections.removeValue(forKey: $0)?.range }
        let recoveredText = recovery?.text ?? decoded.text
        let hasRecovery = !recoveredText.utf8.elementsEqual(decoded.text.utf8)
        let tab = DocumentTab(
            id: UUID(),
            url: fileURL,
            buffer: RevisionedText(
                text: recoveredText,
                revision: recovery?.revision ?? 0
            ),
            format: decoded.format,
            diskFingerprint: fingerprint,
            isDirty: hasRecovery,
            selection: clampedSelection(previousSelection ?? NSRange(location: 0, length: 0), text: recoveredText),
            lastVersionAt: nil,
            requiresRecoveryDecision: hasRecovery
        )
        if let path, let rank = restorationOrder.firstIndex(of: path) {
            let position = tabs.firstIndex { other in
                guard let otherPath = try? relativePath(for: other.url),
                      let otherRank = restorationOrder.firstIndex(of: otherPath) else { return true }
                return otherRank > rank
            }
            tabs.insert(tab, at: position ?? tabs.endIndex)
        } else {
            tabs.append(tab)
        }
        writingStyle.begin(tab)
        observe(tab)
        if monitorTask != nil { scheduleExternalCheck(tab.id) }
        if !isRestoringSession || selectedTabID == nil { selectedTabID = tab.id }

        if hasRecovery {
            if conflict == nil {
                conflict = DocumentConflict(
                    tabID: tab.id,
                    filename: tab.url.lastPathComponent,
                    myText: recoveredText,
                    externalText: decoded.text,
                    externalFingerprint: fingerprint
                )
            } else if !pendingConflictTabIDs.contains(tab.id) {
                pendingConflictTabIDs.append(tab.id)
            }
        }
        refreshOrphanRecoveryDraftCountIfStale()
    }

    func openNode(_ node: WorkspaceNode) {
        guard node.kind == .markdown else { return }
        openFile(WorkspaceFile(url: node.url))
    }

    func closeTab(_ id: UUID) {
        guard !composingTabIDs.contains(id) else {
            alertMessage = "请先完成或取消当前中文输入，再关闭稿件。"
            return
        }
        if let index = tabs.firstIndex(where: { $0.id == id }), tabs[index].isDirty {
            saveTasks[id]?.cancel()
            saveTasks[id] = nil
            save(tabID: id)
            guard let refreshed = tabs.firstIndex(where: { $0.id == id }),
                  !tabs[refreshed].isDirty else {
                alertMessage = "这篇稿子还没有安全落盘，处理后再关闭。"
                return
            }
        }

        // 保存后草稿写失败的稿件不能就这么关掉：「标签不脏」只说明保存那一刻写成功
        // 了，磁盘上那一份完全可能已经被外部覆盖，内存里这一份才是唯一的。见
        // AppModelConflictTests 的「保存后无安全副本时拒绝关闭、切换工作区和退出」。
        if let index = tabs.firstIndex(where: { $0.id == id }),
           tabsWithoutRecoveryDraft.contains(id) {
            _ = persistRecoveryDraft(for: tabs[index])
            guard !tabsWithoutRecoveryDraft.contains(id) else {
                alertMessage = "这篇稿子还没有可验证的安全副本，已取消关闭，请先另存。"
                return
            }
        }

        // 现在可以删掉这份恢复稿了，但要两个条件同时成立：
        //   1. 草稿的内容确实就是这个标签的正文——否则删掉的是别的会话留下的东西；
        //   2. 磁盘上此刻的内容仍然等于标签记录的指纹——文件可能在保存之后被外部
        //      改过，那时候这份草稿就是我这一版仅存的副本。
        // 两条都成立，它才真的是冗余的。
        //
        // 改动前一律不删，于是 Recovery 目录只增不减：每次扫描要读的草稿越来越多，
        // 而且下次外部改过这个文件再打开时，草稿 != 磁盘会被当成冲突。
        if let index = tabs.firstIndex(where: { $0.id == id }),
           let draft = try? recoveryStore.load(sourcePath: tabs[index].url.path),
           draft.text.utf8.elementsEqual(tabs[index].buffer.text.utf8),
           let current = try? DiskFingerprint.make(for: tabs[index].url),
           current.hasSameContent(as: tabs[index].diskFingerprint) {
            try? recoveryStore.remove(sourcePath: tabs[index].url.path)
        }

        saveTasks[id]?.cancel()
        saveTasks[id] = nil
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabsWithoutRecoveryDraft.remove(id)
        fileFolderAuthorizationRequiredPaths.remove(tabs[index].url.path)
        composingTabIDs.remove(id)
        pendingConflictTabIDs.removeAll { $0 == id }
        stopObserving(id)
        writingStyle.endSession(id)
        tabs.remove(at: index)
        releaseUnusedDocumentFolderAccess()
        if selectedTabID == id {
            selectedTabID = tabs.indices.contains(index) ? tabs[index].id : tabs.last?.id
        }
        refreshOrphanRecoveryDraftCount()
        persistSession()
    }

    func text(for tabID: UUID) -> String {
        tabs.first(where: { $0.id == tabID })?.buffer.text ?? ""
    }

    func selection(for tabID: UUID) -> NSRange {
        tabs.first(where: { $0.id == tabID })?.selection
            ?? NSRange(location: 0, length: 0)
    }

    func updateText(_ text: String, for tabID: UUID) {
        guard let index = storedTabs.firstIndex(where: { $0.id == tabID }) else { return }
        var buffer = storedTabs[index].buffer
        guard buffer.replaceAll(with: text) else { return }
        if polishPresentation?.tabID == tabID { cancelPolish() }
        if !storedTabs[index].isDirty { objectWillChange.send() }
        storedTabs[index].buffer = buffer
        storedTabs[index].isDirty = true
        recordEdit(to: storedTabs[index].url)
        enqueueRecoveryDraft(for: storedTabs[index])
        scheduleAutosave(for: tabID)
        scheduleEditorRefresh(for: tabID)
    }

    func updateSelection(_ selection: NSRange, for tabID: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }),
              tabs[index].selection != selection else { return }
        if polishPresentation?.tabID == tabID { cancelPolish() }
        if (storedTabs[index].selection.length == 0) != (selection.length == 0) {
            objectWillChange.send()
        }
        storedTabs[index].selection = selection
        scheduleEditorRefresh(for: tabID)
        guard workspaceURL != nil, !isRestoringSession else { return }
        selectionSaveTask?.cancel()
        selectionSaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            self?.persistSession()
        }
    }

    // 停笔后统一更新字数和图片预览。拼音候选仍在变化时，等组字结束再排队。
    private func scheduleEditorRefresh(for tabID: UUID) {
        guard tabID == selectedTabID else { return }
        editorRefreshTask?.cancel()
        editorRefreshTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            guard let self, !self.composingTabIDs.contains(tabID) else { return }
            self.editorRefreshTask = nil
            self.objectWillChange.send()
        }
    }

    func setComposition(_ isComposing: Bool, for tabID: UUID) {
        guard tabs.contains(where: { $0.id == tabID }) else {
            composingTabIDs.remove(tabID)
            return
        }
        if isComposing {
            if polishPresentation?.tabID == tabID { cancelPolish() }
            composingTabIDs.insert(tabID)
        } else {
            composingTabIDs.remove(tabID)
            if editorRefreshTask != nil { scheduleEditorRefresh(for: tabID) }
            if deferredChecks.remove(tabID) != nil { scheduleExternalCheck(tabID) }
        }
    }

    func saveSelectedNow() {
        guard let selectedTabID else { return }
        if selectedFileNeedsFolderAccess {
            authorizeSelectedFileFolder()
            return
        }
        saveTasks[selectedTabID]?.cancel()
        saveTasks[selectedTabID] = nil
        save(tabID: selectedTabID)
        if let index = tabs.firstIndex(where: { $0.id == selectedTabID }), !tabs[index].isDirty {
            showStatus("已保存")
        }
    }

    func saveAllNow() {
        for id in tabs.filter(\.isDirty).map(\.id) {
            saveTasks[id]?.cancel()
            saveTasks[id] = nil
            save(tabID: id)
        }
        let blocked = tabs.filter { $0.isDirty && fileFolderAuthorizationRequiredPaths.contains($0.url.path) }
        if !blocked.isEmpty {
            alertMessage = "以下稿件还需要所在文件夹的权限，未写回原文件：" +
                blocked.map { $0.url.lastPathComponent }.joined(separator: "、")
        }
    }

    func prepareForTermination() -> Bool {
        guard composingTabIDs.isEmpty else {
            alertMessage = "请先完成或取消当前中文输入，再退出猫头鹰编辑器。"
            return false
        }
        saveAllNow()
        cancelPolish()
        persistSession()
        guard retryFailedRecoveryDrafts() else {
            alertMessage = "还有稿件没有可验证的安全副本。猫头鹰编辑器已取消退出，请先另存。"
            return false
        }
        return true
    }

    func reloadExternalVersion() {
        guard let conflict else { return }
        reloadExternalVersion(conflictID: conflict.id)
    }

    func reloadExternalVersion(conflictID: UUID) {
        guard let conflict, conflict.id == conflictID else { return }
        guard !composingTabIDs.contains(conflict.tabID) else {
            alertMessage = "请先完成或取消当前中文输入，再载入磁盘版本。"
            return
        }
        guard let index = tabs.firstIndex(where: { $0.id == conflict.tabID }) else {
            self.conflict = nil
            presentNextPendingConflict()
            return
        }

        do {
            let snapshot = try readStableDiskSnapshot(at: tabs[index].url)
            let decoded = snapshot.decoded
            guard snapshot.fingerprint == conflict.externalFingerprint else {
                self.conflict = DocumentConflict(
                    tabID: conflict.tabID,
                    filename: conflict.filename,
                    myText: tabs[index].buffer.text,
                    externalText: decoded.text,
                    externalFingerprint: snapshot.fingerprint
                )
                showStatus("磁盘版本又有更新，请重新确认")
                return
            }
            if tabs[index].requiresRecoveryDecision {
                _ = try versionStore.create(
                    sourcePath: tabs[index].url.path,
                    text: tabs[index].buffer.text,
                    revision: tabs[index].buffer.revision,
                    reason: .beforeConflict
                )
            }
            var loadedTab = tabs[index]
            loadedTab.buffer = RevisionedText(text: decoded.text)
            loadedTab.format = decoded.format
            loadedTab.diskFingerprint = snapshot.fingerprint
            loadedTab.isDirty = false
            loadedTab.requiresRecoveryDecision = false
            loadedTab.selection = clampedSelection(
                loadedTab.selection,
                text: decoded.text
            )
            guard persistRecoveryDraft(for: loadedTab) else {
                alertMessage = "无法为磁盘版本写入安全恢复稿；冲突仍保留，请先另存。"
                return
            }
            invalidatePolishHistory(loadedTab.id)
            tabs[index] = loadedTab
            refreshOrphanRecoveryDraftCount()
            self.conflict = nil
            presentNextPendingConflict()
            showStatus("已载入外部版本")
        } catch {
            alertMessage = "无法载入外部版本：\(error.localizedDescription)"
        }
    }

    func requestOverwriteWithMyVersion(conflictID: UUID) {
        guard let conflict,
              conflict.id == conflictID,
              let tab = tabs.first(where: { $0.id == conflict.tabID }),
              tab.buffer.text == conflict.myText else { return }
        overwriteConfirmation = OverwriteConfirmation(
            conflictID: conflict.id,
            tabID: conflict.tabID,
            revision: tab.buffer.revision,
            myText: conflict.myText,
            filename: conflict.filename
        )
    }

    func cancelOverwriteWithMyVersion(confirmationID: UUID) {
        guard overwriteConfirmation?.id == confirmationID else { return }
        overwriteConfirmation = nil
    }

    func confirmOverwriteWithMyVersion(
        confirmationID: UUID,
        conflictID: UUID,
        typedFilename: String
    ) {
        guard var confirmation = overwriteConfirmation,
              confirmation.id == confirmationID,
              confirmation.conflictID == conflictID,
              typedFilename == confirmation.filename,
              !confirmation.isCommitting,
              let conflict,
              conflict.id == conflictID else { return }

        guard let index = tabs.firstIndex(where: { $0.id == conflict.tabID }) else {
            self.conflict = nil
            presentNextPendingConflict()
            return
        }
        guard confirmation.tabID == conflict.tabID,
              confirmation.revision == tabs[index].buffer.revision,
              confirmation.myText == conflict.myText,
              tabs[index].buffer.text == conflict.myText else {
            self.conflict = DocumentConflict(
                tabID: conflict.tabID,
                filename: conflict.filename,
                myText: tabs[index].buffer.text,
                externalText: conflict.externalText,
                externalFingerprint: conflict.externalFingerprint
            )
            showStatus("当前稿件已变化，请重新检查差异")
            return
        }

        confirmation.isCommitting = true
        overwriteConfirmation = confirmation

        do {
            let latestSnapshot = try readStableDiskSnapshot(at: tabs[index].url)
            let latestDecoded = latestSnapshot.decoded
            let latestFingerprint = latestSnapshot.fingerprint
            guard latestFingerprint == conflict.externalFingerprint else {
                self.conflict = DocumentConflict(
                    tabID: conflict.tabID,
                    filename: conflict.filename,
                    myText: tabs[index].buffer.text,
                    externalText: latestDecoded.text,
                    externalFingerprint: latestFingerprint
                )
                showStatus("磁盘版本又有更新，请重新确认")
                return
            }

            let tabSnapshot = tabs[index]
            _ = try versionStore.create(
                sourcePath: tabSnapshot.url.path,
                text: latestDecoded.text,
                revision: tabSnapshot.buffer.revision,
                reason: .beforeConflict
            )

            let data = TextFileCodec.encode(
                tabSnapshot.buffer.text,
                preserving: tabSnapshot.format
            )
            let savedFormat = try? TextFileCodec.decode(data).format
            switch saveCoordinator.save(
                data,
                to: tabSnapshot.url,
                expectedFingerprint: latestFingerprint
            ) {
            case .saved(let fingerprint):
                guard let currentIndex = tabs.firstIndex(where: { $0.id == tabSnapshot.id }) else {
                    return
                }
                tabs[currentIndex].diskFingerprint = fingerprint
                if let savedFormat {
                    tabs[currentIndex].format = savedFormat
                }
                observe(tabs[currentIndex])
                missingFileAlerts.remove(tabSnapshot.url.path)
                if tabs[currentIndex].buffer.revision == tabSnapshot.buffer.revision {
                    tabs[currentIndex].requiresRecoveryDecision = false
                    tabs[currentIndex].isDirty = false
                    _ = persistRecoveryDraft(for: tabs[currentIndex])
                    tabs[currentIndex].lastVersionAt = DocumentSave.periodicVersion(
                        for: tabs[currentIndex], in: versionStore
                    )
                    self.conflict = nil
                    presentNextPendingConflict()
                    showStatus("已用当前稿件替换磁盘版本")
                } else {
                    tabs[currentIndex].isDirty = true
                    tabs[currentIndex].requiresRecoveryDecision = true
                    _ = persistRecoveryDraft(for: tabs[currentIndex])
                    self.conflict = DocumentConflict(
                        tabID: tabSnapshot.id,
                        filename: tabSnapshot.title,
                        myText: tabs[currentIndex].buffer.text,
                        externalText: tabSnapshot.buffer.text,
                        externalFingerprint: fingerprint
                    )
                    showStatus("稿件在覆盖期间又有编辑，请重新确认")
                }
            case .conflict:
                let refreshed = try readStableDiskSnapshot(at: tabSnapshot.url)
                self.conflict = DocumentConflict(
                    tabID: tabSnapshot.id,
                    filename: tabSnapshot.title,
                    myText: tabs.first(where: { $0.id == tabSnapshot.id })?.buffer.text
                        ?? tabSnapshot.buffer.text,
                    externalText: refreshed.decoded.text,
                    externalFingerprint: refreshed.fingerprint
                )
                showStatus("磁盘版本又有更新，请重新确认")
            case .missing:
                overwriteConfirmation?.failureMessage = "磁盘文件已被删除，未执行覆盖。请取消后另存。"
            case .readOnly:
                overwriteConfirmation?.failureMessage = "磁盘文件当前不可写，未执行覆盖。"
            case .failure(let message):
                overwriteConfirmation?.failureMessage = "覆盖失败（\(message)），冲突与恢复稿仍保留。"
            }
        } catch {
            overwriteConfirmation?.failureMessage = "无法保留外部版本，未执行覆盖。"
        }
    }

    func saveMyVersionAs() {
        guard let conflict else { return }
        saveMyVersionAs(conflictID: conflict.id)
    }

    func saveMyVersionAs(conflictID: UUID) {
        guard let conflict, conflict.id == conflictID else { return }
        guard let index = tabs.firstIndex(where: { $0.id == conflict.tabID }) else {
            self.conflict = nil
            presentNextPendingConflict()
            return
        }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = tabs[index].url.deletingPathExtension()
            .lastPathComponent + "-冲突副本.md"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        _ = saveMyVersionAs(conflictID: conflict.id, to: destination)
    }

    @discardableResult
    func saveMyVersionAs(conflictID: UUID, to destination: URL) -> Bool {
        guard conflict?.id == conflictID,
              ensureDocumentFolderAccess(destination.deletingLastPathComponent()) else { return false }
        defer { releaseUnusedDocumentFolderAccess() }
        guard let conflict, conflict.id == conflictID else { return false }
        guard let index = tabs.firstIndex(where: { $0.id == conflict.tabID }) else {
            self.conflict = nil
            presentNextPendingConflict()
            return false
        }
        let format = tabs[index].format
        let data = TextFileCodec.encode(tabs[index].buffer.text, preserving: format)
        switch saveCoordinator.save(
            data,
            to: destination.standardizedFileURL,
            expectedFingerprint: nil
        ) {
        case .saved:
            reloadExternalVersion(conflictID: conflict.id)
            showStatus("我的版本已另存")
            return true
        case .conflict:
            alertMessage = "目标文件已存在，没有覆盖。"
        case .missing, .readOnly, .failure:
            alertMessage = "无法另存冲突副本。"
        }
        return false
    }

    func saveSelectedAs() {
        guard let selectedTabID,
              let index = tabs.firstIndex(where: { $0.id == selectedTabID }) else { return }
        let panel = NSSavePanel()
        panel.title = "稿件另存为"
        panel.message = "会新建文件，不覆盖已有文件。图片等相对路径保持原样，附件不会一起复制。"
        panel.directoryURL = tabs[index].url.deletingLastPathComponent()
        panel.nameFieldStringValue = tabs[index].url.lastPathComponent
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        guard ensureDocumentFolderAccess(destination.deletingLastPathComponent()) else { return }
        _ = saveTabAs(tabID: selectedTabID, to: destination)
    }

    @discardableResult
    func saveTabAs(tabID: UUID, to destination: URL) -> Bool {
        finishAutosave(for: tabID)
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return false }
        let destination = destination.standardizedFileURL
        guard ["md", "markdown"].contains(destination.pathExtension.lowercased()) else {
            alertMessage = "请选择新的 Markdown 文件。"
            return false
        }
        guard !tabs.contains(where: {
            $0.id != tabID && $0.url.standardizedFileURL == destination
        }) else {
            alertMessage = "另一个标签正在使用这个路径，请先处理或关闭它。"
            return false
        }

        let snapshot = tabs[index]
        do {
            if let destinationRecovery = try recoveryStore.load(sourcePath: destination.path),
               !(destination == snapshot.url.standardizedFileURL
                    && destinationRecovery.text.utf8.elementsEqual(snapshot.buffer.text.utf8)) {
                alertMessage = "这个路径还有一份未取回的恢复稿，请先从恢复中心导出。"
                return false
            }
        } catch {
            alertMessage = "无法确认目标路径的恢复稿状态，已取消另存。"
            return false
        }

        saveTasks[tabID]?.cancel()
        saveTasks[tabID] = nil
        let data = TextFileCodec.encode(snapshot.buffer.text, preserving: snapshot.format)
        let sourceWasMissing = !FileManager.default.fileExists(atPath: snapshot.url.path)
        let relocationPlan: VersionRelocationPlan?
        if sourceWasMissing {
            do {
                relocationPlan = try versionStore.prepareRelocation(
                    sourcePath: snapshot.url.standardizedFileURL.path,
                    to: destination.path,
                    scope: .file
                )
            } catch {
                alertMessage = "无法准备新路径的完整版本记录，另存已取消。"
                return false
            }
        } else {
            relocationPlan = nil
        }
        switch saveCoordinator.save(data, to: destination, expectedFingerprint: nil) {
        case .saved(let fingerprint):
            let oldURL = tabs[index].url
            if let relocationPlan {
                do {
                    _ = try versionStore.completeRelocation(relocationPlan)
                } catch VersionRelocationError.preparedDestinationUnavailable {
                    alertMessage = "新文件已创建，但版本记录校验失败；原标签和恢复稿仍保留。"
                    return false
                } catch {
                    alertMessage = "新文件已创建；新旧路径都保留了版本记录，请稍后整理。"
                }
            }
            do {
                _ = try versionStore.create(
                    sourcePath: destination.path,
                    text: snapshot.buffer.text,
                    revision: snapshot.buffer.revision,
                    reason: .beforeMove
                )
            } catch {
                alertMessage = "稿件已另存，但版本记录迁移失败；旧记录仍保留。"
            }
            stopObserving(tabID)
            tabs[index].url = destination
            if let saved = try? TextFileCodec.decode(data) {
                tabs[index].format = saved.format
            }
            tabs[index].diskFingerprint = fingerprint
            tabs[index].isDirty = false
            tabs[index].requiresRecoveryDecision = false
            fileFolderAuthorizationRequiredPaths.remove(oldURL.path)
            releaseUnusedDocumentFolderAccess()
            observe(tabs[index])
            if monitorTask != nil { scheduleExternalCheck(tabID) }
            missingFileAlerts.remove(oldURL.path)
            if persistRecoveryDraft(for: tabs[index]) {
                try? recoveryStore.remove(sourcePath: oldURL.path)
            }
            reloadFileTree()
            persistSession()
            showStatus("已另存为 \(destination.lastPathComponent)")
            return true
        case .conflict:
            if let relocationPlan { try? versionStore.cancelRelocation(relocationPlan) }
            alertMessage = "目标文件已存在，没有覆盖。"
        case .missing, .readOnly, .failure:
            if let relocationPlan { try? versionStore.cancelRelocation(relocationPlan) }
            alertMessage = "无法另存稿件，本地恢复稿仍保留。"
        }
        return false
    }

    func showRecoveryCenter() {
        let drafts = orphanRecoveryDrafts()
        guard !drafts.isEmpty else {
            recoveryPresentation = nil
            showStatus("没有需要取回的恢复稿")
            return
        }
        recoveryPresentation = RecoveryCenterPresentation(drafts: drafts)
    }

    func copyRecoveryDraft(_ draft: RecoveryDraft) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(draft.text, forType: .string)
        showStatus("恢复稿全文已复制")
    }

    func saveRecoveryDraftAs(_ draft: RecoveryDraft) {
        let panel = NSSavePanel()
        panel.title = "导出恢复稿"
        panel.message = "将恢复内容新建为 UTF-8 Markdown；原恢复稿仍保留。"
        let originalName = URL(fileURLWithPath: draft.sourcePath)
            .deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(originalName)-恢复.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        _ = exportRecoveryDraft(draft, to: destination)
    }

    @discardableResult
    func exportRecoveryDraft(_ draft: RecoveryDraft, to destination: URL) -> Bool {
        guard ["md", "markdown"].contains(destination.pathExtension.lowercased()) else {
            alertMessage = "恢复稿只能导出为 Markdown 文件。"
            return false
        }
        switch saveCoordinator.save(
            Data(draft.text.utf8),
            to: destination.standardizedFileURL,
            expectedFingerprint: nil
        ) {
        case .saved:
            showStatus("恢复稿已导出，原副本仍保留")
            return true
        case .conflict:
            alertMessage = "目标文件已存在，没有覆盖。"
        case .missing, .readOnly, .failure:
            alertMessage = "无法导出恢复稿，原副本仍保留。"
        }
        return false
    }

    func createMarkdownFile(in directory: URL? = nil) {
        guard let workspaceURL else { return }
        guard var name = requestName(
            title: "新建 Markdown",
            message: "文件会直接创建在本地工作区。",
            defaultValue: "未命名.md"
        ) else { return }
        if URL(fileURLWithPath: name).pathExtension.isEmpty { name += ".md" }

        do {
            let operations = try WorkspaceFileOperations(workspaceRoot: workspaceURL)
            let parent = try relativeDirectoryPath(for: directory ?? workspaceURL)
            let destination = try operations.createFile(
                at: joinedRelativePath(parent, name),
                contents: Data()
            )
            reloadFileTree()
            openFile(WorkspaceFile(url: destination))
        } catch WorkspaceFileOperationsError.itemAlreadyExists {
            alertMessage = "已有同名文件，没有覆盖。"
        } catch {
            alertMessage = "无法新建文件：\(error.localizedDescription)"
        }
    }

    func createDirectory(in directory: URL? = nil) {
        guard let workspaceURL else { return }
        guard let name = requestName(
            title: "新建文件夹",
            message: "输入文件夹名称。",
            defaultValue: "新文件夹"
        ) else { return }

        do {
            let operations = try WorkspaceFileOperations(workspaceRoot: workspaceURL)
            let parent = try relativeDirectoryPath(for: directory ?? workspaceURL)
            _ = try operations.createDirectory(at: joinedRelativePath(parent, name))
            reloadFileTree()
        } catch WorkspaceFileOperationsError.itemAlreadyExists {
            alertMessage = "已有同名项目，没有覆盖。"
        } catch {
            alertMessage = "无法新建文件夹：\(error.localizedDescription)"
        }
    }

    func renameNode(_ node: WorkspaceNode) {
        guard let workspaceURL else { return }
        guard var name = requestName(
            title: "重命名",
            message: "原项目不会被其他同名项目覆盖。",
            defaultValue: node.name
        ) else { return }
        if node.kind == .markdown, URL(fileURLWithPath: name).pathExtension.isEmpty {
            name += ".md"
        }
        guard prepareTabsForRelocation(root: node.url) else { return }

        do {
            let operations = try WorkspaceFileOperations(workspaceRoot: workspaceURL)
            let sourcePath = try relativePath(for: node.url)
            let destinationURL = node.url.deletingLastPathComponent().appendingPathComponent(name)
            guard prepareRelocation(
                from: node.url,
                to: destinationURL,
                scope: node.isDirectory ? .directory : .file
            ) else { return }
            let destination = try operations.renameItem(at: sourcePath, to: name)
            finishRelocation(from: node.url, to: destination)
            reloadFileTree()
            persistSession()
        } catch WorkspaceFileOperationsError.itemAlreadyExists {
            cancelPreparedRelocation(from: node.url)
            alertMessage = "已有同名项目，没有覆盖。"
        } catch {
            cancelPreparedRelocation(from: node.url)
            alertMessage = "无法重命名：\(error.localizedDescription)"
        }
    }

    func moveNode(_ node: WorkspaceNode) {
        guard let workspaceURL else { return }
        let panel = NSOpenPanel()
        panel.title = "选择移动目标文件夹"
        panel.prompt = "移动到这里"
        panel.directoryURL = workspaceURL
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let directory = panel.url else { return }

        if node.isDirectory,
           (directory.standardizedFileURL == node.url.standardizedFileURL
            || directory.standardizedFileURL.path.hasPrefix(node.url.standardizedFileURL.path + "/")) {
            alertMessage = "文件夹不能移动到自己里面。"
            return
        }
        guard prepareTabsForRelocation(root: node.url) else { return }

        do {
            let operations = try WorkspaceFileOperations(workspaceRoot: workspaceURL)
            let sourcePath = try relativePath(for: node.url)
            let targetDirectory = try relativeDirectoryPath(for: directory)
            let destinationURL = directory.appendingPathComponent(node.name)
            guard prepareRelocation(
                from: node.url,
                to: destinationURL,
                scope: node.isDirectory ? .directory : .file
            ) else { return }
            let destination = try operations.moveItem(
                at: sourcePath,
                to: joinedRelativePath(targetDirectory, node.name)
            )
            finishRelocation(from: node.url, to: destination)
            reloadFileTree()
            persistSession()
        } catch WorkspaceFileOperationsError.pathOutsideWorkspace {
            cancelPreparedRelocation(from: node.url)
            alertMessage = "只能移动到当前工作区里面。"
        } catch WorkspaceFileOperationsError.itemAlreadyExists {
            cancelPreparedRelocation(from: node.url)
            alertMessage = "目标位置已有同名项目，没有覆盖。"
        } catch {
            cancelPreparedRelocation(from: node.url)
            alertMessage = "无法移动：\(error.localizedDescription)"
        }
    }

    func deleteNode(_ node: WorkspaceNode) {
        guard let workspaceURL else { return }
        let alert = NSAlert()
        alert.messageText = "把“\(node.name)”移到废纸篓？"
        alert.informativeText = "可以从 macOS 废纸篓恢复。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "移到废纸篓")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard prepareTabsForRelocation(root: node.url) else { return }

        do {
            let operations = try WorkspaceFileOperations(workspaceRoot: workspaceURL)
            try operations.deleteItem(at: relativePath(for: node.url))
            finishDeletion(root: node.url)
            reloadFileTree()
            persistSession()
        } catch {
            alertMessage = "无法移到废纸篓：\(error.localizedDescription)"
        }
    }

    func chooseAndInsertImage() {
        guard workspaceURL != nil, let targetTabID = selectedTabID else { return }
        let panel = NSOpenPanel()
        panel.title = "选择要放进稿件的图片"
        panel.allowedContentTypes = [.png, .jpeg, .gif]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }

        insertImageFile(sourceURL, for: targetTabID)
    }

    @discardableResult
    func insertImageFile(_ sourceURL: URL) -> Bool {
        guard let selectedTabID else { return false }
        return insertImageFile(sourceURL, for: selectedTabID)
    }

    @discardableResult
    func insertImageFile(_ sourceURL: URL, for tabID: UUID) -> Bool {
        do {
            guard let markdown = archiveImportedImage(.file(sourceURL), for: tabID) else {
                return false
            }
            try insertText(markdown, for: tabID)
            return true
        } catch {
            alertMessage = "无法插入图片：\(error.localizedDescription)"
            return false
        }
    }

    func archiveImportedImage(_ imported: EditorImageImport) -> String? {
        guard let selectedTabID else { return nil }
        return archiveImportedImage(imported, for: selectedTabID)
    }

    func archiveImportedImage(_ imported: EditorImageImport, for tabID: UUID) -> String? {
        guard let workspaceURL,
              let index = tabs.firstIndex(where: { $0.id == tabID }) else { return nil }
        guard contains(tabs[index].url, in: workspaceURL) else {
            alertMessage = "请先打开这篇稿件所在的文件夹，再插入图片。"
            return nil
        }
        do {
            let manager = try AssetManager(workspaceRoot: workspaceURL)
            let workspaceRelativePath: String
            switch imported {
            case .file(let sourceURL):
                let hasAccess = sourceURL.startAccessingSecurityScopedResource()
                defer { if hasAccess { sourceURL.stopAccessingSecurityScopedResource() } }
                workspaceRelativePath = try manager.archiveImage(at: sourceURL)
            case .pngData(let data, let suggestedFilename):
                workspaceRelativePath = try manager.archiveImage(
                    data: data,
                    originalFilename: suggestedFilename
                )
            }

            let relativePath = try documentRelativePath(
                toWorkspacePath: workspaceRelativePath,
                from: tabs[index].url
            )
            let archivedFilename = URL(fileURLWithPath: workspaceRelativePath)
                .lastPathComponent
            let alt = URL(fileURLWithPath: archivedFilename)
                .deletingPathExtension()
                .lastPathComponent
                .unicodeScalars
                .filter { $0.value >= 0x20 && $0.value != 0x7F }
                .map(String.init)
                .joined()
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "]", with: "\\]")
            let escapedRelativePath = markdownDestinationPath(relativePath)
            let destination = escapedRelativePath.contains(where: \.isWhitespace)
                ? "<\(escapedRelativePath)>"
                : escapedRelativePath
            reloadFileTree()
            showStatus("图片已归档到 assets")
            return "![\(alt)](\(destination))"
        } catch {
            alertMessage = "无法归档图片：\(error.localizedDescription)"
            return nil
        }
    }

    var selectedImagePreviewRequest: ImagePreviewRequest? {
        guard let workspaceURL, let index = selectedTabIndex else { return nil }
        let tab = tabs[index]
        return ImagePreviewRequest(
            documentID: tab.id,
            workspaceURL: workspaceURL,
            documentURL: tab.url,
            location: tab.selection.location,
            revision: tab.buffer.revision,
            text: tab.buffer.text
        )
    }

    func selectedImagePreviewURL() -> URL? {
        selectedImagePreviewRequest?.resolvedURL()
    }

    func copyRichTextToClipboard(pasteboard: NSPasteboard = .general) {
        guard let index = selectedTabIndex else { return }
        let tab = tabs[index]
        let source = tab.buffer.text as NSString
        let range = clampedSelection(tab.selection, text: tab.buffer.text)
        let markdown = range.length > 0 ? source.substring(with: range) : tab.buffer.text
        let payload = MarkdownRichTextExporter.export(markdown)
        pasteboard.clearContents()
        pasteboard.setString(payload.plainText, forType: .string)
        pasteboard.setData(Data(payload.html.utf8), forType: .html)
        showStatus(range.length > 0 ? "所选内容已复制为富文本" : "全文已复制为富文本")
    }

    func showVersionHistory() {
        if let selectedTabID { finishAutosave(for: selectedTabID) }
        guard let index = selectedTabIndex else { return }
        do {
            let versions = try versionStore.versions(sourcePath: tabs[index].url.path)
            historyPresentation = VersionHistoryPresentation(
                tabID: tabs[index].id,
                filename: tabs[index].url.lastPathComponent,
                versions: versions
            )
        } catch {
            alertMessage = "无法读取版本记录：\(error.localizedDescription)"
        }
    }

    func createManualVersion() {
        if let selectedTabID { finishAutosave(for: selectedTabID) }
        guard let index = selectedTabIndex else { return }
        do {
            let version = try versionStore.create(
                sourcePath: tabs[index].url.path,
                text: tabs[index].buffer.text,
                revision: tabs[index].buffer.revision,
                reason: .manual
            )
            tabs[index].lastVersionAt = version.createdAt
            showStatus("已创建版本快照")
        } catch {
            alertMessage = "无法创建版本快照：\(error.localizedDescription)"
        }
    }

    func restoreVersion(_ version: DocumentVersion, tabID: UUID) {
        finishAutosave(for: tabID)
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
            historyPresentation = nil
            return
        }
        guard !composingTabIDs.contains(tabID) else {
            alertMessage = "请先完成或取消当前中文输入，再恢复历史版本。"
            return
        }
        guard !tabs[index].requiresRecoveryDecision,
              conflict?.tabID != tabID,
              !pendingConflictTabIDs.contains(tabID) else {
            alertMessage = "请先处理当前的文件冲突，再恢复历史版本。"
            return
        }
        do {
            _ = try versionStore.create(
                sourcePath: tabs[index].url.path,
                text: tabs[index].buffer.text,
                revision: tabs[index].buffer.revision,
                reason: .beforeRestore
            )
            invalidatePolishHistory(tabID)
            tabs[index].buffer.replaceAll(with: version.text)
            tabs[index].selection = NSRange(location: 0, length: 0)
            tabs[index].isDirty = true
            persistRecoveryDraft(for: tabs[index])
            scheduleAutosave(for: tabID)
            historyPresentation = nil
            showStatus("旧版本已恢复，正在保存")
        } catch {
            alertMessage = "无法恢复版本：\(error.localizedDescription)"
        }
    }

    private func insertText(_ insertion: String, for tabID: UUID) throws {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let selection = clampedSelection(tabs[index].selection, text: tabs[index].buffer.text)
        let proposal = EditProposal(
            expectedRevision: tabs[index].buffer.revision,
            range: TextRange(
                lowerBound: selection.location,
                upperBound: NSMaxRange(selection)
            ),
            replacement: insertion
        )
        try tabs[index].buffer.apply(proposal)
        recordEdit(to: tabs[index].url)
        if polishPresentation?.tabID == tabID { cancelPolish() }
        writingStyle.edit(id: tabID, range: selection, length: insertion.utf16.count, origin: .other)
        tabs[index].selection = NSRange(
            location: selection.location + (insertion as NSString).length,
            length: 0
        )
        tabs[index].isDirty = true
        persistRecoveryDraft(for: tabs[index])
        scheduleAutosave(for: tabs[index].id)
    }

    private func scheduleAutosave(for tabID: UUID) {
        saveTasks[tabID]?.cancel()
        saveTasks[tabID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            self?.saveTasks[tabID] = nil
            self?.save(tabID: tabID, automatic: true)
        }
    }

    private func finishAutosave(for tabID: UUID) {
        guard let job = autosaves.removeValue(forKey: tabID) else { return }
        acceptSave(job.result(), for: job.snapshot, automatic: true)
    }

    private func save(tabID: UUID, automatic: Bool = false) {
        if automatic, autosaves[tabID] != nil {
            scheduleAutosave(for: tabID)
            return
        }
        finishAutosave(for: tabID)
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        guard tabs[index].isDirty else { return }
        guard !fileFolderAuthorizationRequiredPaths.contains(tabs[index].url.path) else { return }
        let snapshot = tabs[index]

        if snapshot.requiresRecoveryDecision
            || conflict?.tabID == snapshot.id
            || pendingConflictTabIDs.contains(snapshot.id) {
            presentConflict(for: snapshot)
            return
        }

        if automatic {
            autosaves[tabID] = AutosaveJob(snapshot, versions: versionStore) { [weak self] job in
                guard let self, self.autosaves[tabID] === job else { return }
                self.finishAutosave(for: tabID)
            }
        } else {
            acceptSave(DocumentSave(snapshot, versions: versionStore), for: snapshot, automatic: false)
        }
    }

    private func acceptSave(_ save: DocumentSave, for snapshot: DocumentTab, automatic: Bool) {
        guard let currentIndex = tabs.firstIndex(where: { $0.id == snapshot.id && $0.url == snapshot.url }) else { return }
        switch save.result {
        case .saved(let fingerprint):
            storedTabs[currentIndex].diskFingerprint = fingerprint
            storedTabs[currentIndex].lastVersionAt = save.versionDate
            if let format = save.format { storedTabs[currentIndex].format = format }
            observe(tabs[currentIndex])
            missingFileAlerts.remove(snapshot.url.path)
            if tabs[currentIndex].buffer.revision == snapshot.buffer.revision {
                tabs[currentIndex].isDirty = false
                writingStyle.saved(tabs[currentIndex])
                if !automatic || tabsWithoutRecoveryDraft.contains(snapshot.id) || recoveryWrites[snapshot.id] != nil {
                    _ = persistRecoveryDraft(for: tabs[currentIndex])
                }
            }
        case .conflict:
            presentConflict(for: tabs[currentIndex])
        case .missing:
            alertMessage = "\(snapshot.title) 已被从磁盘删除。草稿仍保留，请另存。"
        case .readOnly:
            alertMessage = "\(snapshot.title) 当前不可写，草稿已保留。"
        case .failure(let message):
            alertMessage = "保存失败（\(message)），原文件没有被截断。"
        }
    }

    private func presentConflict(for tab: DocumentTab) {
        if conflict?.tabID == tab.id || pendingConflictTabIDs.contains(tab.id) { return }
        guard conflict == nil else {
            pendingConflictTabIDs.append(tab.id)
            return
        }
        do {
            let snapshot = try readStableDiskSnapshot(at: tab.url)
            let decoded = snapshot.decoded
            let fingerprint = snapshot.fingerprint
            _ = try versionStore.create(
                sourcePath: tab.url.path,
                text: tab.buffer.text,
                revision: tab.buffer.revision,
                reason: .beforeConflict
            )
            if let index = tabs.firstIndex(where: { $0.id == tab.id }) {
                tabs[index].requiresRecoveryDecision = true
            }
            conflict = DocumentConflict(
                tabID: tab.id,
                filename: tab.url.lastPathComponent,
                myText: tab.buffer.text,
                externalText: decoded.text,
                externalFingerprint: fingerprint
            )
        } catch {
            alertMessage = "检测到外部修改，但无法读取新版本。本地草稿已保留。"
        }
    }

    private func presentNextPendingConflict() {
        guard conflict == nil else { return }
        while !pendingConflictTabIDs.isEmpty {
            let tabID = pendingConflictTabIDs.removeFirst()
            guard let tab = tabs.first(where: { $0.id == tabID }), tab.isDirty else { continue }
            presentConflict(for: tab)
            if conflict != nil { return }
        }
    }

    private func readStableDiskSnapshot(
        at url: URL
    ) throws -> (decoded: DecodedTextFile, fingerprint: DiskFingerprint) {
        try Self.readSnapshot(at: url, afterDiskDataRead: afterDiskDataRead)
    }

    nonisolated private static func readSnapshot(
        at url: URL,
        afterDiskDataRead: ((URL) -> Void)? = nil,
        attempts: Int = 3
    ) throws -> (decoded: DecodedTextFile, fingerprint: DiskFingerprint) {
        for _ in 0..<max(1, attempts) {
            let data = try Data(contentsOf: url)
            afterDiskDataRead?(url)
            let after = try DiskFingerprint.make(for: url)
            if DiskFingerprint.make(for: data).hasSameContent(as: after) {
                return (try TextFileCodec.decode(data), after)
            }
        }
        throw CocoaError(.fileReadUnknown)
    }

    private func recoveryDraft(for tab: DocumentTab) -> RecoveryDraft {
        RecoveryDraft(
            sourcePath: tab.url.path,
            text: tab.buffer.text,
            revision: tab.buffer.revision,
            updatedAt: Date()
        )
    }

    private func enqueueRecoveryDraft(for tab: DocumentTab) {
        let id = tab.id
        let token = UUID()
        let work = recoveryStore.enqueueSave(recoveryDraft(for: tab)) { [weak self] succeeded in
            Task { @MainActor in
                guard let self, self.recoveryWrites[id]?.token == token else { return }
                self.recoveryWrites[id] = nil
                if succeeded {
                    self.tabsWithoutRecoveryDraft.remove(id)
                } else {
                    self.tabsWithoutRecoveryDraft.insert(id)
                    self.alertMessage = "无法写入恢复草稿，请立即按 ⌘S 保存。"
                }
            }
        }
        recoveryWrites.updateValue((token, work), forKey: id)?.work.cancel()
    }

    @discardableResult
    private func persistRecoveryDraft(for tab: DocumentTab) -> Bool {
        recoveryWrites.removeValue(forKey: tab.id)?.work.cancel()
        do {
            try recoveryStore.save(recoveryDraft(for: tab))
            tabsWithoutRecoveryDraft.remove(tab.id)
            return true
        } catch {
            tabsWithoutRecoveryDraft.insert(tab.id)
            alertMessage = "无法写入恢复草稿，请立即按 ⌘S 保存。"
            return false
        }
    }

    private func retryFailedRecoveryDrafts() -> Bool {
        for id in tabsWithoutRecoveryDraft.union(recoveryWrites.keys) {
            if let tab = tabs.first(where: { $0.id == id }) {
                _ = persistRecoveryDraft(for: tab)
            } else {
                tabsWithoutRecoveryDraft.remove(id)
            }
        }
        return tabsWithoutRecoveryDraft.isEmpty
    }

    func orphanRecoveryDrafts() -> [RecoveryDraft] {
        Self.findOrphans(in: recoveryStore, excluding: Set(tabs.map { $0.url.path }))
    }

    nonisolated private static func findOrphans(
        in store: RecoveryStore, excluding openPaths: Set<String>,
        onRedundant: (@Sendable (RecoveryDraft) -> Void)? = nil
    ) -> [RecoveryDraft] {
        (try? store.loadAll())?.filter { draft in
            guard !Task.isCancelled, !openPaths.contains(draft.sourcePath) else { return false }
            let url = URL(fileURLWithPath: draft.sourcePath)
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? TextFileCodec.decode(data) else { return true }
            guard decoded.text.utf8.elementsEqual(draft.text.utf8) else { return true }
            onRedundant?(draft)
            return false
        } ?? []
    }

    private func refreshOrphanRecoveryDraftCount() {
        let cutoff = lastOrphanRecoveryScanAt == nil ? cleanupCutoff : Date.distantPast
        lastOrphanRecoveryScanAt = workspaceTreeCurrentDate()
        orphanScan?.cancel()
        let store = recoveryStore
        let open = Set(tabs.map { $0.url.path })
        orphanScan = Task { [weak self] in
            let scan = Task.detached(priority: .utility) { [weak self] in
                Self.findOrphans(in: store, excluding: open) { [weak self] draft in
                    guard draft.updatedAt < cutoff, !Task.isCancelled else { return }
                    Task { @MainActor in
                        guard let self, self.restorationTask == nil,
                              !self.tabs.contains(where: { $0.url.path == draft.sourcePath }) else { return }
                        store.enqueueRemovalIfUnchanged(draft)
                    }
                }
            }
            let drafts = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            guard !Task.isCancelled, let self else { return }
            let current = Set(self.tabs.map { $0.url.path })
            let count = drafts.filter { !current.contains($0.sourcePath) }.count
            if self.orphanRecoveryDraftCount != count { self.orphanRecoveryDraftCount = count }
        }
    }

    private func refreshOrphanRecoveryDraftCountIfStale() {
        guard restorationTask == nil else { return }
        if let last = lastOrphanRecoveryScanAt, workspaceTreeCurrentDate().timeIntervalSince(last) < 30 {
            return
        }
        refreshOrphanRecoveryDraftCount()
    }

    private func observe(_ tab: DocumentTab) {
        guard monitorTask != nil else { return }
        let id = tab.id
        monitors[id] = DocumentMonitor(url: tab.url) { [weak self] in
            self?.scheduleExternalCheck(id)
        }
    }

    private func stopObserving(_ id: UUID) {
        monitors[id] = nil
        externalChecks.removeValue(forKey: id)?.cancel()
        deferredChecks.remove(id)
    }

    private func startMonitoring() {
        monitorTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self else { return }
                self.requestFileTreeReload(force: false)
                self.refreshOrphanRecoveryDraftCountIfStale()
                tick = (tick + 1) % 15
                // 事件通知为主。未能监听的文件单独重试，所有标签每 30 秒再后台复核一次。
                for tab in self.tabs where tick == 0 || self.monitors[tab.id] == nil {
                    if self.externalChecks[tab.id] == nil { self.scheduleExternalCheck(tab.id) }
                }
            }
        }
    }

    private func scheduleExternalCheck(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        externalChecks[id]?.cancel()
        let url = tab.url
        let original = tab.diskFingerprint
        externalChecks[id] = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            guard let before = self?.tabs.first(where: { $0.id == id }), before.url == url else { return }
            // 原子替换后要先接上新文件再读，旧路径缺失时保留句柄用于确认改名。
            if self?.monitors[id]?.observes(url) != true, FileManager.default.fileExists(atPath: url.path) {
                self?.observe(before)
            }
            let checked = await Task.detached(priority: .utility) {
                Result { try DiskFingerprint.make(for: url) }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.externalChecks[id] = nil
            guard let current = self.tabs.first(where: { $0.id == id }), current.url == url else { return }
            guard !self.composingTabIDs.contains(id) else {
                self.deferredChecks.insert(id)
                return
            }
            if current.diskFingerprint != original {
                self.scheduleExternalCheck(id)
                return
            }
            self.checkExternalChange(for: id, checked: checked)
            if self.missingFileAlerts.contains(url.path) { self.monitors[id] = nil }
        }
    }

    private func followRename(of tab: DocumentTab) -> Bool {
        guard !tab.isDirty, !tab.requiresRecoveryDecision, let workspaceURL,
              contains(tab.url, in: workspaceURL),
              let newURL = monitors[tab.id]?.renamedSibling(of: tab.url),
              !tabs.contains(where: { $0.url == newURL }),
              !FileManager.default.fileExists(atPath: tab.url.path),
              let fingerprint = try? DiskFingerprint.make(for: newURL),
              fingerprint.hasSameContent(as: tab.diskFingerprint),
              prepareRelocation(from: tab.url, to: newURL, scope: .file) else { return false }
        finishRelocation(from: tab.url, to: newURL)
        persistSession()
        reloadFileTree()
        showStatus("稿件已改名为 \(newURL.lastPathComponent)")
        return true
    }

    func pollExternalChanges() {
        requestFileTreeReload(force: false)
        for id in tabs.map(\.id) { checkExternalChange(for: id) }
        refreshOrphanRecoveryDraftCountIfStale()
    }

    private func checkExternalChange(for tabID: UUID, checked: Result<DiskFingerprint, Error>? = nil) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        guard !composingTabIDs.contains(tabID) else { return }
        if autosaves[tabID] != nil {
            scheduleExternalCheck(tabID)
            return
        }
        let tab = tabs[index]
        do {
            let current = try checked?.get() ?? DiskFingerprint.make(for: tab.url)
            missingFileAlerts.remove(tab.url.path)
            guard current != tab.diskFingerprint else { return }
            if current.contentSHA256 == tab.diskFingerprint.contentSHA256 {
                tabs[index].diskFingerprint = current
            } else if tab.isDirty {
                presentConflict(for: tab)
            } else {
                let snapshot = try readStableDiskSnapshot(at: tab.url)
                let decoded = snapshot.decoded
                do {
                    let version = try versionStore.create(
                        sourcePath: tab.url.path,
                        text: tab.buffer.text,
                        revision: tab.buffer.revision,
                        reason: .beforeConflict
                    )
                    tabs[index].lastVersionAt = version.createdAt
                } catch {
                    tabs[index].isDirty = true
                    persistRecoveryDraft(for: tabs[index])
                    alertMessage = tabsWithoutRecoveryDraft.contains(tab.id)
                        ? "检测到外部更新，但无法保留当前内容；已停止自动载入，请立即另存。"
                        : "检测到外部更新，但版本记录写入失败；当前内容已放入恢复稿，请先处理冲突。"
                    return
                }
                var loadedTab = tabs[index]
                loadedTab.buffer = RevisionedText(text: decoded.text)
                loadedTab.format = decoded.format
                loadedTab.diskFingerprint = snapshot.fingerprint
                loadedTab.selection = clampedSelection(tab.selection, text: decoded.text)
                guard persistRecoveryDraft(for: loadedTab) else {
                    tabs[index].isDirty = true
                    _ = persistRecoveryDraft(for: tabs[index])
                    alertMessage = "检测到外部更新，但无法保留新版本；已停止自动载入，请先另存。"
                    return
                }
                invalidatePolishHistory(loadedTab.id)
                tabs[index] = loadedTab
                showStatus("\(tab.title) 已载入外部更新")
            }
        } catch CocoaError.fileReadNoSuchFile {
            if followRename(of: tab) { return }
            if missingFileAlerts.contains(tab.url.path), !tabsWithoutRecoveryDraft.contains(tab.id) { return }
            tabs[index].isDirty = true
            let recoverySaved = persistRecoveryDraft(for: tabs[index])
            if !missingFileAlerts.contains(tab.url.path) {
                missingFileAlerts.insert(tab.url.path)
                alertMessage = recoverySaved
                    ? "\(tab.title) 已在外部被删除；打开的内容已放入恢复稿，请另存。"
                    : "\(tab.title) 已在外部被删除，且无法写入恢复稿；已禁止丢弃，请立即另存。"
            }
        } catch TextFileCodecError.unsupportedEncoding {
            tabs[index].isDirty = true
            let recoverySaved = persistRecoveryDraft(for: tabs[index])
            alertMessage = recoverySaved
                ? "\(tab.title) 在外部变成了非 UTF-8 文件；打开的内容已放入恢复稿，没有载入或覆盖。"
                : "\(tab.title) 在外部变成了非 UTF-8 文件，且无法写入恢复稿；已禁止丢弃。"
        } catch {
            tabs[index].isDirty = true
            let recoverySaved = persistRecoveryDraft(for: tabs[index])
            alertMessage = recoverySaved
                ? "\(tab.title) 的磁盘文件当前无法读取；打开的内容已放入恢复稿，没有载入或覆盖。"
                : "\(tab.title) 的磁盘文件当前无法读取，且无法写入恢复稿；已禁止丢弃。"
        }
    }

    func prepareTabsForRelocation(root: URL) -> Bool {
        let affectedIDs = tabs.filter { isURL($0.url, under: root) }.map(\.id)
        guard affectedIDs.allSatisfy({ !composingTabIDs.contains($0) }) else {
            alertMessage = "请先完成或取消当前中文输入，再移动或删除。"
            return false
        }
        for id in affectedIDs {
            if let index = tabs.firstIndex(where: { $0.id == id }), tabs[index].isDirty {
                save(tabID: id)
            }
            guard let index = tabs.firstIndex(where: { $0.id == id }), !tabs[index].isDirty else {
                alertMessage = "先处理未保存或冲突的稿件，再移动这个项目。"
                return false
            }
            do {
                let current = try DiskFingerprint.make(for: tabs[index].url)
                if current != tabs[index].diskFingerprint {
                    if current.contentSHA256 == tabs[index].diskFingerprint.contentSHA256 {
                        tabs[index].diskFingerprint = current
                    } else {
                        presentConflict(for: tabs[index])
                        alertMessage = "文件在外部有更新，请先处理冲突再移动或删除。"
                        return false
                    }
                }
                _ = try versionStore.create(
                    sourcePath: tabs[index].url.path,
                    text: tabs[index].buffer.text,
                    revision: tabs[index].buffer.revision,
                    reason: .beforeMove
                )
            } catch {
                alertMessage = "无法保留移动或删除前的安全快照，操作已取消。"
                return false
            }
        }
        return true
    }

    func finishRelocation(from source: URL, to destination: URL) {
        let sourcePath = source.standardizedFileURL.path
        let plan = preparedRelocations.removeValue(forKey: sourcePath)
        relocateOpenTabs(from: source, to: destination)
        setRecentEdits(recentEditURLs.map { url in
            guard isURL(url, under: source) else { return url }
            let suffix = url.path.dropFirst(sourcePath.count)
            return URL(fileURLWithPath: destination.standardizedFileURL.path + suffix, isDirectory: false)
        })
        if let plan {
            do {
                _ = try versionStore.completeRelocation(plan)
            } catch {
                alertMessage = "文件已移动；新旧路径都保留了版本记录，请稍后重试整理。"
            }
        } else {
            do {
                _ = try versionStore.relocate(
                    sourcePath: sourcePath,
                    to: destination.standardizedFileURL.path
                )
            } catch {
                alertMessage = "文件已移动，但版本历史迁移失败；旧记录仍保留。"
            }
        }
    }

    func prepareRelocation(
        from source: URL,
        to destination: URL,
        scope: VersionRelocationScope
    ) -> Bool {
        let source = source.standardizedFileURL
        let destination = destination.standardizedFileURL
        guard validateRecoveryDestinations(from: source, to: destination) else { return false }
        do {
            let plan = try versionStore.prepareRelocation(
                sourcePath: source.path,
                to: destination.path,
                scope: scope
            )
            preparedRelocations[source.path] = plan
            return true
        } catch {
            alertMessage = "无法准备新路径的完整版本记录，移动已取消。"
            return false
        }
    }

    func cancelPreparedRelocation(from source: URL) {
        guard let plan = preparedRelocations.removeValue(
            forKey: source.standardizedFileURL.path
        ) else { return }
        try? versionStore.cancelRelocation(plan)
    }

    private func validateRecoveryDestinations(from source: URL, to destination: URL) -> Bool {
        for tab in tabs where isURL(tab.url, under: source) {
            let suffix = String(tab.url.standardizedFileURL.path.dropFirst(source.path.count))
            let targetPath = destination.path + suffix
            do {
                if let draft = try recoveryStore.load(sourcePath: targetPath),
                   draft.sourcePath != tab.url.path {
                    alertMessage = "目标路径还有未取回的恢复稿，请先从恢复中心导出。"
                    return false
                }
            } catch {
                alertMessage = "无法确认目标路径的恢复稿状态，移动已取消。"
                return false
            }
        }
        return true
    }

    private func relocateOpenTabs(from source: URL, to destination: URL) {
        for index in tabs.indices where isURL(tabs[index].url, under: source) {
            let oldURL = tabs[index].url
            let suffix = String(oldURL.standardizedFileURL.path.dropFirst(source.standardizedFileURL.path.count))
            let newURL = URL(fileURLWithPath: destination.standardizedFileURL.path + suffix)
            stopObserving(tabs[index].id)
            tabs[index].url = newURL
            observe(tabs[index])
            do {
                let disk = try readStableDiskSnapshot(at: newURL)
                if disk.fingerprint.hasSameContent(as: tabs[index].diskFingerprint) {
                    tabs[index].diskFingerprint = disk.fingerprint
                } else {
                    tabs[index].isDirty = true
                    tabs[index].requiresRecoveryDecision = false
                    persistRecoveryDraft(for: tabs[index])
                    presentConflict(for: tabs[index])
                }
            } catch {
                tabs[index].isDirty = true
                persistRecoveryDraft(for: tabs[index])
                alertMessage = "移动后无法核对文件内容；当前稿已保留，请先另存。"
            }
            if persistRecoveryDraft(for: tabs[index]) {
                try? recoveryStore.remove(sourcePath: oldURL.path)
            }
        }
    }

    func finishDeletion(root: URL) {
        setRecentEdits(recentEditURLs.filter { !isURL($0, under: root) })
        let removed = tabs.filter { isURL($0.url, under: root) }
        for tab in removed {
            stopObserving(tab.id)
            saveTasks[tab.id]?.cancel()
            saveTasks[tab.id] = nil
            tabsWithoutRecoveryDraft.remove(tab.id)
            // 这里刻意不删恢复稿：源文件已经进了废纸篓，这份草稿可能是正文仅存的
            // 一份，必须留在恢复中心可取回（见 OrphanRecoveryTests 的
            // 「删除磁盘文件后恢复稿仍从恢复中心可达」）。
        }
        let removedIDs = Set(removed.map(\.id))
        composingTabIDs.subtract(removedIDs)
        pendingConflictTabIDs.removeAll { removedIDs.contains($0) }
        if let conflict, removedIDs.contains(conflict.tabID) {
            self.conflict = nil
        }
        tabs.removeAll { removedIDs.contains($0.id) }
        if let selectedTabID, removedIDs.contains(selectedTabID) {
            self.selectedTabID = tabs.last?.id
        }
        presentNextPendingConflict()
        refreshOrphanRecoveryDraftCount()
    }

    private func isURL(_ candidate: URL, under root: URL) -> Bool {
        let candidatePath = candidate.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }

    private func requestName(
        title: String,
        message: String,
        defaultValue: String
    ) -> String? {
        let field = NSTextField(string: defaultValue)
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.accessoryView = field
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func relativePath(for url: URL) throws -> String {
        guard let workspaceURL else { throw WorkspaceFileOperationsError.invalidWorkspaceRoot }
        let rootPath = workspaceURL.standardizedFileURL.path
        let targetPath = url.standardizedFileURL.path
        guard targetPath.hasPrefix(rootPath + "/") else {
            throw WorkspaceFileOperationsError.pathOutsideWorkspace
        }
        return String(targetPath.dropFirst(rootPath.count + 1))
    }

    private func relativeDirectoryPath(for url: URL) throws -> String {
        guard let workspaceURL else { throw WorkspaceFileOperationsError.invalidWorkspaceRoot }
        if url.standardizedFileURL == workspaceURL.standardizedFileURL { return "" }
        return try relativePath(for: url)
    }

    private func joinedRelativePath(_ directory: String, _ name: String) -> String {
        directory.isEmpty ? name : "\(directory)/\(name)"
    }

    private func markdownDestinationPath(_ path: String) -> String {
        let unsafeASCII = CharacterSet(charactersIn: "%()<>\\#?\"")
            .union(.controlCharacters)
        return path.unicodeScalars.map { scalar in
            guard unsafeASCII.contains(scalar) else { return String(scalar) }
            return String(scalar).utf8
                .map { String(format: "%%%02X", $0) }
                .joined()
        }.joined()
    }

    private func documentRelativePath(
        toWorkspacePath workspacePath: String,
        from documentURL: URL
    ) throws -> String {
        let directory = try relativeDirectoryPath(for: documentURL.deletingLastPathComponent())
        let depth = directory.isEmpty ? 0 : directory.split(separator: "/").count
        return (Array(repeating: "..", count: depth) + [workspacePath])
            .joined(separator: "/")
    }

    private func contains(_ candidate: URL, in root: URL) -> Bool {
        candidate.isWithinDirectory(root)
    }

    private func clampedSelection(_ selection: NSRange, text: String) -> NSRange {
        let length = (text as NSString).length
        let location = min(max(selection.location, 0), length)
        return NSRange(
            location: location,
            length: min(max(selection.length, 0), length - location)
        )
    }

    func showStatus(_ message: String) {
        statusTask?.cancel()
        statusMessage = message
        statusTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }

    private func persistBookmark(for url: URL) {
        do {
            let data = try workspaceBookmarkClient.create(url)
            userDefaults.set(data, forKey: bookmarkKey)
        } catch {
            alertMessage = "工作区已打开，但无法保存下次启动的访问权限。"
        }
    }

    private func restoreWorkspace() {
        guard let data = userDefaults.data(forKey: bookmarkKey) else { return }
        do {
            let resolved = try workspaceBookmarkClient.resolve(data)
            let url = resolved.url
            guard workspaceBookmarkClient.startAccessing(url) else { return }
            securityScopedWorkspaceURL = url
            workspaceURL = url
            if resolved.isStale { persistBookmark(for: url) }
            restoreSessionIfPossible()
            reloadFileTree()
        } catch {
            userDefaults.removeObject(forKey: bookmarkKey)
        }
    }

    private func persistSession() {
        selectionSaveTask?.cancel()
        selectionSaveTask = nil
        guard !isRestoringSession, let workspaceURL else { return }
        var selections = pendingSelections
        var paths: [String] = []
        for tab in tabs {
            guard let path = try? relativePath(for: tab.url) else { continue }
            selections[path] = SelectionState(range: tab.selection)
            paths.append(path)
        }
        if !restorationOrder.isEmpty {
            let remaining = Set(restorationOrder)
            paths = restorationOrder.filter { selections[$0] != nil } + paths.filter { !remaining.contains($0) }
        }
        let state = WorkspaceSession(
            workspacePath: workspaceURL.standardizedFileURL.path,
            openRelativePaths: paths,
            selectedRelativePath: tabs.first(where: { $0.id == selectedTabID }).flatMap {
                try? relativePath(for: $0.url)
            } ?? (selectedTabID == nil ? pendingSelectedPath ?? paths.first : nil),
            selections: selections
        )
        if let data = try? JSONEncoder().encode(state) {
            userDefaults.set(data, forKey: sessionKey)
        }
    }

    func waitForSessionRestoration() async {
        await restorationTask?.value
    }

    private func restoreSessionIfPossible() {
        guard tabs.isEmpty,
              let workspaceURL,
              let data = userDefaults.data(forKey: sessionKey),
              let state = try? JSONDecoder().decode(WorkspaceSession.self, from: data),
              state.workspacePath == workspaceURL.standardizedFileURL.path else { return }

        restorationTask?.cancel()
        restorationOrder = state.openRelativePaths
        pendingSelections = [:]
        for path in restorationOrder {
            pendingSelections[path] = state.selections[path] ?? SelectionState(range: NSRange(location: 0, length: 0))
        }
        var paths = restorationOrder
        pendingSelectedPath = nil
        if let selected = state.selectedRelativePath, let index = paths.firstIndex(of: selected) {
            pendingSelectedPath = selected
            paths.insert(paths.remove(at: index), at: 0)
        }
        let store = recoveryStore
        restorationTask = Task { [weak self] in
            // Finder 的显式打开请求可以先选中目标稿，恢复其余标签时保留这个选择。
            for path in paths {
                guard !Task.isCancelled else { return }
                guard self?.pendingSelections[path] != nil else { continue }
                let task = Task.detached(priority: self?.selectedTabID == nil ? .userInitiated : .utility) {
                    guard let file = Self.restorableWorkspaceFile(relativePath: path, workspaceURL: workspaceURL) else {
                        return nil as (URL, DecodedTextFile, DiskFingerprint, RecoveryDraft?)?
                    }
                    let disk = try Self.readSnapshot(at: file.url)
                    let recovery = try store.load(sourcePath: file.url.path)
                    return (file.url, disk.decoded, disk.fingerprint, recovery)
                }
                let result = await task.result
                guard !Task.isCancelled, let self, self.workspaceURL == workspaceURL else { return }
                guard self.pendingSelections[path] != nil else { continue }
                defer { self.pendingSelections[path] = nil }
                switch result {
                case .success(.some(let (url, decoded, fingerprint, recovery))):
                    guard !self.tabs.contains(where: { $0.url == url }) else { continue }
                    self.isRestoringSession = true
                    self.addDocument(at: url, decoded: decoded, fingerprint: fingerprint, recovery: recovery)
                    self.isRestoringSession = false
                case .success(nil): break
                case .failure(let error):
                    self.alertMessage = "无法恢复稿件「\(path)」：\(error.localizedDescription)"
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.restorationOrder.removeAll()
            self.pendingSelectedPath = nil
            self.restorationTask = nil
            self.persistSession()
            self.refreshOrphanRecoveryDraftCountIfStale()
        }
    }

    nonisolated private static func restorableWorkspaceFile(
        relativePath: String,
        workspaceURL: URL
    ) -> WorkspaceFile? {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("\0") else { return nil }
        let components = relativePath.split(
            separator: "/",
            omittingEmptySubsequences: false
        ).map(String.init)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }

        var candidate = workspaceURL.standardizedFileURL
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isHiddenKey,
            .isSymbolicLinkKey,
            .isPackageKey
        ]
        for (index, component) in components.enumerated() {
            candidate.appendPathComponent(component)
            candidate = candidate.standardizedFileURL
            guard let values = try? candidate.resourceValues(forKeys: keys),
                  values.isHidden != true,
                  values.isSymbolicLink != true else { return nil }
            if index < components.count - 1 {
                guard values.isDirectory == true, values.isPackage != true else { return nil }
            } else {
                guard values.isRegularFile == true,
                      ["md", "markdown"].contains(candidate.pathExtension.lowercased()) else {
                    return nil
                }
            }
        }
        return WorkspaceFile(url: candidate)
    }
}

private struct SelectionState: Codable {
    let location: Int
    let length: Int

    init(range: NSRange) {
        location = range.location
        length = range.length
    }

    var range: NSRange { NSRange(location: location, length: length) }
}

private struct WorkspaceSession: Codable {
    let workspacePath: String
    let openRelativePaths: [String]
    let selectedRelativePath: String?
    let selections: [String: SelectionState]
}
