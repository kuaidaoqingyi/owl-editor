import Foundation

public enum WorkspaceFileOperationsError: Error, Equatable {
    case invalidWorkspaceRoot
    case invalidRelativePath
    case pathOutsideWorkspace
    case itemAlreadyExists
    case itemNotFound
    case parentDirectoryNotFound
    case expectedDirectory
}

public protocol WorkspaceTrashHandling {
    func trashItem(at url: URL) throws
}

public struct SystemWorkspaceTrashHandler: WorkspaceTrashHandling {
    public init() {}

    public func trashItem(at url: URL) throws {
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
    }
}

public struct WorkspaceFileOperations {
    public let workspaceRoot: URL

    private let fileManager: FileManager
    private let trashHandler: any WorkspaceTrashHandling
    private let pathResolver: WorkspacePathResolver

    public init(
        workspaceRoot: URL,
        trashHandler: any WorkspaceTrashHandling = SystemWorkspaceTrashHandler(),
        fileManager: FileManager = .default
    ) throws {
        let pathResolver = try WorkspacePathResolver(
            workspaceRoot: workspaceRoot,
            fileManager: fileManager
        )
        self.workspaceRoot = pathResolver.workspaceRoot
        self.fileManager = fileManager
        self.trashHandler = trashHandler
        self.pathResolver = pathResolver
    }

    @discardableResult
    public func createFile(
        at relativePath: String,
        contents: Data = Data(),
        createIntermediateDirectories: Bool = false
    ) throws -> URL {
        var destination = try pathResolver.resolve(relativePath)
        guard !itemExists(at: destination) else {
            throw WorkspaceFileOperationsError.itemAlreadyExists
        }

        let parent = destination.deletingLastPathComponent()
        if createIntermediateDirectories {
            try fileManager.createDirectory(
                at: parent,
                withIntermediateDirectories: true
            )
            destination = try pathResolver.resolve(relativePath)
        } else {
            try requireDirectory(at: parent, missingError: .parentDirectoryNotFound)
        }

        guard !itemExists(at: destination) else {
            throw WorkspaceFileOperationsError.itemAlreadyExists
        }

        do {
            try contents.write(to: destination, options: .withoutOverwriting)
        } catch {
            if itemExists(at: destination) {
                throw WorkspaceFileOperationsError.itemAlreadyExists
            }
            throw error
        }
        return destination
    }

    @discardableResult
    public func createDirectory(
        at relativePath: String,
        withIntermediateDirectories: Bool = false
    ) throws -> URL {
        var destination = try pathResolver.resolve(relativePath)
        guard !itemExists(at: destination) else {
            throw WorkspaceFileOperationsError.itemAlreadyExists
        }

        let parent = destination.deletingLastPathComponent()
        if withIntermediateDirectories {
            try fileManager.createDirectory(
                at: parent,
                withIntermediateDirectories: true
            )
            destination = try pathResolver.resolve(relativePath)
        } else {
            try requireDirectory(at: parent, missingError: .parentDirectoryNotFound)
        }

        guard !itemExists(at: destination) else {
            throw WorkspaceFileOperationsError.itemAlreadyExists
        }

        do {
            try fileManager.createDirectory(
                at: destination,
                withIntermediateDirectories: false
            )
        } catch {
            if itemExists(at: destination) {
                throw WorkspaceFileOperationsError.itemAlreadyExists
            }
            throw error
        }
        return destination
    }

    @discardableResult
    public func renameItem(at relativePath: String, to newName: String) throws -> URL {
        let name = try WorkspacePathResolver.validateSingleComponent(newName)
        let sourceComponents = try WorkspacePathResolver.components(in: relativePath)
        let destinationComponents = sourceComponents.dropLast() + [name]
        return try moveItem(
            at: relativePath,
            to: destinationComponents.joined(separator: "/")
        )
    }

    @discardableResult
    public func moveItem(
        at sourceRelativePath: String,
        to destinationRelativePath: String
    ) throws -> URL {
        let source = try pathResolver.resolve(sourceRelativePath)
        guard itemExists(at: source) else {
            throw WorkspaceFileOperationsError.itemNotFound
        }

        let destination = try pathResolver.resolve(destinationRelativePath)
        guard !itemExists(at: destination) else {
            throw WorkspaceFileOperationsError.itemAlreadyExists
        }
        try requireDirectory(
            at: destination.deletingLastPathComponent(),
            missingError: .parentDirectoryNotFound
        )

        do {
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            if itemExists(at: destination) {
                throw WorkspaceFileOperationsError.itemAlreadyExists
            }
            throw error
        }
        return destination
    }

    public func deleteItem(at relativePath: String) throws {
        let target = try pathResolver.resolve(relativePath)
        guard itemExists(at: target) else {
            throw WorkspaceFileOperationsError.itemNotFound
        }
        try trashHandler.trashItem(at: target)
    }

    func resolvedURL(for relativePath: String) throws -> URL {
        try pathResolver.resolve(relativePath)
    }

    func itemExists(at url: URL) -> Bool {
        if fileManager.fileExists(atPath: url.path) {
            return true
        }
        return (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private func requireDirectory(
        at url: URL,
        missingError: WorkspaceFileOperationsError
    ) throws {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw missingError
        }
        guard isDirectory.boolValue else {
            throw WorkspaceFileOperationsError.expectedDirectory
        }
    }
}

struct WorkspacePathResolver {
    let workspaceRoot: URL

    private let fileManager: FileManager

    init(workspaceRoot: URL, fileManager: FileManager) throws {
        guard workspaceRoot.isFileURL else {
            throw WorkspaceFileOperationsError.invalidWorkspaceRoot
        }

        let resolvedRoot = workspaceRoot.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard
            fileManager.fileExists(atPath: resolvedRoot.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            throw WorkspaceFileOperationsError.invalidWorkspaceRoot
        }

        self.workspaceRoot = resolvedRoot
        self.fileManager = fileManager
    }

    func resolve(_ relativePath: String) throws -> URL {
        let pathComponents = try Self.components(in: relativePath)
        let candidate = pathComponents.reduce(workspaceRoot) { url, component in
            url.appendingPathComponent(component)
        }.standardizedFileURL

        guard contains(candidate) else {
            throw WorkspaceFileOperationsError.pathOutsideWorkspace
        }

        var current = workspaceRoot
        for component in pathComponents {
            let next = current.appendingPathComponent(component).standardizedFileURL
            if itemExists(at: next) {
                let resolved = next.resolvingSymlinksInPath().standardizedFileURL
                guard contains(resolved) else {
                    throw WorkspaceFileOperationsError.pathOutsideWorkspace
                }
                current = resolved
            } else {
                current = next
            }
        }

        return candidate
    }

    static func components(in relativePath: String) throws -> [String] {
        guard
            !relativePath.isEmpty,
            !relativePath.hasPrefix("/"),
            !relativePath.contains("\0")
        else {
            throw WorkspaceFileOperationsError.invalidRelativePath
        }

        let components = relativePath.split(
            separator: "/",
            omittingEmptySubsequences: false
        ).map(String.init)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw WorkspaceFileOperationsError.invalidRelativePath
        }
        return components
    }

    static func validateSingleComponent(_ component: String) throws -> String {
        let components = try components(in: component)
        guard components.count == 1 else {
            throw WorkspaceFileOperationsError.invalidRelativePath
        }
        return components[0]
    }

    private func contains(_ url: URL) -> Bool {
        let rootPath = workspaceRoot.path
        let candidatePath = url.path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }

    private func itemExists(at url: URL) -> Bool {
        if fileManager.fileExists(atPath: url.path) {
            return true
        }
        return (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil
    }
}
