import SwiftUI

struct ManuscriptSidebar: View, Equatable {
    @Environment(\.editorPalette) private var palette
    @State private var showingFiles = false
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private let appModel: AppModel
    private let focusEditor: () -> Void
    private let folder: URL?
    private let current: WorkspaceFile?
    private let recent: [WorkspaceFile]
    private let files: [WorkspaceFile]
    private let nodes: [WorkspaceNode]

    init(appModel: AppModel, focusEditor: @escaping () -> Void) {
        self.appModel = appModel
        self.focusEditor = focusEditor
        folder = appModel.workspaceURL
        current = appModel.selectedTabIndex.map { WorkspaceFile(url: appModel.tabs[$0].url.standardizedFileURL) }
        recent = appModel.recentlyEditedFiles
        files = appModel.files
        nodes = appModel.fileTree
    }

    // 字数和选区独立更新，打字不重建稿件列表或重复筛选文件名。
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.appModel === rhs.appModel && lhs.folder == rhs.folder && lhs.current == rhs.current
            && lhs.recent == rhs.recent && lhs.files == rhs.files && lhs.nodes == rhs.nodes
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if searching {
                searchResults
            } else {
                header
                if showingFiles {
                    Button {
                        showingFiles = false
                    } label: {
                        Label("返回最近稿件", systemImage: "chevron.left")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.mutedInk)
                    .padding(.horizontal, 17)
                    .padding(.vertical, 9)
                    WorkspaceFileTree(appModel: appModel, nodes: nodes, selectedURL: current?.url, openFile: open)
                        .equatable()
                } else {
                    manuscripts
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.sidebarPaper)
    }

