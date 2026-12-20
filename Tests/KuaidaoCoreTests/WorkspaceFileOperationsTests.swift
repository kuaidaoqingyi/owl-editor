import Foundation
import Testing
@testable import KuaidaoCore

@Test("可在工作区内新建中文嵌套目录和文件")
func createsChineseNestedDirectoryAndFile() throws {
    let workspace = try makeWorkspaceDirectory()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let operations = try WorkspaceFileOperations(workspaceRoot: workspace)

    let directory = try operations.createDirectory(
        at: "资料/采访",
        withIntermediateDirectories: true
    )
    let file = try operations.createFile(
        at: "资料/采访/初稿.md",
        contents: Data("你好，快刀".utf8)
    )

    #expect(directory.path == workspace.appendingPathComponent("资料/采访").path)
    #expect(file.path == workspace.appendingPathComponent("资料/采访/初稿.md").path)
    #expect(try Data(contentsOf: file) == Data("你好，快刀".utf8))
}

@Test("新建、重命名和移动都不得静默覆盖")
func rejectsSilentOverwrite() throws {
    let workspace = try makeWorkspaceDirectory()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let operations = try WorkspaceFileOperations(workspaceRoot: workspace)

    try operations.createDirectory(at: "草稿")
    let source = try operations.createFile(
        at: "草稿/第一版.md",
        contents: Data("第一版".utf8)
    )
    let occupied = try operations.createFile(
        at: "草稿/终稿.md",
        contents: Data("已有终稿".utf8)
    )

    #expect(throws: WorkspaceFileOperationsError.itemAlreadyExists) {
        try operations.createFile(
            at: "草稿/第一版.md",
            contents: Data("覆盖".utf8)
        )
    }
    #expect(throws: WorkspaceFileOperationsError.itemAlreadyExists) {
        try operations.renameItem(at: "草稿/第一版.md", to: "终稿.md")
    }
    #expect(try Data(contentsOf: source) == Data("第一版".utf8))
    #expect(try Data(contentsOf: occupied) == Data("已有终稿".utf8))
}

@Test("可重命名并移动到工作区内的嵌套目录")
func renamesAndMovesWithinWorkspace() throws {
    let workspace = try makeWorkspaceDirectory()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let operations = try WorkspaceFileOperations(workspaceRoot: workspace)

    try operations.createDirectory(at: "草稿")
    try operations.createDirectory(at: "已发布/专栏", withIntermediateDirectories: true)
    let original = try operations.createFile(
        at: "草稿/观察.md",
        contents: Data("正文".utf8)
    )

    let renamed = try operations.renameItem(at: "草稿/观察.md", to: "AI 观察.md")
    let moved = try operations.moveItem(
        at: "草稿/AI 观察.md",
        to: "已发布/专栏/AI 观察.md"
    )

    #expect(!FileManager.default.fileExists(atPath: original.path))
    #expect(!FileManager.default.fileExists(atPath: renamed.path))
    #expect(try Data(contentsOf: moved) == Data("正文".utf8))
}

@Test("拒绝绝对路径、上级路径和越界符号链接")
func rejectsPathsOutsideWorkspace() throws {
    let container = try makeWorkspaceDirectory()
    defer { try? FileManager.default.removeItem(at: container) }
    let workspace = container.appendingPathComponent("workspace", isDirectory: true)
    let outside = container.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(
        at: workspace.appendingPathComponent("出口"),
        withDestinationURL: outside
    )
    let operations = try WorkspaceFileOperations(workspaceRoot: workspace)

    #expect(throws: WorkspaceFileOperationsError.invalidRelativePath) {
        try operations.createFile(at: "../逃逸.md")
    }
    #expect(throws: WorkspaceFileOperationsError.invalidRelativePath) {
        try operations.createDirectory(at: "/tmp/逃逸")
    }
    #expect(throws: WorkspaceFileOperationsError.pathOutsideWorkspace) {
        try operations.createFile(at: "出口/逃逸.md")
    }
    #expect(!FileManager.default.fileExists(
        atPath: outside.appendingPathComponent("逃逸.md").path
    ))
}

@Test("删除通过可注入的废纸篓协议执行")
func deletesThroughInjectedTrashHandler() throws {
    let container = try makeWorkspaceDirectory()
    defer { try? FileManager.default.removeItem(at: container) }
    let workspace = container.appendingPathComponent("workspace", isDirectory: true)
    let trash = container.appendingPathComponent("trash", isDirectory: true)
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
    let handler = MovingTrashHandler(destinationDirectory: trash)
    let operations = try WorkspaceFileOperations(
        workspaceRoot: workspace,
        trashHandler: handler
    )
    let file = try operations.createFile(
        at: "待删除.md",
        contents: Data("可恢复".utf8)
    )

    try operations.deleteItem(at: "待删除.md")

    #expect(handler.receivedURLs == [file])
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(FileManager.default.fileExists(
        atPath: trash.appendingPathComponent("待删除.md").path
    ))
}

private final class MovingTrashHandler: WorkspaceTrashHandling {
    private(set) var receivedURLs: [URL] = []
    private let destinationDirectory: URL

    init(destinationDirectory: URL) {
        self.destinationDirectory = destinationDirectory
    }

    func trashItem(at url: URL) throws {
        receivedURLs.append(url)
        try FileManager.default.moveItem(
            at: url,
            to: destinationDirectory.appendingPathComponent(url.lastPathComponent)
        )
    }
}

private func makeWorkspaceDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("KuaidaoCoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}
