import Foundation
import OwlPolishIPC

struct PolishFailure: LocalizedError, Equatable {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@MainActor
final class PolishClient {
    private let connection = NSXPCConnection(serviceName: polishServiceName)
    private var pending: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?

    func run(selection: String, preferences: [String]) async throws -> String {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                let failed: @Sendable () -> Void = { [weak self] in
                    Task { @MainActor in
                        self?.finish(.failure(PolishFailure("无法连接润色服务，请从完整的猫头鹰编辑器应用中重试。")))
                    }
                }
                connection.remoteObjectInterface = NSXPCInterface(with: PolishService.self)
                connection.interruptionHandler = failed
                connection.invalidationHandler = failed
                connection.resume()
                guard let service = connection.remoteObjectProxyWithErrorHandler({ _ in failed() }) as? PolishService
                else { failed(); return }
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(75)) } catch { return }
                    self?.finish(.failure(PolishFailure("Codex 响应超时，请稍后再试。")))
                }
                service.polish(selection, preferences: preferences) { [weak self] text, error in
                    Task { @MainActor in
                        if let text, error == nil { self?.finish(.success(text)) }
                        else { self?.finish(.failure(PolishFailure(error ?? "没有收到可用的建议。"))) }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let pending else { return }
        self.pending = nil
        timeout?.cancel()
        connection.invalidate()
        pending.resume(with: result)
    }
}
