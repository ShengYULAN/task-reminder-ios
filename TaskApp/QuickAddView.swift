import SwiftUI
import Foundation

private let quickAddBaseURL = "https://tasks.suixietai.dpdns.org"
private let quickAddAccent = Color(red: 0.29, green: 0.44, blue: 1.0)

/// 锁屏小组件点进来后的原生快速输入页：不等网页加载，直接弹键盘，一句话交给 AI 创建任务。
struct QuickAddView: View {
    let onSaved: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @FocusState private var inputFocused: Bool

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack {
            Color("LaunchBackground")
                .ignoresSafeArea()

            Circle()
                .fill(quickAddAccent.opacity(0.12))
                .frame(width: 340, height: 340)
                .blur(radius: 24)
                .offset(x: 150, y: -260)
                .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 0) {
                topBar
                Spacer().frame(height: 38)

                Text("快速记一条")
                    .font(.system(size: 32, weight: .heavy, design: .rounded))
                    .foregroundStyle(.primary)
                Text("说一句就行，AI 自动拆出时间和提醒。")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)

                inputCard
                    .padding(.top, 28)

                if let errorMessage {
                    Label {
                        Text(errorMessage)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.circle.fill")
                    }
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.red)
                    .padding(.top, 14)
                    .transition(.opacity)
                }

                submitButton
                    .padding(.top, 20)

                Spacer(minLength: 0)

                Text(isSubmitting ? "正在创建任务，请不要关闭" : "按键盘上的发送键也能直接添加")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 8)
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
        }
        .onAppear { autoFocus() }
    }

    private var topBar: some View {
        HStack {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(quickAddAccent)
                Text("任务")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())

            Spacer()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 38, height: 38)
                    .background(.regularMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
    }

    private var inputCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(quickAddAccent)
                .padding(.top, 4)

            TextField("比如：明天下午三点交周报", text: $text)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.primary)
                .focused($inputFocused)
                .submitLabel(.send)
                .onSubmit { submit() }
                .disabled(isSubmitting)
                .onChange(of: text) { _, newValue in
                    if newValue.count > 800 {
                        text = String(newValue.prefix(800))
                    }
                    if errorMessage != nil {
                        errorMessage = nil
                    }
                }
                .accessibilityLabel("任务内容")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 18)
        .frame(minHeight: 76, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(
                    inputFocused ? quickAddAccent.opacity(0.65) : Color.primary.opacity(0.06),
                    lineWidth: 1.5
                )
        )
    }

    private var submitButton: some View {
        Button {
            submit()
        } label: {
            HStack(spacing: 8) {
                if isSubmitting {
                    ProgressView()
                        .tint(.white)
                    Text("AI 正在识别…")
                } else {
                    Image(systemName: "arrow.up")
                    Text("添加任务")
                }
            }
            .font(.system(size: 17, weight: .bold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(quickAddAccent)
        .disabled(trimmedText.isEmpty || isSubmitting)
        .opacity(trimmedText.isEmpty ? 0.55 : 1)
    }

    private func autoFocus() {
        DispatchQueue.main.async {
            inputFocused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                if !isSubmitting {
                    inputFocused = true
                }
            }
        }
    }

    @MainActor
    private func submit() {
        guard !isSubmitting else { return }
        let content = trimmedText
        guard !content.isEmpty else { return }

        isSubmitting = true
        errorMessage = nil

        Task { @MainActor in
            do {
                let result = try await QuickAddService.ingest(text: content)
                isSubmitting = false
                let actions = result.actions ?? []
                if !actions.isEmpty {
                    let reply = result.reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    onSaved(reply.isEmpty ? "已添加" : reply)
                    dismiss()
                } else {
                    let reply = result.reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    errorMessage = reply.isEmpty ? "没识别出要添加的任务，换个说法再试试。" : reply
                    refocusInput()
                }
            } catch {
                isSubmitting = false
                errorMessage = error.localizedDescription
                refocusInput()
            }
        }
    }

    private func refocusInput() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if !isSubmitting {
                inputFocused = true
            }
        }
    }
}

private struct QuickAddRequest: Encodable {
    let text: String
}

private struct QuickAddResponse: Decodable {
    struct Action: Decodable {
        let type: String
        let title: String?
    }

    let ok: Bool?
    let mode: String?
    let reply: String?
    let error: String?
    let actions: [Action]?
}

private struct QuickAddServiceError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

private enum QuickAddService {
    static func ingest(text: String) async throws -> QuickAddResponse {
        guard let url = URL(string: quickAddBaseURL + "/api/ai/ingest") else {
            throw QuickAddServiceError(message: "服务地址无效")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(QuickAddRequest(text: text))

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost:
                throw QuickAddServiceError(message: "没有联网，连上网络再试一次。")
            case .timedOut:
                throw QuickAddServiceError(message: "AI 响应有点慢，稍后再试一次。")
            default:
                throw QuickAddServiceError(message: "暂时连不上任务服务，检查网络后再试。")
            }
        } catch {
            throw QuickAddServiceError(message: "发送失败，稍后再试一次。")
        }

        let parsed = try? JSONDecoder().decode(QuickAddResponse.self, from: data)
        guard let http = response as? HTTPURLResponse else {
            throw QuickAddServiceError(message: "服务器没有正常响应，稍后再试。")
        }
        if (200..<300).contains(http.statusCode), parsed?.ok != false {
            return parsed ?? QuickAddResponse(ok: true, mode: nil, reply: nil, error: nil, actions: [])
        }
        if let message = parsed?.error, !message.isEmpty {
            throw QuickAddServiceError(message: message)
        }
        if let message = parsed?.reply, !message.isEmpty {
            throw QuickAddServiceError(message: message)
        }
        throw QuickAddServiceError(message: "AI 暂时没有响应，稍后再试一次。")
    }
}