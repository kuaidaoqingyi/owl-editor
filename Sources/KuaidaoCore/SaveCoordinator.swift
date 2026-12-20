import Foundation

public enum SaveResult: Sendable, Equatable {
    case saved(DiskFingerprint)
    case conflict(DiskFingerprint)
    case missing
    case readOnly
    case failure(String)
}

public struct SaveCoordinator {
    private enum DestinationState {
        case present(DiskFingerprint)
        case missing
    }

    private enum ValidationError: Error {
        case conflict(DiskFingerprint)
        case missing
    }

    private let fileManager: FileManager
    private let atomicWriter: AtomicFileWriter

    public init(
        fileManager: FileManager = .default,
        temporaryFileWriter: AtomicFileWriter.TemporaryFileWriter? = nil
    ) {
        self.fileManager = fileManager
        self.atomicWriter = AtomicFileWriter(
            fileManager: fileManager,
            temporaryFileWriter: temporaryFileWriter
        )
    }

    init(
        fileManager: FileManager = .default,
        afterFinalValidationBeforeCommit: @escaping AtomicFileWriter.AfterFinalValidationBeforeCommitHook,
        afterCommitBeforeVerification: @escaping AtomicFileWriter.AfterCommitBeforeVerificationHook = { _ in },
        temporaryFileWriter: AtomicFileWriter.TemporaryFileWriter? = nil
    ) {
        self.fileManager = fileManager
        self.atomicWriter = AtomicFileWriter(
            fileManager: fileManager,
            afterFinalValidationBeforeCommit: afterFinalValidationBeforeCommit,
            afterCommitBeforeVerification: afterCommitBeforeVerification,
            temporaryFileWriter: temporaryFileWriter
        )
    }

    public func save(
        _ data: Data,
        to destinationURL: URL,
        expectedFingerprint: DiskFingerprint?
    ) -> SaveResult {
        let initialState: DestinationState
        do {
            initialState = try destinationState(at: destinationURL)
        } catch {
            return result(for: error)
        }

        let mode: AtomicFileCommitMode
        switch (expectedFingerprint, initialState) {
        case (nil, .missing):
            mode = .createNew
        case (nil, .present(let fingerprint)):
            return .conflict(fingerprint)
        case (.some, .missing):
            return .missing
        case (.some(let expected), .present(let current)) where expected != current:
            return .conflict(current)
        case (.some, .present):
            mode = .replaceExisting
        }

        guard isWritable(destinationURL, mode: mode) else {
            return .readOnly
        }

        do {
            try atomicWriter.write(
                data,
                to: destinationURL,
                mode: mode,
                validateBeforeCommit: {
                    try validateDestination(
                        destinationURL,
                        expectedFingerprint: expectedFingerprint
                    )
                },
                validateDisplacedFile: { displacedURL in
                    try validateDisplacedFile(
                        displacedURL,
                        expectedFingerprint: expectedFingerprint
                    )
                }
            )
            let savedFingerprint = try DiskFingerprint.make(for: destinationURL)
            let intendedFingerprint = DiskFingerprint.make(for: data)
            guard savedFingerprint.hasSameContent(as: intendedFingerprint) else {
                return .conflict(savedFingerprint)
            }
            return .saved(savedFingerprint)
        } catch ValidationError.conflict(let fingerprint) {
            return .conflict(fingerprint)
        } catch ValidationError.missing {
            return .missing
        } catch AtomicFileWriterError.destinationAlreadyExists {
            return currentConflictOrFailure(at: destinationURL)
        } catch AtomicFileWriterError.destinationMissing {
            return .missing
        } catch AtomicFileWriterError.destinationChangedAfterCommit(let fingerprint) {
            return .conflict(fingerprint)
        } catch {
            if isMissingError(error) {
                return .missing
            }
            if isAlreadyExistsError(error) {
                return currentConflictOrFailure(at: destinationURL)
            }
            if isReadOnlyError(error) {
                return .readOnly
            }
            return .failure(failureDescription(for: error))
        }
    }

    private func validateDestination(
        _ url: URL,
        expectedFingerprint: DiskFingerprint?
    ) throws {
        let state: DestinationState
        do {
            state = try destinationState(at: url)
        } catch {
            throw error
        }

        switch (expectedFingerprint, state) {
        case (nil, .missing):
            return
        case (nil, .present(let current)):
            throw ValidationError.conflict(current)
        case (.some, .missing):
            throw ValidationError.missing
        case (.some(let expected), .present(let current)) where expected != current:
            throw ValidationError.conflict(current)
        case (.some, .present):
            return
        }
    }

    private func validateDisplacedFile(
        _ url: URL,
        expectedFingerprint: DiskFingerprint?
    ) throws {
        guard let expectedFingerprint else { return }
        let displacedFingerprint = try DiskFingerprint.make(for: url)
        guard displacedFingerprint == expectedFingerprint else {
            throw ValidationError.conflict(displacedFingerprint)
        }
    }

    private func destinationState(at url: URL) throws -> DestinationState {
        guard fileManager.fileExists(atPath: url.path) else {
            return .missing
        }

        do {
            return .present(try DiskFingerprint.make(for: url))
        } catch {
            if isMissingError(error) || !fileManager.fileExists(atPath: url.path) {
                return .missing
            }
            throw error
        }
    }

    private func isWritable(_ url: URL, mode: AtomicFileCommitMode) -> Bool {
        switch mode {
        case .createNew:
            return fileManager.isWritableFile(atPath: url.deletingLastPathComponent().path)
        case .replaceExisting:
            return fileManager.isWritableFile(atPath: url.path)
                && fileManager.isWritableFile(atPath: url.deletingLastPathComponent().path)
        }
    }

    private func currentConflictOrFailure(at url: URL) -> SaveResult {
        do {
            switch try destinationState(at: url) {
            case .present(let fingerprint):
                return .conflict(fingerprint)
            case .missing:
                return .failure(failureDescription(for: AtomicFileWriterError.destinationAlreadyExists))
            }
        } catch {
            return result(for: error)
        }
    }

    private func result(for error: Error) -> SaveResult {
        if isMissingError(error) {
            return .missing
        }
        if isReadOnlyError(error) {
            return .readOnly
        }
        return .failure(failureDescription(for: error))
    }

    private func isAlreadyExistsError(_ error: Error) -> Bool {
        let nsError = error as NSError
        return (nsError.domain == NSCocoaErrorDomain
            && nsError.code == CocoaError.fileWriteFileExists.rawValue)
            || (nsError.domain == NSPOSIXErrorDomain
                && nsError.code == Int(POSIXErrorCode.EEXIST.rawValue))
    }

    private func isMissingError(_ error: Error) -> Bool {
        let nsError = error as NSError
        return (nsError.domain == NSCocoaErrorDomain
            && nsError.code == CocoaError.fileNoSuchFile.rawValue)
            || (nsError.domain == NSPOSIXErrorDomain
                && nsError.code == Int(POSIXErrorCode.ENOENT.rawValue))
    }

    private func isReadOnlyError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            return nsError.code == CocoaError.fileWriteNoPermission.rawValue
                || nsError.code == CocoaError.fileWriteVolumeReadOnly.rawValue
        }

        guard nsError.domain == NSPOSIXErrorDomain else { return false }
        return nsError.code == Int(POSIXErrorCode.EACCES.rawValue)
            || nsError.code == Int(POSIXErrorCode.EPERM.rawValue)
            || nsError.code == Int(POSIXErrorCode.EROFS.rawValue)
    }

    private func failureDescription(for error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) (\(nsError.code))"
    }
}
