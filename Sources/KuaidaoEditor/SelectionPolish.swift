import AppKit
import KuaidaoCore

struct PolishPresentation: Equatable {
    let tabID: UUID
    let original: String
    let phase: Phase

    enum Phase: Equatable {
        case loading
        case suggestion(String)
        case message(String)
    }
}

struct PolishRequest {
    let token = UUID()
    let tabID: UUID
    let url: URL
    let revision: UInt64
    let range: NSRange
    let original: String
    weak var editor: MarkdownNSTextView?

    @MainActor
    func matches(_ tab: DocumentTab) -> Bool {
        tab.id == tabID && tab.url == url && tab.buffer.revision == revision &&
            tab.selection == range && !tab.requiresRecoveryDecision &&
            editor?.canPolish(documentID: tabID, range: range, original: original) == true
    }
}

extension AppModel {
    var hasPolishSelection: Bool {
        guard let index = selectedTabIndex else { return false }
        return tabs[index].selection.length > 0 && conflict == nil && polishRequest == nil
    }

    func requestPolish() {
        guard let editor = NSApp.keyWindow?.firstResponder as? MarkdownNSTextView else { return }
        startPolish(in: editor)
    }

    func startPolish(in editor: MarkdownNSTextView) {
        guard hasPolishSelection, let index = selectedTabIndex else { return }
        let tab = tabs[index]
        let original: String
        do {
            original = try PolishGuard.validateSelection(tab.selection, in: tab.buffer.text)
        } catch {
            showStatus(error.localizedDescription)
            return
        }
        let request = PolishRequest(tabID: tab.id, url: tab.url, revision: tab.buffer.revision,
                                    range: tab.selection, original: original, editor: editor)
        guard request.matches(tab) else { return }
        polishRequest = request
        polishPresentation = PolishPresentation(tabID: tab.id, original: original, phase: .loading)
        let preferences = writingStyle.preferences
        let generate = polisher
        polishTask = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let result = try await generate(original, preferences)
                try Task.checkCancellation()
                let replacement = try PolishGuard.validatedReplacement(result, original: original)
                self?.receivePolish(replacement == original ? .message("这段已经很自然了。") : .suggestion(replacement),
                                    for: request)
            } catch {
                if !Task.isCancelled { self?.receivePolish(.message(error.localizedDescription), for: request) }
            }
        }
    }

    private func receivePolish(_ phase: PolishPresentation.Phase, for request: PolishRequest) {
        guard polishRequest?.token == request.token else { return }
        guard let index = selectedTabIndex, request.matches(tabs[index]) else { cancelPolish(); return }
        polishTask = nil
        if case .suggestion(let suggestion) = phase {
            writingStyle.offered(request: request, suggestion: suggestion)
        }
        polishPresentation = PolishPresentation(tabID: request.tabID, original: request.original, phase: phase)
    }

    func cancelPolish() {
        polishTask?.cancel()
        polishTask = nil
        polishRequest = nil
        if polishPresentation != nil { polishPresentation = nil }
    }

    func acceptPolish() {
        guard let request = polishRequest,
              case .suggestion(let replacement) = polishPresentation?.phase else { return }
        defer { cancelPolish() }
        guard conflict == nil, let index = selectedTabIndex, request.matches(tabs[index]),
              let current = try? DiskFingerprint.make(for: request.url),
              current.hasSameContent(as: tabs[index].diskFingerprint),
              request.editor?.applyPolish(documentID: request.tabID, range: request.range,
                                          original: request.original, replacement: replacement) == true
        else {
            showStatus("稿件或选区有变化，请重新选中文字。")
            return
        }
    }

    func recordEditorChange(_ id: UUID, _ range: NSRange, _ length: Int, _ origin: EditorChangeOrigin) {
        writingStyle.edit(id: id, range: range, length: length, origin: origin, text: text(for: id))
    }

    func invalidatePolishHistory(_ id: UUID) {
        if polishPresentation?.tabID == id { cancelPolish() }
        writingStyle.endSession(id)
    }
}
