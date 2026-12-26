import OrcaCore
import SwiftUI

/// Interactive Watch card for pending Orca permission approvals and AskUserQuestion prompts.
/// Uses explicit confirmation before executing to prevent accidental wrist taps.
struct PromptApprovalCard: View {
    let prompt: PendingPrompt
    let isSubmitting: Bool
    let onSelectOption: (PromptOption) -> Void

    @State private var pendingConfirmOption: PromptOption?

    private var useSideBySideOptions: Bool {
        prompt.options.count == 2 && prompt.options.allSatisfy { $0.label.count <= 4 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: prompt.kind == .approval ? "checkmark.shield.fill" : "questionmark.circle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                Text(prompt.kind == .approval ? "需要审批" : "等待回答")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                if let tool = prompt.toolName, !tool.isEmpty {
                    Text(tool)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }

            Text(prompt.title)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(2)

            if let detail = prompt.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if useSideBySideOptions {
                HStack(spacing: 6) {
                    ForEach(prompt.options) { option in
                        optionButton(option)
                    }
                }
                .padding(.top, 2)
            } else {
                VStack(spacing: 5) {
                    ForEach(prompt.options) { option in
                        optionButton(option)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 5.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.orange.opacity(0.55), lineWidth: 1)
        )
        .confirmationDialog(
            pendingConfirmOption.map { "确认「\($0.label)」？" } ?? "确认操作？",
            isPresented: Binding(
                get: { pendingConfirmOption != nil },
                set: { if !$0 { pendingConfirmOption = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let opt = pendingConfirmOption {
                Button(opt.label, role: opt.isDestructiveOrDeny ? .destructive : nil) {
                    let chosen = opt
                    pendingConfirmOption = nil
                    onSelectOption(chosen)
                }
            }
            Button("取消", role: .cancel) {
                pendingConfirmOption = nil
            }
        }
    }

    private func optionButton(_ option: PromptOption) -> some View {
        Button {
            pendingConfirmOption = option
        } label: {
            Text(option.label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(
                    tintForOption(option).opacity(isSubmitting ? 0.5 : 0.92),
                    in: RoundedRectangle(cornerRadius: 10)
                )
        }
        .buttonStyle(.plain)
        .disabled(isSubmitting)
    }

    private func tintForOption(_ option: PromptOption) -> Color {
        if option.isDestructiveOrDeny { return .red }
        if option.isAllow { return .green }
        return .blue
    }
}
