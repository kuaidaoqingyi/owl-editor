import KuaidaoCore
import SwiftUI

struct WritingStyleView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.editorPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?
    @State private var rules: [VoiceRule] = []
    @State private var recent: [VoiceSample] = []
    @State private var disabled = Set<VoiceTrait>()
    private var store: WritingStyleStore { model.writingStyle }
    private var current: [VoiceSample] {
        guard let i = model.selectedTabIndex else { return [] }
        return store.samples(for: model.tabs[i])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("我的文风").font(.title2.weight(.medium))
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("只在选中文字并调用「顺一下」时，请 Codex 轻改选区。定稿后，从你亲手改过的句子里找规律。旧稿原句只留在本机。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    let samples = current
                    if !samples.isEmpty {
                        HStack {
                            Text("这篇的改动 · \(samples.count) 处").font(.headline)
                            Spacer()
                            Button("这篇定稿，更新文风") { finalize() }
                                .disabled(model.conflict != nil || model.polishPresentation != nil)
                        }
                        ForEach(samples.indices, id: \.self) { sample(samples[$0]) }
                        Divider()
                    }
                    Text("下次轻改时参考").font(.headline)
                    if rules.isEmpty {
                        Text("还没有积累偏好。选中文字按 ⇧⌘J，采用后再改，或者保留原句自己改。写完到这里定稿。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(rules) { rule in
                        Toggle(isOn: Binding(get: { !disabled.contains(rule.trait) }, set: { value in
                            do {
                                try store.setEnabled(rule.trait, value)
                                refresh()
                            } catch { message = error.localizedDescription }
                        })) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(rule.trait.guidance)
                                Text("\(rule.count) 篇稿件 · " + (rule.count < 3 ? "暂时参考" : "反复出现"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.toggleStyle(.switch)
                    }
                    if !recent.isEmpty {
                        Divider()
                        Text("最近定稿的句子").font(.headline)
                        ForEach(recent.indices, id: \.self) { sample(recent[$0]) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
            }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
        .lineSpacing(3)
        .tint(palette.highlight)
        .padding(24).frame(width: 570, height: 465)
        .background(palette.paper)
        .onAppear { refresh() }
    }

    private func sample(_ entry: VoiceSample) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                Text("原句").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: entry.original)
                Text("建议").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: entry.suggestion)
                Text(entry.edited ? "手改后" : "直接采用，不计为手改").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: entry.final).foregroundStyle(palette.highlight)
            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
        } label: {
            Text(verbatim: entry.final).lineLimit(1)
        }
    }

    private func refresh() {
        rules = store.rules
        recent = store.recent
        disabled = Set(rules.map(\.trait).filter { !store.isEnabled($0) })
        message = store.storageError
    }

    private func finalize() {
        guard let i = model.selectedTabIndex else { return }
        if model.tabs[i].isDirty { model.saveSelectedNow() }
        let tab = model.tabs[i]
        guard !tab.isDirty, !tab.requiresRecoveryDecision,
              let currentDisk = try? DiskFingerprint.make(for: tab.url),
              currentDisk.hasSameContent(as: tab.diskFingerprint) else {
            message = "请先核对并保存这篇稿件，暂未更新个人文风。"
            return
        }
        do {
            try store.finalize(tab)
            refresh()
            message = store.storageError ?? "已在本机记录本次定稿。"
        } catch { message = error.localizedDescription }
    }
}
