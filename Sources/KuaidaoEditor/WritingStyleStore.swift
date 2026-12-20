import CryptoKit
import Foundation

struct VoiceSample: Codable, Equatable {
    let original: String
    let suggestion: String
    let final: String
    let edited: Bool
}

// 只归纳固定的表达倾向；原句、改稿、文件名都不进入下一次请求。
enum VoiceTrait: String, Codable, CaseIterable {
    case listener, conversation, personal, uncertainty, question, direct, closing, cadence

    var guidance: String {
        switch self {
        case .listener: "讲到共同的问题，可以直接跟听众聊，让听众也参与进来。别给每句话都加称呼。"
        case .conversation: "能用家常说法说清楚的地方，少用书面词。别硬塞口头禅。"
        case .personal: "作者已有的亲历、判断和第一反应值得留下，不要补写没有依据的感受。"
        case .uncertainty: "作者原有的猜测和犹豫要听得出来，别把不确定的判断写满。"
        case .question: "原来就有疑问时，可以把问题直接问出来，不必先介绍问题。"
        case .direct: "少用抽象的铺垫，直接说这件事，保住因果、转折和原有的停顿。"
        case .closing: "判断已经清楚时少加一轮劝告。能帮听众亲自验证的邀请要留着。"
        case .cadence: "注意作者拆句的停顿，意思讲到一个转折处再换气，不把每句都切短。"
        }
    }

    static func evidence(_ sample: VoiceSample) -> Set<VoiceTrait> {
        let old = sample.suggestion
        let new = sample.final
        guard sample.edited, new != old, new != sample.original, new.count >= 4,
              PolishGuard.numbers(in: old) == PolishGuard.numbers(in: new) else { return [] }
        func adds(_ words: [String]) -> Bool {
            words.contains { new.contains($0) && !old.contains($0) }
        }
        func removes(_ words: [String]) -> Bool {
            words.contains { old.contains($0) && !new.contains($0) }
        }
        var traits: Set<VoiceTrait> = []
        if adds(["咱们", "我们", "你想", "你看", "各位", "同学们", "你说"]) { traits.insert(.listener) }
        if adds(["怎么着", "琢磨", "说说", "到底", "这事儿", "拿去", "干嘛", "干什么", "哪儿", "聊聊"]) {
            traits.insert(.conversation)
        }
        if adds(["我当时", "我自己", "我记得", "我试", "我觉得", "我遇到", "我以前", "我还"]) {
            traits.insert(.personal)
        }
        if adds(["大概", "猜测", "我猜", "不一定", "有可能", "我怀疑", "未必", "说不准"]) {
            traits.insert(.uncertainty)
        }
        if adds(["？", "?"]) { traits.insert(.question) }
        if removes(["值得注意的是", "进一步", "综上所述", "由此可见", "在此基础上", "不难发现", "进行", "的过程中"]) {
            traits.insert(.direct)
        }
        if removes(["你不妨", "大家不妨", "建议大家", "请大家", "不妨试试"]) { traits.insert(.closing) }
        if new.filter({ $0 == "。" }).count > old.filter({ $0 == "。" }).count && new.count <= old.count + 5 {
            traits.insert(.cadence)
        }
        return traits
    }
}

struct VoiceRule: Identifiable {
    let trait: VoiceTrait
    let count: Int
    var id: VoiceTrait { trait }
    var text: String { (count >= 3 ? "反复出现的偏好" : "个别稿件的观察，仅供参考") + "。" + trait.guidance }
}

@MainActor
final class WritingStyleStore {
    private struct Anchor: Codable {
        let original: String
        let suggestion: String
        var range: NSRange
        var edited = false
        var accepted = false
    }

    private struct Draft: Codable {
        let fingerprint: String
        let anchors: [Anchor]
    }

    private struct Profile: Codable {
        var disabled = Set<VoiceTrait>()
        var articles: [String: Set<VoiceTrait>] = [:]
        var recent: [VoiceSample] = []
    }

    let root: URL
    private var sessions: [UUID: [Anchor]] = [:]
    private var profileURL: URL { root.appendingPathComponent("Profile.json") }
    private(set) var storageError: String?
    private lazy var profile: Profile = {
        guard FileManager.default.fileExists(atPath: profileURL.path) else { return Profile() }
        do { return try JSONDecoder().decode(Profile.self, from: Data(contentsOf: profileURL)) }
        catch {
            storageError = "个人文风记录无法读取，已暂停写入，原记录保持不变。"
            return Profile()
        }
    }()

    init(root: URL) { self.root = root }

    var rules: [VoiceRule] {
        VoiceTrait.allCases.compactMap { trait in
            let count = profile.articles.values.filter { $0.contains(trait) }.count
            return count > 0 ? VoiceRule(trait: trait, count: count) : nil
        }
    }
    var preferences: [String] { rules.filter { !profile.disabled.contains($0.trait) }.map(\.text) }
    var recent: [VoiceSample] { profile.recent }
    func isEnabled(_ trait: VoiceTrait) -> Bool { !profile.disabled.contains(trait) }