    private var header: some View {
        HStack(spacing: 6) {
            if let folder {
                Menu {
                    Button("打开文件夹…") { appModel.chooseWorkspace() }
                    Button("刷新文件列表") { appModel.reloadFileTree() }
                        .accessibilityLabel("刷新文件树")
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                        Text(verbatim: folder.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    }
                    .foregroundStyle(palette.charcoal)
                }
                .menuStyle(.borderlessButton)
                .tint(palette.charcoal)
                .fixedSize(horizontal: false, vertical: true)
                .help(folder.path)
                Spacer(minLength: 0)
                Button {
                    searching = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.mutedInk)
                .accessibilityLabel("搜索稿件")
                .help("按期号或标题搜索稿件")
            } else {
                Button {
                    appModel.chooseWorkspace()
                } label: {
                    Label("打开文件夹…", systemImage: "folder")
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.charcoal)
            }
        }
        .font(.system(size: 14, weight: .medium))
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 46)
    }

    private var manuscripts: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if let current {
                    sectionTitle("当前稿件")
                    manuscriptRow(current)
                }
                if folder != nil {
                    sectionTitle("最近写过")
                        .padding(.top, current == nil ? 0 : 12)
                    if recent.isEmpty {
                        Text("改过的其他稿件会显示在这里")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.mutedInk)
                            .padding(8)
                    }
                    ForEach(recent) { file in
                        manuscriptRow(file)
                    }
                    Button {
                        showingFiles = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                            Text("全部文件")
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 11))
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.mutedInk)
                    .padding(.top, 8)
                } else if current == nil {
                    Button("打开文件…") { appModel.openMarkdownFile() }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 8)
                }
            }
            .padding(.horizontal, 9)
            .padding(.bottom, 12)
        }
    }

    private var searchResults: some View {
        let matches = WorkspaceFile.search(query, in: files)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                TextField("搜期号或标题", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .onAppear { searchFocused = true }
                    .onSubmit { if let first = matches.first { open(first) } }
                    .onExitCommand(perform: closeSearch)
                Button(action: closeSearch) {
                    Image(systemName: "xmark.circle.fill").frame(width: 22, height: 26)
                }
                .foregroundStyle(palette.mutedInk)
                .buttonStyle(.plain)
                .accessibilityLabel("退出搜索")
            }
            .padding(.horizontal, 10)
            .frame(height: 46)
            sectionTitle(matches.isEmpty ? "没有匹配的稿件" : "稿件 · \(matches.count)")
                .padding(.horizontal, 9)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(matches) { file in
                        manuscriptRow(file)
                    }
                }
                .padding(.horizontal, 9)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(verbatim: title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.mutedInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
    }

    private func manuscriptRow(_ file: WorkspaceFile) -> some View {
        let selected = file == current
        return Button {
            open(file)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let issue = file.issueNumber {
                    Text(verbatim: issue)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(selected ? palette.highlight : palette.mutedInk)
                        .fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: file.displayTitle)
                        .lineLimit(selected ? 2 : 1)
                        .font(.system(size: 13, weight: selected ? .medium : .regular))
                        .foregroundStyle(selected ? palette.highlight : palette.charcoal)
                    if searching, let folder, file.url.deletingLastPathComponent().path != folder.path {
                        Text(verbatim: String(file.url.deletingLastPathComponent().path.dropFirst(folder.path.count + 1)))
                            .font(.system(size: 11))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(palette.mutedInk)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 33, alignment: .leading)
            .background(selected ? palette.highlight.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(file.url.path)
    }

    private func closeSearch() {
        searching = false
        query = ""
        focusEditor()
    }

    private func open(_ file: WorkspaceFile) {
        if current != file { appModel.openFile(file) }
        guard let index = appModel.selectedTabIndex, appModel.tabs[index].url.standardizedFileURL == file.url.standardizedFileURL else { return }
        closeSearch()
        showingFiles = false
    }
}

// 文件树只依赖目录内容和当前文件。编辑时即使侧栏收起，SwiftUI 也可能重新计算每一行。
private struct WorkspaceFileTree: View, Equatable {
    @Environment(\.editorPalette) private var palette
    let appModel: AppModel
    let nodes: [WorkspaceNode]
    let selectedURL: URL?
    let openFile: (WorkspaceFile) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.appModel === rhs.appModel && lhs.selectedURL == rhs.selectedURL && lhs.nodes == rhs.nodes
    }

    var body: some View {
        List {
            OutlineGroup(nodes, children: \.children) { node in
                let selected = !node.isDirectory && selectedURL == node.url.standardizedFileURL
                sidebarRow(for: node, selected: selected)
                    .lineLimit(1)
                    .listRowBackground(
                        selected
                            ? palette.highlight.opacity(0.13)
                            : Color.clear
                    )
                    .contextMenu {
                        if node.isDirectory {
                            Button("在此新建稿件") {
                                appModel.createMarkdownFile(in: node.url)
                            }
                            Button("在此新建文件夹") {
                                appModel.createDirectory(in: node.url)
                            }
                            Divider()
                        }
                        Button("重命名…") {
                            appModel.renameNode(node)
                        }
                        Button("移动到…") {
                            appModel.moveNode(node)
                        }
                        Divider()
                        Button("移到废纸篓", role: .destructive) {
                            appModel.deleteNode(node)
                        }
                    }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(palette.sidebarPaper)
    }

    @ViewBuilder
    private func sidebarRow(for node: WorkspaceNode, selected: Bool) -> some View {
        if node.isDirectory {
            Label {
                Text(node.name)
            } icon: {
                Image(systemName: "folder")
                    .foregroundStyle(palette.mutedInk)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(palette.charcoal)
        } else {
            Button {
                openFile(WorkspaceFile(url: node.url))
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.plaintext")
                        .font(.system(size: 12))
                        .foregroundStyle(
                            selected
                                ? palette.highlight
                                : palette.mutedInk
                        )
                    Text(node.name)
                        .foregroundStyle(palette.charcoal)
                    Spacer(minLength: 0)
                    if selected {
                        Circle()
                            .fill(palette.highlight)
                            .frame(width: 5, height: 5)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
