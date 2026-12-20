import Foundation
import OwlPolishIPC
import Synchronization

// 一个连接只处理一次显式选区请求，关闭连接时同时停掉 CLI。
private final class Request: NSObject, PolishService, Sendable {
    private let work = Mutex<Task<Void, Never>?>(nil)

    func polish(_ selection: String, preferences: [String], reply: @escaping @Sendable (String?, String?) -> Void) {
        work.withLock { task in
            guard task == nil else { reply(nil, "这次请求已经处理。"); return }
            task = Task {
                do {
                    let result = try await CodexPolisher().polish(selection: selection, preferences: preferences)
                    if !Task.isCancelled { reply(result, nil) }
                } catch {
                    if !Task.isCancelled { reply(nil, error.localizedDescription) }
                }
            }
        }
    }

    func cancel() { work.withLock { $0?.cancel() } }
}

private final class ServiceDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let request = Request()
        connection.exportedInterface = NSXPCInterface(with: PolishService.self)
        connection.exportedObject = request
        connection.invalidationHandler = { request.cancel() }
        connection.interruptionHandler = { request.cancel() }
        connection.resume()
        return true
    }
}

private let delegate = ServiceDelegate()
private let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
