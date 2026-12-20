import CryptoKit
import Foundation

public enum VersionReason: String, Codable, Sendable {
    case periodic
    case beforeConflict
    case beforeRestore
    case beforeMove
    case manual
}

public struct DocumentVersion: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var sourcePath: String
    public var createdAt: Date
    public var reason: VersionReason
    public var text: String
    public var revision: UInt64

    public init(
        id: UUID = UUID(),
        sourcePath: String,
        createdAt: Date,
        reason: VersionReason,
        text: String,
        revision: UInt64
    ) {
        self.id = id
        self.sourcePath = sourcePath
        self.createdAt = createdAt
        self.reason = reason
        self.text = text
        self.revision = revision
    }
}

public enum VersionRelocationScope: Sendable {
    case file
    case directory
}

public enum VersionRelocationError: Error, Equatable {
    case preparedDestinationUnavailable
}

fileprivate struct PreparedVersionDestination: Sendable {
    let url: URL
    let fingerprint: DiskFingerprint
}

public struct VersionRelocationPlan: Sendable {
    public let versionCount: Int

    fileprivate let sourceURLs: [URL]
    fileprivate let createdDestinationURLs: [URL]
    fileprivate let preparedDestinations: [PreparedVersionDestination]

    fileprivate init(
        versionCount: Int,
        sourceURLs: [URL],
        createdDestinationURLs: [URL],
        preparedDestinations: [PreparedVersionDestination]
    ) {
        self.versionCount = versionCount
        self.sourceURLs = sourceURLs
        self.createdDestinationURLs = createdDestinationURLs
        self.preparedDestinations = preparedDestinations
    }
}

public final class VersionStore: @unchecked Sendable {
    private struct StoredVersion {
        let url: URL
        let version: DocumentVersion
    }

    private let rootURL: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(rootURL: URL, fileManager: FileManager = .default) {
        self.rootURL = rootURL
        self.fileManager = fileManager
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder.dateDecodingStrategy = .iso8601
    }

    @discardableResult
    public func create(
        sourcePath: String,
        text: String,
        revision: UInt64,
        reason: VersionReason,
        now: Date = Date()
    ) throws -> DocumentVersion {
        var version = DocumentVersion(
            sourcePath: sourcePath,
            createdAt: now,
            reason: reason,
            text: text,
            revision: revision
        )
        let directory = directoryURL(for: sourcePath)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        while true {
            let destination = versionURL(for: version.id, in: directory)
            do {
                try AtomicFileWriter(fileManager: fileManager).write(
                    try encoder.encode(version),
                    to: destination,
                    mode: .createNew
                )
                return version
            } catch AtomicFileWriterError.destinationAlreadyExists {
                version.id = UUID()
            }
        }
    }

    public func versions(sourcePath: String) throws -> [DocumentVersion] {
        let directory = directoryURL(for: sourcePath)
        guard fileManager.fileExists(atPath: directory.path) else { return [] }

        return try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension == "json" }
        .compactMap { try? decoder.decode(DocumentVersion.self, from: Data(contentsOf: $0)) }
        .sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    public func relocate(sourcePath: String, to destinationPath: String) throws -> Int {
        try relocate(
            sourcePath: sourcePath,
            to: destinationPath,
            scope: inferredRelocationScope(sourcePath: sourcePath, destinationPath: destinationPath)
        )
    }

    @discardableResult
    public func relocate(
        sourcePath: String,
        to destinationPath: String,
        scope: VersionRelocationScope
    ) throws -> Int {
        let plan = try prepareRelocation(
            sourcePath: sourcePath,
            to: destinationPath,
            scope: scope
        )
        return try completeRelocation(plan)
    }

    public func prepareRelocation(
        sourcePath: String,
        to destinationPath: String
    ) throws -> VersionRelocationPlan {
        try prepareRelocation(
            sourcePath: sourcePath,
            to: destinationPath,
            scope: inferredRelocationScope(sourcePath: sourcePath, destinationPath: destinationPath)
        )
    }

