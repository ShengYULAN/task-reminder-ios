import SwiftUI
import Foundation

private let quickAddBaseURL = "https://tasks.suixietai.dpdns.org"
private let quickAddAccent = Color(red: 0.29, green: 0.44, blue: 1.0)

/// 原生「快速记一条」页：一打开 App（或回到前台）就弹出并自动聚焦键盘。
/// 说一句话交给 AI 创建任务；如果 AI 觉得信息不够，会先追问，并给出 2–4 个选项，
/// 也可以直接在输入框里补充回答，确认后再真正写入任务。
struct QuickAddView: View {
    let onSaved: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var text = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var conversation: [QuickAddMessage] = []
    @State private var options: [QuickAddOption] = []
    @State private var awaitingClarification = false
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

            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            topBar

                            if conversation.isEmpty {
                                emptyStateContent
                            } else {
                                conversationContent
                            }

                            Color.clear
                                .frame(height: 1)
                                .id("quickadd-bottom")
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, 10)
                        .frame(minHeight: geo.size.height, alignment: .top)
                    }
                    .scrollDismissesKeyboard(.never)
                    .onChange(of: conversation.count) { _, _ in
                        scrollToBottom(proxy)
                    }
                    .onChange(of: options.count) { _, _ in
                        scrollToBottom(proxy)
                    }
                }
            }
        }
        .onAppear { autoFocus() }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                refocusInput()
            }
        }
    }

    // MARK: - 首次输入界面

    @ViewBuilder
    private var emptyStateContent: some View {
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

        errorView
            .padding(.top, 14)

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

    // MARK: - 追问 / 澄清界面

    @ViewBuilder
    private var conversationContent: some View {
        conversationPanel
            .padding(.top, 14)

        inputCard
            .padding(.top, 12)

        errorView
            .padding(.top, 12)

        submitButton
            .padding(.top, 12)
    }

    private var conversationPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(conversation) { message in
                HStack(alignment: .top, spacing: 0) {
                    if message.role == "user" {
                        Spacer(minLength: 28)
                    }
                    messageBubble(message)
                    if message.role != "user" {
                        Spacer(minLength: 28)
                    }
                }
            }

            if !options.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if !isSubmitting {
                        Text("点一个选项，或在下面直接补充回答")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    ForEach(options.indices, id: \.self) { index in
                        let option = options[index]
                        Button {
                            chooseOption(option)
                        } label: {
                            HStack(alignment: .top, spacing: 9) {
                                Image(systemName: "hand.tap.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .padding(.top, 2)
                                Text(option.label)
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(quickAddAccent)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(quickAddAccent.opacity(0.10))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(quickAddAccent.opacity(0.28), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isSubmitting || trimmedText.count > 0)
                        .opacity((isSubmitting || trimmedText.count > 0) ? 0.55 : 1)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func messageBubble(_ message: QuickAddMessage) -> some View {
        HStack(alignment: .top, spacing: 7) {
            if message.role != "user" {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(quickAddAccent)
                    .padding(.top, 3)
            }
            Text(message.display)
                .font(.system(size: 15, weight: message.role == "user" ? .semibold : .medium))
                .foregroundStyle(message.role == "user" ? Color.white : Color.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(
                    message.role == "user" ? quickAddAccent : Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
        }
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

            TextField(
                awaitingClarification ? "直接补充你的回答…" : "比如：明天下午三点交周报",
                text: $text
            )
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.primary)
                .focused($inputFocused)
                .submitLabel(.send)
                .onSubmit { submitTyped() }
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
        .padding(.vertical, awaitingClarification ? 14 : 18)
        .frame(minHeight: awaitingClarification ? 58 : 76, alignment: .topLeading)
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

    @ViewBuilder
    private var errorView: some View {
        if let errorMessage {
            Label {
                Text(errorMessage)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.circle.fill")
            }
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(.red)
            .transition(.opacity)
        }
    }

    private var submitButton: some View {
        Button {
            submitTyped()
        } label: {
            HStack(spacing: 8) {
                if isSubmitting {
                    ProgressView()
                        .tint(.white)
                    Text("AI 正在识别…")
                } else {
                    Image(systemName: "arrow.up")
                    Text(awaitingClarification ? "发送回答" : "添加任务")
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

    // MARK: - 交互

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

    private func refocusInput() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            if !isSubmitting {
                inputFocused = true
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("quickadd-bottom", anchor: .bottom)
            }
        }
    }

    private func submitTyped() {
        guard !isSubmitting else { return }
        let content = trimmedText
        guard !content.isEmpty else { return }
        send(content: content, display: content, clearInput: true)
    }

    private func chooseOption(_ option: QuickAddOption) {
        guard !isSubmitting else { return }
        send(content: option.value, display: option.label, clearInput: true)
    }

    @MainActor
    private func send(content: String, display: String, clearInput: Bool) {
        guard !isSubmitting else { return }
        let contentToSend = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !contentToSend.isEmpty else { return }

        let history = conversation.map { QuickAddHistoryMessage(role: $0.role, content: $0.content) }
        let previousOptions = options
        let previousAwaiting = awaitingClarification
        let userMessage = QuickAddMessage(
            role: "user",
            content: contentToSend,
            display: display.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        isSubmitting = true
        errorMessage = nil
        withAnimation(.easeOut(duration: 0.18)) {
            conversation.append(userMessage)
            options = []
        }
        if clearInput {
            text = ""
        }

        Task { @MainActor in
            do {
                let result = try await QuickAddService.ingest(text: contentToSend, history: history)
                isSubmitting = false
                let reply = result.reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                if result.mode == "clarify" {
                    let questionText = (result.question ?? reply).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !questionText.isEmpty {
                        withAnimation(.easeOut(duration: 0.18)) {
                            conversation.append(
                                QuickAddMessage(role: "assistant", content: questionText, display: questionText)
                            )
                        }
                    }
                    withAnimation(.easeOut(duration: 0.18)) {
                        options = result.options ?? []
                    }
                    awaitingClarification = true
                    errorMessage = nil
                    refocusInput()
                    return
                }

                let actions = result.actions ?? []
                if !actions.isEmpty {
                    let finalReply = reply.isEmpty ? "已添加" : reply
                    onSaved(finalReply)
                    dismiss()
                    return
                }

                if !reply.isEmpty {
                    withAnimation(.easeOut(duration: 0.18)) {
                        conversation.append(
                            QuickAddMessage(role: "assistant", content: reply, display: reply)
                        )
                    }
                    awaitingClarification = false
                } else {
                    if let index = conversation.lastIndex(where: { $0.id == userMessage.id }) {
                        conversation.remove(at: index)
                    }
                    errorMessage = "没识别出要添加的任务，换个说法再试试。"
                    awaitingClarification = previousAwaiting
                    options = previousOptions
                }
                refocusInput()
            } catch {
                isSubmitting = false
                if let index = conversation.lastIndex(where: { $0.id == userMessage.id }) {
                    conversation.remove(at: index)
                }
                options = previousOptions
                awaitingClarification = previousAwaiting
                if clearInput && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    text = contentToSend
                }
                errorMessage = error.localizedDescription
                refocusInput()
            }
        }
    }
}

private struct QuickAddMessage: Identifiable {
    let id = UUID()
    let role: String
    let content: String
    let display: String
}

private struct QuickAddRequest: Encodable {
    let text: String
    let allowClarify: Bool
    let history: [QuickAddHistoryMessage]
}

private struct QuickAddHistoryMessage: Codable {
    let role: String
    let content: String
}

private struct QuickAddOption: Decodable, Equatable {
    let label: String
    let value: String
}

private struct QuickAddResponse: Decodable {
    struct Action: Decodable {
        let type: String
        let title: String?
    }

    let ok: Bool?
    let mode: String?
    let reply: String?
    let question: String?
    let options: [QuickAddOption]?
    let allowFreeText: Bool?
    let error: String?
    let actions: [Action]?
}

private struct QuickAddServiceError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

private enum QuickAddService {
    static func ingest(text: String, history: [QuickAddHistoryMessage]) async throws -> QuickAddResponse {
        guard let url = URL(string: quickAddBaseURL + "/api/ai/ingest") else {
            throw QuickAddServiceError(message: "服务地址无效")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(
            QuickAddRequest(text: text, allowClarify: true, history: history)
        )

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
            return parsed ?? QuickAddResponse(
                ok: true,
                mode: nil,
                reply: nil,
                question: nil,
                options: nil,
                allowFreeText: nil,
                error: nil,
                actions: []
            )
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