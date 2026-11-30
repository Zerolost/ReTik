import SwiftUI

struct DYChatComposer: View {
    @ObservedObject var model: DYChatComposerModel
    var active: Bool
    @State private var focused = false
    @State private var actionNotice: String?

    var body: some View {
        VStack(spacing: 8) {
            if let notice = actionNotice {
                Text(notice).font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .accessibilityIdentifier("douyin.messages.composer.actionStatus")
            }
            if let error = model.error {
                HStack(spacing: 12) {
                    Text(error)
                    Button("复制输入并恢复") { Task { await model.copyAndRecover() } }
                }
                    .font(.footnote)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .accessibilityIdentifier("douyin.messages.composer.error")
            }
            HStack(spacing: 0) {
                if focused {

                    Button { focused = false } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                            Text("收起").font(.caption)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9).frame(height: 32)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 8)
                    .accessibilityLabel("收起键盘")
                    .accessibilityIdentifier("douyin.messages.composer.hideKeyboard")
                    .transition(.opacity)
                }
                DYChatTextEditor(text: model.text, active: active, editable: !model.working, focused: $focused, onEdit: model.edit)
                    .padding(.vertical, 8)
                    .overlay(alignment: .topLeading) {
                        if model.text.isEmpty {
                            Text("发送消息").font(.body).foregroundStyle(.secondary)
                                .padding(.top, 8).allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.leading, focused ? 2 : 20).padding(.trailing, 6)
                action(.attachment, label: "附件", image: "MessageAttachment", size: 28)
                action(.emoji, label: "表情", image: "MessageEmoji", size: 28)
                action(.send, label: "发送", image: "MessageSend", size: 32)
                    .opacity(model.canSend ? 1 : 0.35)
                    .disabled(!model.canSend)
            }
            .padding(.trailing, 8)
            .frame(minHeight: 44)
            .glassEffect(.regular, in: .capsule)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.height = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("douyin.messages.composer")
        }
        .animation(.easeOut(duration: 0.15), value: focused)
        .onChange(of: active) { _, active in if !active { focused = false } }
        .onChange(of: focused) { _, focused in model.isEditing = focused }
        .onDisappear { model.isEditing = false }
    }

    private func action(_ action: DYChatComposerBridge.Action, label: String, image: String, size: CGFloat) -> some View {
        Button {
            if !active { actionNotice = "输入框未连接，请重试"; return }
            if model.working { actionNotice = "正在处理，请稍候"; return }
            if action == .send && !model.canSend { actionNotice = "请输入消息"; return }
            if action != .send { focused = false }
            Task {
                await model.perform(action)
                if let message = model.error, action != .send {
                    actionNotice = message
                } else if action != .send {
                    actionNotice = nil
                }
            }
        } label: {
            Image(image).resizable().scaledToFit().frame(width: size, height: size)
                .frame(width: 40, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(action == .send && !model.canSend ? 0.35 : 1)
        .accessibilityLabel(label)
        .accessibilityIdentifier("douyin.messages.composer." + action.rawValue)
    }
}
