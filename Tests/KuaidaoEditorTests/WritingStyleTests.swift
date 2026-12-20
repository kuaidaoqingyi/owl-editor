import Foundation
import KuaidaoCore
import Testing
@testable import KuaidaoEditor

@MainActor
struct WritingStyleTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("OwlVoice-\(UUID())")
    private let source = "由此引发一个值得进一步思考的问题。"
    private let suggested = "这件事值得再想想。"
    private let final = "咱们琢磨琢磨，这事儿到底怎么了？"

    private func record(_ store: WritingStyleStore, name: String, edit: Bool) -> DocumentTab {
        let id = UUID()
        let url = root.appendingPathComponent(name)
        let text = edit ? final : suggested
        let range = NSRange(location: 0, length: source.utf16.count)
        store.offered(request: PolishRequest(tabID: id, url: url, revision: 0, range: range,
                                             original: source, editor: nil), suggestion: suggested)
        store.edit(id: id, range: range, length: suggested.utf16.count, origin: .polish)
        if edit {
            store.edit(id: id, range: NSRange(location: 0, length: suggested.utf16.count),
                       length: text.utf16.count, origin: .typing)
        }
        return DocumentTab(id: id, url: url, buffer: RevisionedText(text: text),
                           format: TextFileFormat(hasUTF8BOM: false, lineEnding: .lf, hasFinalNewline: false),
                           diskFingerprint: .make(for: Data(text.utf8)), isDirty: false,
                           selection: NSRange(), lastVersionAt: nil, requiresRecoveryDecision: false)
    }

    @Test("采纳与手改分开；同一文稿重复定稿不重复投票，重启后偏好开关仍有效")
    func feedback() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WritingStyleStore(root: root)
        try store.finalize(record(store, name: "直接采用.md", edit: false))
        #expect(store.preferences.isEmpty)
        for name in ["一.md", "二.md", "一.md", "三.md"] {
            let tab = record(store, name: name, edit: true)
            let sample = try #require(store.samples(for: tab).first)
            #expect(sample == VoiceSample(original: source, suggestion: suggested, final: final, edited: true))
            try store.finalize(tab)
            #expect(store.samples(for: tab).isEmpty)
        }
        #expect(store.rules.first { $0.trait == .listener }?.count == 3)
        #expect(store.preferences.contains { $0.contains("反复出现") })
        let guidance = store.preferences.joined()
        for privateText in [source, suggested, final, "一.md"] { #expect(!guidance.contains(privateText)) }
        try store.setEnabled(.listener, false)
        let reopened = WritingStyleStore(root: root)
        #expect(!reopened.preferences.contains { $0.contains(VoiceTrait.listener.guidance) })
        try reopened.setEnabled(.listener, true)
        #expect(reopened.preferences.contains { $0.contains(VoiceTrait.listener.guidance) })
    }

    @Test("保存只保留本机待定稿记录；外部变化或未保存状态阻止误学")
    func savedDraft() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WritingStyleStore(root: root)
        var tab = record(store, name: "重开.md", edit: true)
        store.saved(tab)
        let reopened = WritingStyleStore(root: root)
        reopened.begin(tab)
        #expect(reopened.preferences.isEmpty)
        #expect(reopened.samples(for: tab).first?.final == final)
        tab.isDirty = true
        #expect(throws: PolishFailure.self) { try reopened.finalize(tab) }
        tab.isDirty = false
        tab.diskFingerprint = .make(for: Data("其他内容".utf8))
        let other = WritingStyleStore(root: root)
        other.begin(tab)
        #expect(other.samples(for: tab).isEmpty)
    }

    @Test("换段、续写、前文增补不会把新内容记成手改，撤销和粘贴不参与学习")
    func changedRange() {
        for origin in [EditorChangeOrigin.undoRedo, .other] {
            let store = WritingStyleStore(root: root)
            var tab = record(store, name: "测试.md", edit: false)
            let offset = suggested.utf16.count
            let newText = suggested + "\n接着写下一段。"
            store.edit(id: tab.id, range: NSRange(location: offset, length: 0), length: 1,
                       origin: .typing, text: newText)
            store.edit(id: tab.id, range: NSRange(location: offset + 1, length: 0), length: 7,
                       origin: .typing, text: newText)
            tab.buffer.replaceAll(with: newText)
            #expect(store.samples(for: tab).first?.final == suggested)
            #expect(store.samples(for: tab).first?.edited == false)
            store.edit(id: tab.id, range: NSRange(location: 0, length: 1), length: 1, origin: origin)
            #expect(store.samples(for: tab).isEmpty)
        }
        let store = WritingStyleStore(root: root)
        var tab = record(store, name: "续写.md", edit: false)
        let more = suggested + "你看。"
        store.edit(id: tab.id, range: NSRange(location: suggested.utf16.count, length: 0),
                   length: 3, origin: .typing, text: more)
        tab.buffer.replaceAll(with: more)
        #expect(store.samples(for: tab).first?.final == suggested)
    }

    @Test("不能把修正数字、自行撤回或原样采纳当成个人偏好")
    func excludeFacts() {
        for sample in [
            VoiceSample(original: source, suggestion: "还得拿 3 份表。", final: "咱们拿 5 份表。", edited: true),
            VoiceSample(original: final, suggestion: suggested, final: final, edited: true),
            VoiceSample(original: source, suggestion: final, final: final, edited: false)
        ] { #expect(VoiceTrait.evidence(sample).isEmpty) }
    }
}
