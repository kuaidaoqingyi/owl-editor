import Foundation
import Darwin

public enum AtomicFileCommitMode: Sendable {
    case createNew
    case replaceExisting
}

public enum AtomicFileWriterError: Error, Equatable {
    case destinationAlreadyExists
    case destinationMissing
    case destinationChangedAfterCommit(DiskFingerprint)
}

public struct AtomicFileWriter {
    public typealias TemporaryFileWriter = (_ data: Data, _ temporaryURL: URL) throws -> Void
    typealias AfterFinalValidationBeforeCommitHook = (
        _ destinationURL: URL,
        _ temporaryURL: URL
    ) throws -> Void
    typealias AfterCommitBeforeVerificationHook = (_ destinationURL: URL) throws -> Void

    private struct RollbackError: Error {
        let recoveryURL: URL
    }

    private struct DestinationChangedAfterValidation: Error {}

    private let fileManager: FileManager
    private let afterFinalValidationBeforeCommit: AfterFinalValidationBeforeCommitHook
    private let afterCommitBeforeVerification: AfterCommitBeforeVerificationHook
    private let temporaryFileWriter: TemporaryFileWriter

    public init(
        fileManager: FileManager = .default,
        temporaryFileWriter: TemporaryFileWriter? = nil
    ) {
        self.fileManager = fileManager
        self.afterFinalValidationBeforeCommit = { _, _ in }
        self.afterCommitBeforeVerification = { _ in }
        self.temporaryFileWriter = temporaryFileWriter ?? { data, url in
            try data.write(to: url, options: .withoutOverwriting)
        }
    }

    init(
        fileManager: FileManager = .default,
        afterFinalValidationBeforeCommit: @escaping AfterFinalValidationBeforeCommitHook,
        afterCommitBeforeVerification: @escaping AfterCommitBeforeVerificationHook = { _ in },
        temporaryFileWriter: TemporaryFileWriter? = nil
    ) {
        self.fileManager = fileManager
        self.afterFinalValidationBeforeCommit = afterFinalValidationBeforeCommit
        self.afterCommitBeforeVerification = afterCommitBeforeVerification
        self.temporaryFileWriter = temporaryFileWriter ?? { data, url in
            try data.write(to: url, options: .withoutOverwriting)
        }
    }

    public func write(
        _ data: Data,
        to destinationURL: URL,
        mode: AtomicFileCommitMode,
        validateBeforeCommit: () throws -> Void = {}
    ) throws {
        try write(
            data,
            to: destinationURL,
            mode: mode,
            validateBeforeCommit: validateBeforeCommit,
            validateDisplacedFile: { _ in }
        )
    }

    func write(
        _ data: Data,
        to destinationURL: URL,
        mode: AtomicFileCommitMode,
        validateBeforeCommit: () throws -> Void,
        validateDisplacedFile: (_ displacedURL: URL) throws -> Void
    ) throws {
        let directoryURL = destinationURL.deletingLastPathComponent()
        let temporaryURL = directoryURL.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp",
            isDirectory: false
        )
        var removeTemporaryFile = true

        defer {
            if removeTemporaryFile && fileManager.fileExists(atPath: temporaryURL.path) {
                try? fileManager.removeItem(at: temporaryURL)
            }
        }

        try temporaryFileWriter(data, temporaryURL)
        try validateBeforeCommit()
        let validatedDestinationFingerprint: DiskFingerprint?
        switch mode {
        case .createNew:
            validatedDestinationFingerprint = nil
        case .replaceExisting:
            validatedDestinationFingerprint = try DiskFingerprint.make(for: destinationURL)
        }
        try afterFinalValidationBeforeCommit(destinationURL, temporaryURL)

        switch mode {
        case .createNew:
            try moveExclusively(temporaryURL, to: destinationURL)
            try afterCommitBeforeVerification(destinationURL)
            try validateCommittedContent(data, at: destinationURL)

        case .replaceExisting:
            // The old destination survives at temporaryURL, so a late external write
            // can be detected after the atomic commit and restored without data loss.
            try exchangeItems(temporaryURL, destinationURL)

            do {
                try validateDisplacedFile(temporaryURL)
                if let validatedDestinationFingerprint,
                   try DiskFingerprint.make(for: temporaryURL) != validatedDestinationFingerprint {
                    throw DestinationChangedAfterValidation()
                }
            } catch {
                do {
                    try exchangeItems(temporaryURL, destinationURL)
                } catch {
                    removeTemporaryFile = false
                    throw RollbackError(recoveryURL: temporaryURL)
                }

                // A second writer may have changed the destination while rollback ran.
                // Keep every recoverable version instead of cleaning up either copy.
                if (try? Data(contentsOf: temporaryURL)) != data {
                    do {
                        try exchangeItems(temporaryURL, destinationURL)
                    } catch {
                        removeTemporaryFile = false
                        throw RollbackError(recoveryURL: temporaryURL)
                    }
                    removeTemporaryFile = false
                    throw RollbackError(recoveryURL: temporaryURL)
                }

                throw error
            }

            try afterCommitBeforeVerification(destinationURL)
            try validateCommittedContent(data, at: destinationURL)
        }
    }

    private func validateCommittedContent(_ data: Data, at destinationURL: URL) throws {
        let committedFingerprint: DiskFingerprint
        do {
            committedFingerprint = try DiskFingerprint.make(for: destinationURL)
        } catch {
            if !fileManager.fileExists(atPath: destinationURL.path) {
                throw AtomicFileWriterError.destinationMissing
            }
            throw error
        }
        let intendedFingerprint = DiskFingerprint.make(for: data)
        guard committedFingerprint.hasSameContent(as: intendedFingerprint) else {
            throw AtomicFileWriterError.destinationChangedAfterCommit(committedFingerprint)
        }
    }

    private func moveExclusively(_ sourceURL: URL, to destinationURL: URL) throws {
        do {
            try rename(sourceURL, destinationURL, flags: UInt32(RENAME_EXCL))
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
            switch error.code {
            case Int(EEXIST):
                throw AtomicFileWriterError.destinationAlreadyExists
            case Int(ENOENT):
                throw AtomicFileWriterError.destinationMissing
            default:
                throw error
            }
        }
    }

    private func exchangeItems(_ firstURL: URL, _ secondURL: URL) throws {
        do {
            try rename(firstURL, secondURL, flags: UInt32(RENAME_SWAP))
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain
            && error.code == Int(ENOENT) {
            throw AtomicFileWriterError.destinationMissing
        }
    }

    private func rename(_ sourceURL: URL, _ destinationURL: URL, flags: UInt32) throws {
        let result = sourceURL.path.withCString { sourcePath in
            destinationURL.path.withCString { destinationPath in
                renameatx_np(AT_FDCWD, sourcePath, AT_FDCWD, destinationPath, flags)
            }
        }

        guard result == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}
