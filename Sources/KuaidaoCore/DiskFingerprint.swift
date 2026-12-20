import CryptoKit
import Foundation

public struct DiskFingerprint: Sendable, Equatable {
    public var contentSHA256: String
    public var byteCount: Int
    public var modificationDate: Date?

    public init(contentSHA256: String, byteCount: Int, modificationDate: Date?) {
        self.contentSHA256 = contentSHA256
        self.byteCount = byteCount
        self.modificationDate = modificationDate
    }

    public static func make(for url: URL) throws -> DiskFingerprint {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return make(
            for: data,
            modificationDate: attributes[.modificationDate] as? Date
        )
    }

    public static func make(
        for data: Data,
        modificationDate: Date? = nil
    ) -> DiskFingerprint {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()

        return DiskFingerprint(
            contentSHA256: digest,
            byteCount: data.count,
            modificationDate: modificationDate
        )
    }

    public func hasSameContent(as other: DiskFingerprint) -> Bool {
        contentSHA256 == other.contentSHA256 && byteCount == other.byteCount
    }
}
