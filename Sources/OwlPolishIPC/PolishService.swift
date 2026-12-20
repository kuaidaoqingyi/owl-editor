import Foundation

public let polishServiceName = "com.luojilab.KuaidaoEditor.Polish"

@objc public protocol PolishService {
    func polish(_ selection: String, preferences: [String], reply: @escaping @Sendable (String?, String?) -> Void)
}