    func setEnabled(_ trait: VoiceTrait, _ enabled: Bool) throws {
        var next = profile
        if enabled { next.disabled.remove(trait) } else { next.disabled.insert(trait) }
        try commit(next)
    }

    private func key(_ tab: DocumentTab) -> String {
        SHA256.hash(data: Data(tab.url.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func draftURL(_ tab: DocumentTab) -> URL {
        root.appendingPathComponent("Drafts").appendingPathComponent(key(tab) + ".json")
    }

    func begin(_ tab: DocumentTab) {
        guard !tab.isDirty, FileManager.default.fileExists(atPath: root.path) else { return }
        let url = draftURL(tab)
        guard let data = try? Data(contentsOf: url),
              let draft = try? JSONDecoder().decode(Draft.self, from: data),
              draft.fingerprint == tab.diskFingerprint.contentSHA256, !draft.anchors.isEmpty else { return }
        sessions[tab.id] = draft.anchors
    }

    func endSession(_ id: UUID) { sessions[id] = nil }
    func resetSessions() { sessions.removeAll() }

    func offered(request: PolishRequest, suggestion: String) {
        var anchors = sessions[request.tabID] ?? []
        anchors.removeAll { NSIntersectionRange($0.range, request.range).length > 0 }
        anchors.append(Anchor(original: request.original, suggestion: suggestion, range: request.range))
        sessions[request.tabID] = Array(anchors.suffix(48))
    }

    // 编辑时只挪动选区的 UTF-16 锚点。无法确定归属的跨界修改直接丢弃。
    func edit(id: UUID, range: NSRange, length: Int, origin: EditorChangeOrigin, text: @autoclosure () -> String = "") {
        guard let anchors = sessions[id], !anchors.isEmpty else { return }
        sessions[id] = anchors.compactMap { previous in
            var anchor = previous
            let delta = length - range.length
            if range.length == 0, anchor.range.length > 0, range.location == NSMaxRange(anchor.range) {
                // 句尾继续写下一句或另起一段，不属于刚才选中的句子。
                let source = text() as NSString
                if range.location < source.length,
                   let first = UnicodeScalar(source.character(at: range.location)),
                   CharacterSet.newlines.contains(first) { return anchor }
                if range.location > 0, range.location <= source.length,
                   let last = UnicodeScalar(source.character(at: range.location - 1)),
                   CharacterSet(charactersIn: "。！？!?\n\r").contains(last) { return anchor }
            }
            if range.location >= anchor.range.location && NSMaxRange(range) <= NSMaxRange(anchor.range) {
                switch origin {
                case .polish:
                    guard anchor.range == range && length == anchor.suggestion.utf16.count else { return nil }
                    anchor.accepted = true
                case .typing: anchor.edited = true
                case .undoRedo, .other: return nil
                }
                anchor.range.length += delta
                guard (0...8192).contains(anchor.range.length) else { return nil }
            } else if NSMaxRange(range) <= anchor.range.location {
                anchor.range.location += delta
            } else if range.location < NSMaxRange(anchor.range) { return nil }
            return anchor
        }
    }

    func samples(for tab: DocumentTab) -> [VoiceSample] {
        (sessions[tab.id] ?? []).compactMap { anchor in
            guard anchor.edited || anchor.accepted, anchor.range.length > 0,
                  let bounds = Range(anchor.range, in: tab.buffer.text) else { return nil }
            let final = String(tab.buffer.text[bounds])
            guard !final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  final.filter(\.isNewline) == anchor.original.filter(\.isNewline),
                  final != anchor.original, anchor.edited || final == anchor.suggestion else { return nil }
            return VoiceSample(original: anchor.original, suggestion: anchor.suggestion, final: final,
                               edited: anchor.edited && final != anchor.suggestion)
        }
    }

    func saved(_ tab: DocumentTab) {
        guard let anchors = sessions[tab.id], !tab.isDirty else { return }
        let draft = Draft(fingerprint: tab.diskFingerprint.contentSHA256,
                          anchors: anchors.filter { $0.edited || $0.accepted })
        let url = draftURL(tab)
        do {
            try write(JSONEncoder().encode(draft), to: url)
        } catch {
            storageError = "暂时无法保存本机改稿记录，Markdown 保存不受影响。"
        }
    }

    func finalize(_ tab: DocumentTab) throws {
        let examples = samples(for: tab)
        guard !tab.isDirty, !tab.requiresRecoveryDecision, !examples.isEmpty else {
            throw PolishFailure("请先保存含有试改记录的稿件。")
        }
        var next = profile
        let traits = examples.reduce(into: Set<VoiceTrait>()) { $0.formUnion(VoiceTrait.evidence($1)) }
        next.articles[key(tab), default: []].formUnion(traits)
        next.recent = Array((examples.reversed() + next.recent).prefix(24))
        try commit(next)
        sessions[tab.id] = []
        saved(tab)
    }

    private func commit(_ next: Profile) throws {
        if let storageError { throw PolishFailure(storageError) }
        try write(JSONEncoder().encode(next), to: profileURL)
        profile = next
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
    }
}