    public func prepareRelocation(
        sourcePath: String,
        to destinationPath: String,
        scope: VersionRelocationScope
    ) throws -> VersionRelocationPlan {
        guard sourcePath != destinationPath else {
            return VersionRelocationPlan(
                versionCount: 0,
                sourceURLs: [],
                createdDestinationURLs: [],
                preparedDestinations: []
            )
        }

        let loadedVersions: [StoredVersion]
        switch scope {
        case .directory:
            loadedVersions = try allStoredVersions()

        case .file:
            loadedVersions = try loadStoredVersions(sourcePath: sourcePath)
                + loadStoredVersions(sourcePath: destinationPath)
        }
        let relocating = loadedVersions.compactMap { stored -> (StoredVersion, String)? in
            guard let newPath = relocatedPath(
                stored.version.sourcePath,
                from: sourcePath,
                to: destinationPath
            ) else { return nil }
            return (stored, newPath)
        }
        guard !relocating.isEmpty else {
            return VersionRelocationPlan(
                versionCount: 0,
                sourceURLs: [],
                createdDestinationURLs: [],
                preparedDestinations: []
            )
        }

        let writer = AtomicFileWriter(fileManager: fileManager)
        var createdDestinationURLs: [URL] = []
        var preparedDestinations: [PreparedVersionDestination] = []

        do {
            // Source records stay untouched during prepare. A returned plan means
            // every destination copy has been atomically committed and verified.
            for (stored, newPath) in relocating {
                var migrated = stored.version
                migrated.sourcePath = newPath
                let originalID = migrated.id
                var collisionAttempt = 0

                if let prepared = preparedDestination(for: migrated) {
                    preparedDestinations.append(prepared)
                    continue
                }

                let directory = directoryURL(for: newPath)
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

                while true {
                    let destination = versionURL(for: migrated.id, in: directory)
                    if fileManager.fileExists(atPath: destination.path) {
                        if let prepared = preparedDestination(for: migrated) {
                            preparedDestinations.append(prepared)
                            break
                        }
                        migrated.id = collisionResolvedID(
                            originalID: originalID,
                            version: migrated,
                            attempt: collisionAttempt
                        )
                        collisionAttempt += 1
                        continue
                    }

                    do {
                        try writer.write(
                            try encoder.encode(migrated),
                            to: destination,
                            mode: .createNew
                        )
                        createdDestinationURLs.append(destination)
                        preparedDestinations.append(
                            try preparedDestinationAfterWrite(at: destination)
                        )
                        break
                    } catch AtomicFileWriterError.destinationAlreadyExists {
                        migrated.id = collisionResolvedID(
                            originalID: originalID,
                            version: migrated,
                            attempt: collisionAttempt
                        )
                        collisionAttempt += 1
                    }
                }
            }
        } catch {
            removeCreatedDestinations(createdDestinationURLs)
            throw error
        }

        return VersionRelocationPlan(
            versionCount: relocating.count,
            sourceURLs: Array(Set(relocating.map { $0.0.url })),
            createdDestinationURLs: createdDestinationURLs,
            preparedDestinations: preparedDestinations
        )
    }

