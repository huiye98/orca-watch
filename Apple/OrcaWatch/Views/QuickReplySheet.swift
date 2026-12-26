import SwiftUI

/// Watch-optimized reply sheet combining native watchOS voice dictation, quick preset phrases,
/// and an inline send action directly visible on 42mm screens without redundant draft duplication.
struct QuickReplySheet: View {
    @Environment(\.dismiss) private var dismiss

    let agentTitle: String
    let isWorking: Bool
    let onSend: (String, Bool) -> Void

    @State private var draft: String
    @State private var steerNow: Bool

    init(
        agentTitle: String,
        isWorking: Bool,
        initialDraft: String = "",
        initialSteerNow: Bool = false,
        onSend: @escaping (String, Bool) -> Void
    ) {
        self.agentTitle = agentTitle
        self.isWorking = isWorking
        self.onSend = onSend
        _draft = State(initialValue: initialDraft)
        _steerNow = State(initialValue: initialSteerNow)
    }

    private let quickPhrases = [
        "继续执行下一步",
        "跑一下单测并汇报结果",
        "先停下来总结当前进展",
        "帮我检查一下 git diff"
    ]

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("语音听写 / 输入") {
                    TextField("点击说话或手写…", text: $draft)
                        .font(.system(size: 11.5))

                    if !trimmedDraft.isEmpty {
                        if isWorking {
                            Toggle("实时插话 (--now)", isOn: $steerNow)
                                .font(.system(size: 11))
                        }

                        Button {
                            let text = trimmedDraft
                            dismiss()
                            onSend(text, steerNow)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "paperplane.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("确认发送")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                    }
                }

                Section("快捷短语") {
                    ForEach(quickPhrases, id: \.self) { phrase in
                        Button {
                            draft = phrase
                        } label: {
                            Text(phrase)
                                .font(.system(size: 11))
                                .lineLimit(2)
                        }
                    }
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle("快捷回复")
        }
    }
}