    @discardableResult
    public func completeRelocation(_ plan: VersionRelocationPlan) throws -> Int {
        for prepared in plan.preparedDestinations {
            guard let data = try? Data(contentsOf: prepared.url),
                  DiskFingerprint.make(for: data).hasSameContent(as: prepared.fingerprint) else {
                throw VersionRelocationError.preparedDestinationUnavailable
            }
        }

        let sourceDirectories = Set(plan.sourceURLs.map { $0.deletingLastPathComponent() })
        var firstError: Error?

        for sourceURL in plan.sourceURLs where fileManager.fileExists(atPath: sourceURL.path) {
            do {
                try fileManager.removeItem(at: sourceURL)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        for directory in sourceDirectories {
            if (try? fileManager.contentsOfDirectory(atPath: directory.path).isEmpty) == true {
                try? fileManager.removeItem(at: directory)
            }
        }

        if let firstError { throw firstError }
        return plan.versionCount
    }

    public func cancelRelocation(_ plan: VersionRelocationPlan) throws {
        var firstError: Error?
        for destinationURL in plan.createdDestinationURLs
            where fileManager.fileExists(atPath: destinationURL.path) {
            do {
                try fileManager.removeItem(at: destinationURL)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        removeEmptyDirectories(plan.createdDestinationURLs)
        if let firstError { throw firstError }
    }

    @discardableResult
    public func prune(
        sourcePath: String,
        keepingMostRecent maximumCount: Int = 50,
        newerThan cutoff: Date
    ) throws -> Int {
        let directory = directoryURL(for: sourcePath)
        let all = try versions(sourcePath: sourcePath)
        let retainedIDs = Set(all.prefix(maximumCount).map(\.id))
        var removed = 0

        for version in all where !retainedIDs.contains(version.id) || version.createdAt < cutoff {
            let url = directory
                .appendingPathComponent(version.id.uuidString)
                .appendingPathExtension("json")
            if fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
                removed += 1
            }
        }
        return removed
    }

    private func directoryURL(for sourcePath: String) -> URL {
        let digest = SHA256.hash(data: Data(sourcePath.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return rootURL.appendingPathComponent(digest, isDirectory: true)
    }

    private func versionURL(for id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    private func preparedDestination(
        for version: DocumentVersion
    ) -> PreparedVersionDestination? {
        let url = versionURL(for: version.id, in: directoryURL(for: version.sourcePath))
        guard let data = try? Data(contentsOf: url),
              let stored = try? decoder.decode(DocumentVersion.self, from: data),
              samePayload(stored, version) else { return nil }
        return PreparedVersionDestination(
            url: url,
            fingerprint: DiskFingerprint.make(for: data)
        )
    }

    private func preparedDestinationAfterWrite(
        at url: URL
    ) throws -> PreparedVersionDestination {
        let data = try Data(contentsOf: url)
        return PreparedVersionDestination(
            url: url,
            fingerprint: DiskFingerprint.make(for: data)
        )
    }

    private func collisionResolvedID(
        originalID: UUID,
        version: DocumentVersion,
        attempt: Int
    ) -> UUID {
        let textDigest = SHA256.hash(data: Data(version.text.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let seed = [
            originalID.uuidString,
            version.sourcePath,
            String(version.createdAt.timeIntervalSinceReferenceDate.bitPattern),
            version.reason.rawValue,
            String(version.revision),
            textDigest,
            String(attempt)
        ].joined(separator: "\0")
        var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    private func inferredRelocationScope(
        sourcePath: String,
        destinationPath: String
    ) -> VersionRelocationScope {
        for path in [sourcePath, destinationPath] {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: path, isDirectory: &isDirectory) {
                return isDirectory.boolValue ? .directory : .file
            }
        }
        return .file
    }

    private func removeCreatedDestinations(_ urls: [URL]) {
        for url in urls where fileManager.fileExists(atPath: url.path) {
            try? fileManager.removeItem(at: url)
        }
        removeEmptyDirectories(urls)
    }

    private func removeEmptyDirectories(_ urls: [URL]) {
        for directory in Set(urls.map { $0.deletingLastPathComponent() }) {
            if (try? fileManager.contentsOfDirectory(atPath: directory.path).isEmpty) == true {
                try? fileManager.removeItem(at: directory)
            }
        }
    }

    private func allStoredVersions() throws -> [StoredVersion] {
        guard fileManager.fileExists(atPath: rootURL.path) else { return [] }

        let directories = try fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        var result: [StoredVersion] = []
        for directory in directories {
            guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                continue
            }
            let files = try fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            for file in files where file.pathExtension == "json" {
                guard let version = try? decoder.decode(
                    DocumentVersion.self,
                    from: Data(contentsOf: file)
                ) else { continue }
                result.append(StoredVersion(url: file, version: version))
            }
        }
        return result
    }

    private func loadStoredVersions(sourcePath: String) throws -> [StoredVersion] {
        let directory = directoryURL(for: sourcePath)
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        return try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).compactMap { file in
            guard file.pathExtension == "json",
                  let version = try? decoder.decode(
                    DocumentVersion.self,
                    from: Data(contentsOf: file)
                  ) else { return nil }
            return StoredVersion(url: file, version: version)
        }
    }

    private func relocatedPath(
        _ path: String,
        from sourcePath: String,
        to destinationPath: String
    ) -> String? {
        if path == sourcePath { return destinationPath }
        let prefix = sourcePath == "/" ? "/" : sourcePath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return destinationPath + String(path.dropFirst(sourcePath.count))
    }

    private func samePayload(_ lhs: DocumentVersion, _ rhs: DocumentVersion) -> Bool {
        lhs.id == rhs.id
            && lhs.sourcePath == rhs.sourcePath
            && lhs.createdAt == rhs.createdAt
            && lhs.reason == rhs.reason
            && lhs.text == rhs.text
            && lhs.revision == rhs.revision
    }
}
